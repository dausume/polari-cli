#!/usr/bin/env python3
"""accelerator_reading.py: which PyTorch backends THIS device can run, read-only (`pol resources accelerators`).

args    --table FILE    the backend rules (polari-torch-tools/backends.json)
        --root DIR      read /sys, /dev and /proc under DIR instead of / (the selftest's fake device)
        --no-programs   start no program (nvidia-smi, docker); verdicts that need them say so
stdout  {"observed_at", "torch", "gpus": [{pci, vendor, vendorId, deviceId, driver, family?, computeCapability?, gfxTarget?, memoryMb?}],
         "backends": [{id, title, verdict: ready|host-setup|unsupported, reasons: [...], hostSetup?, run, build}],
         "recommended": id, "image": "polari-torch-tools:<id>"}

Verdicts per backend, in the table's order:
  ready        a GPU of the vendor that the backend supports, and the host gives a container what it needs
  host-setup   the GPU is supported, the host is missing something (a driver, a device node, Docker's nvidia runtime)
  unsupported  no GPU of that vendor, or one this backend's wheel does not support (too old a card, an unlisted iGPU)
`recommended` is the first `ready` backend; cpu is always ready.
Nothing is installed, loaded or written; no program is started except nvidia-smi and `docker info`, when present.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timezone

VENDORS = {'0x10de': 'nvidia', '0x1002': 'amd', '0x8086': 'intel'}
DISPLAY_CLASS = '0x03'   # PCI base class 03: display controller (VGA, 3D, other)


def _read(root, path):
    try:
        with open(os.path.join(root, path.lstrip('/'))) as f:
            return f.read().strip()
    except OSError:
        return ''


def _exists(root, path):
    return os.path.exists(os.path.join(root, path.lstrip('/')))


def _run(argv, timeout=8):
    if not shutil.which(argv[0]):
        return None
    try:
        done = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              timeout=timeout, check=False, text=True)
        return done.stdout if done.returncode == 0 else None
    except (OSError, subprocess.TimeoutExpired):
        return None


def _in_ranges(dev_id, entries):
    n = int(dev_id, 16)
    for e in entries:
        lo, _, hi = e.partition('-')
        if int(lo, 16) <= n <= int(hi or lo, 16):
            return True
    return False


def intel_family(dev_id, table):
    for fam, entries in table.get('intelDeviceIds', {}).items():
        if isinstance(entries, list) and _in_ranges(dev_id, entries):
            return fam
    return ''


def loaded_modules(root):
    mods = set()
    for line in _read(root, '/proc/modules').splitlines():
        if line.split():
            mods.add(line.split()[0])
    for name in ('nvidia', 'amdgpu', 'i915', 'xe'):       # built-in drivers show here, not in /proc/modules
        if _exists(root, '/sys/module/%s' % name):
            mods.add(name)
    return mods


def amd_gfx_targets(root):
    """gfx targets from the KFD topology: gfx_target_version 110000 -> gfx1100, 90010 -> gfx90a."""
    out = []
    base = os.path.join(root, 'sys/class/kfd/kfd/topology/nodes')
    for node in sorted(os.listdir(base)) if os.path.isdir(base) else []:
        for line in _read(root, '/sys/class/kfd/kfd/topology/nodes/%s/properties' % node).splitlines():
            k, _, v = line.partition(' ')
            if k == 'gfx_target_version' and v.strip().isdigit() and int(v) > 0:
                n = int(v)
                major, minor, step = n // 10000, (n // 100) % 100, n % 100
                out.append('gfx%d%x%x' % (major, minor, step))
    return out


def nvidia_details(programs):
    """{pci-bus-id-lowercase: {computeCapability, memoryMb, name}} from nvidia-smi, when it is there."""
    if not programs:
        return {}
    text = _run(['nvidia-smi', '--query-gpu=pci.bus_id,compute_cap,memory.total,name', '--format=csv,noheader,nounits'])
    out = {}
    for line in (text or '').splitlines():
        parts = [p.strip() for p in line.split(',')]
        if len(parts) >= 4:
            bus = parts[0].lower()[-12:]      # 00000000:01:00.0 -> 0000:01:00.0
            out[bus] = {'computeCapability': parts[1], 'memoryMb': int(float(parts[2] or 0)), 'name': parts[3]}
    return out


def docker_runtimes(programs):
    if not programs:
        return None
    text = _run(['docker', 'info', '--format', '{{json .Runtimes}}'])
    try:
        return sorted(json.loads(text).keys()) if text else None
    except ValueError:
        return None


def read_gpus(root, table, programs):
    gpus = []
    base = os.path.join(root, 'sys/bus/pci/devices')
    nv = nvidia_details(programs)
    gfx = amd_gfx_targets(root)
    for addr in sorted(os.listdir(base)) if os.path.isdir(base) else []:
        dev = '/sys/bus/pci/devices/%s' % addr
        if not _read(root, dev + '/class').startswith(DISPLAY_CLASS):
            continue
        vid = _read(root, dev + '/vendor').lower()
        did = _read(root, dev + '/device').lower()
        drv_link = os.path.join(root, dev.lstrip('/'), 'driver')
        g = {'pci': addr, 'vendorId': vid, 'deviceId': did, 'vendor': VENDORS.get(vid, 'other'),
             'driver': os.path.basename(os.readlink(drv_link)) if os.path.islink(drv_link) else ''}
        if g['vendor'] == 'intel':
            g['family'] = intel_family(did, table) or 'unsupported-igpu'
        if g['vendor'] == 'nvidia' and addr.lower() in nv:
            g.update(nv[addr.lower()])
        if g['vendor'] == 'amd':
            k = sum(1 for x in gpus if x['vendor'] == 'amd')    # KFD lists GPU nodes in PCI order, as we walk them
            if k < len(gfx):
                g['gfxTarget'] = gfx[k]
        gpus.append(g)
    return gpus


def _cc(v):
    try:
        a, _, b = str(v).partition('.')
        return (int(a), int(b or 0))
    except ValueError:
        return None


def verdict(bid, spec, gpus, mods, root, runtimes):
    needs = spec.get('needs', {})
    if not needs:
        return 'ready', []
    vendor = VENDORS.get(needs.get('pciVendor', ''), '')
    mine = [g for g in gpus if g['vendor'] == vendor]
    if not mine:
        return 'unsupported', ['no %s GPU on this device' % vendor]
    reasons, fit = [], []
    for g in mine:
        if 'minComputeCapability' in needs:
            have = _cc(g.get('computeCapability', ''))
            if have is None:
                reasons.append('%s: compute capability unknown (nvidia-smi did not answer)' % g['pci'])
                fit.append(g)          # undecided cards count as fitting; the host-setup reasons below say why
            elif have >= _cc(needs['minComputeCapability']):
                fit.append(g)
            else:
                reasons.append('%s: compute capability %s < %s' % (g['pci'], g['computeCapability'], needs['minComputeCapability']))
        elif 'gfxTargets' in needs:
            t = g.get('gfxTarget', '')
            if not t:
                reasons.append('%s: no gfx target (amdgpu/KFD not loaded)' % g['pci']); fit.append(g)
            elif t in needs['gfxTargets']:
                fit.append(g)
            else:
                reasons.append('%s: %s is not on the ROCm support list' % (g['pci'], t))
        elif 'intelFamilies' in needs:
            if g.get('family') in needs['intelFamilies']:
                fit.append(g)
            else:
                reasons.append('%s: Intel %s is not a GPU the XPU wheel supports (Arc A/B, Core Ultra with Arc graphics, Data Center Max)' % (g['pci'], g['deviceId']))
        else:
            fit.append(g)
    if not fit:
        return 'unsupported', reasons
    setup = []
    if needs.get('kernelModule') and needs['kernelModule'] not in mods:
        setup.append('kernel driver %s is not loaded' % needs['kernelModule'])
    if needs.get('kernelModuleAny') and not (set(needs['kernelModuleAny']) & mods):
        setup.append('none of the kernel drivers %s is loaded' % ', '.join(needs['kernelModuleAny']))
    for node in needs.get('deviceNodes', []):
        if not _exists(root, node):
            setup.append('%s is missing' % node)
    if needs.get('dockerRuntime'):
        if runtimes is None:
            setup.append('Docker runtimes not read (docker not reachable, or --no-programs)')
        elif needs['dockerRuntime'] not in runtimes:
            setup.append('Docker has no %s runtime' % needs['dockerRuntime'])
    undecided = [r for r in reasons if 'unknown' in r or 'no gfx target' in r]
    if setup or undecided:
        return 'host-setup', setup + undecided
    return 'ready', reasons


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--table', required=True)
    ap.add_argument('--root', default='/')
    ap.add_argument('--no-programs', action='store_true')
    a = ap.parse_args(argv)
    try:
        with open(a.table) as f:
            table = json.load(f)
    except (OSError, ValueError) as exc:
        print('accelerator_reading: cannot read the backend table %s: %s' % (a.table, exc), file=sys.stderr)
        return 2
    programs = not a.no_programs
    gpus = read_gpus(a.root, table, programs)
    mods = loaded_modules(a.root)
    runtimes = docker_runtimes(programs)
    out = []
    for bid in table['order']:
        spec = table['backends'][bid]
        v, reasons = verdict(bid, spec, gpus, mods, a.root, runtimes)
        row = {'id': bid, 'title': spec['title'], 'verdict': v, 'reasons': reasons, 'run': spec.get('run', []),
               'build': 'docker build --build-arg TORCH_BACKEND=%s -t polari-torch-tools:%s polari-rf-node/polari-torch-tools' % (bid, bid),
               'ruleVerified': bool(spec.get('verified'))}
        if v == 'host-setup':
            row['hostSetup'] = spec.get('hostSetup', '')
        out.append(row)
    rec = next(r['id'] for r in out if r['verdict'] == 'ready')
    print(json.dumps({'observed_at': datetime.now(timezone.utc).isoformat(timespec='seconds'), 'torch': table.get('torch'),
                      'gpus': gpus, 'dockerRuntimes': runtimes, 'backends': out, 'recommended': rec,
                      'image': 'polari-torch-tools:%s' % rec}, indent=1))
    return 0


if __name__ == '__main__':
    sys.exit(main())
