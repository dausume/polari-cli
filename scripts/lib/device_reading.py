#!/usr/bin/env python3
"""device_reading.py: what THIS device has free right now, read-only (`pol resources device`).

One JSON object on stdout:
  specs       the flat shape POST /api/topology/nodes/<node>/resources accepts (resources module, SPEC_KEYS):
              logical_cpus, physical_cpus, total_ram_mb, available_ram_mb, total_disk_mb, free_disk_mb,
              cpu_pct, ram_pct, arch, observed_at
  disks       [{path, role, total_mb, free_mb}]: the system disk, and the disk docker keeps its images on when
              that is another one; `specs` carries the docker one (that is where a new piece lands)
  swap        {total_mb, used_mb}
  load        the 1/5/15 minute load averages
  containers  [{name, memory_mb, limit_mb, cpu_pct}], largest first; [] with `containers_note` when docker
              cannot be asked
The node row has no field for swap or for a container's share, so those are shown and never recorded.

Test knobs: POL_RES_PROC (a folder standing in for /proc), POL_RES_DISK (measure only this path),
POL_RES_SAMPLE_S (seconds between the two CPU samples; 0 = no CPU reading).
"""
import json
import os
import platform
import shutil
import subprocess
import sys
import time
from datetime import datetime, timezone

PROC = os.environ.get('POL_RES_PROC', '/proc')
UNITS = {'b': 1 / 1048576, 'kb': 1 / 1024, 'kib': 1 / 1024, 'mb': 1, 'mib': 1, 'gb': 1024, 'gib': 1024,
         'tb': 1048576, 'tib': 1048576}


def meminfo():
    out = {}
    for line in open(os.path.join(PROC, 'meminfo')):
        key, _, rest = line.partition(':')
        try:
            out[key.strip()] = int(rest.split()[0]) / 1024.0      # kB -> MB
        except (IndexError, ValueError):
            pass
    return out


def cpu_times():
    parts = open(os.path.join(PROC, 'stat')).readline().split()[1:]
    nums = [int(x) for x in parts]
    idle = nums[3] + (nums[4] if len(nums) > 4 else 0)
    return sum(nums), idle


def cpu_pct(sample_s):
    if sample_s <= 0:
        return 0.0
    total_a, idle_a = cpu_times()
    time.sleep(sample_s)
    total_b, idle_b = cpu_times()
    span = total_b - total_a
    return round(100.0 * (span - (idle_b - idle_a)) / span, 1) if span > 0 else 0.0


def physical_cpus():
    cores = set()
    phys = core = None
    try:
        for line in open(os.path.join(PROC, 'cpuinfo')):
            if line.startswith('physical id'):
                phys = line.split(':')[1].strip()
            elif line.startswith('core id'):
                core = line.split(':')[1].strip()
            elif not line.strip():
                if core is not None:
                    cores.add((phys, core))
                phys = core = None
        if core is not None:
            cores.add((phys, core))
    except OSError:
        pass
    return len(cores)


def to_mb(text):
    """'249.4MiB' -> 249.4 ; '2GiB' -> 2048.0 ; unknown -> 0.0"""
    text = text.strip()
    i = len(text)
    while i > 0 and not (text[i - 1].isdigit() or text[i - 1] == '.'):
        i -= 1
    try:
        return round(float(text[:i]) * UNITS[text[i:].strip().lower()], 1)
    except (KeyError, ValueError):
        return 0.0


def containers():
    if not shutil.which('docker'):
        return [], 'docker is not installed on this device'
    try:
        done = subprocess.run(['docker', 'stats', '--no-stream', '--format',
                               '{{.Name}}\t{{.MemUsage}}\t{{.CPUPerc}}'],
                              capture_output=True, text=True, timeout=60)
    except Exception as e:
        return [], 'docker did not answer: %s' % e
    if done.returncode != 0:
        return [], 'docker refused: %s' % (done.stderr.strip().splitlines() or ['no reason given'])[-1]
    rows = []
    for line in done.stdout.splitlines():
        cols = line.split('\t')
        if len(cols) < 3:
            continue
        used, _, limit = cols[1].partition('/')
        try:
            cpu = float(cols[2].strip().rstrip('%'))
        except ValueError:
            cpu = 0.0
        rows.append({'name': cols[0], 'memory_mb': to_mb(used), 'limit_mb': to_mb(limit), 'cpu_pct': cpu})
    rows.sort(key=lambda r: -r['memory_mb'])
    return rows, ''


def disks():
    """The system disk first; then docker's own disk when it is a different one."""
    only = os.environ.get('POL_RES_DISK', '')
    wanted = [(only, 'measured')] if only else [('/', 'system')]
    if not only and shutil.which('docker'):
        try:
            root = subprocess.run(['docker', 'info', '--format', '{{.DockerRootDir}}'],
                                  capture_output=True, text=True, timeout=30).stdout.strip()
        except Exception:
            root = ''
        if root.startswith('/'):
            wanted.append((root, 'containers'))
    out, seen = [], set()
    for path, role in wanted:
        probe = path
        while probe != '/' and not os.path.exists(probe):      # docker's folder is often closed to a normal user
            probe = os.path.dirname(probe)
        try:
            use = shutil.disk_usage(probe)
            device = os.stat(probe).st_dev
        except OSError:
            continue
        if device in seen:
            if role == 'containers':
                out[0]['role'] = 'system and containers'
            continue
        seen.add(device)
        out.append({'path': path, 'role': role, 'total_mb': round(use.total / 1048576.0, 1),
                    'free_mb': round(use.free / 1048576.0, 1)})
    return out


def main():
    mem = meminfo()
    total = mem.get('MemTotal', 0.0)
    avail = mem.get('MemAvailable', 0.0)
    disk_rows = disks()
    total_disk = disk_rows[-1]['total_mb'] if disk_rows else 0.0
    free_disk = disk_rows[-1]['free_mb'] if disk_rows else 0.0
    try:
        load = [float(x) for x in open(os.path.join(PROC, 'loadavg')).read().split()[:3]]
    except (OSError, ValueError):
        load = []
    rows, note = containers()
    reading = {
        'specs': {
            'logical_cpus': os.cpu_count() or 0,
            'physical_cpus': physical_cpus(),
            'total_ram_mb': round(total, 1),
            'available_ram_mb': round(avail, 1),
            'total_disk_mb': round(total_disk, 1),
            'free_disk_mb': round(free_disk, 1),
            'cpu_pct': cpu_pct(float(os.environ.get('POL_RES_SAMPLE_S', '0.5'))),
            'ram_pct': round(100.0 * (total - avail) / total, 1) if total else 0.0,
            'arch': platform.machine(),
            'observed_at': datetime.now(timezone.utc).isoformat(),
        },
        'swap': {'total_mb': round(mem.get('SwapTotal', 0.0), 1),
                 'used_mb': round(mem.get('SwapTotal', 0.0) - mem.get('SwapFree', 0.0), 1)},
        'load': load,
        'disks': disk_rows,
        'containers': rows,
    }
    if note:
        reading['containers_note'] = note
    json.dump(reading, sys.stdout)
    sys.stdout.write('\n')


if __name__ == '__main__':
    main()
