#!/usr/bin/env python3
"""compute_reading.py: what THIS device can do for AI, read-only (`pol resources compute`, aic-1).

args    --table FILE    the PyTorch backend rules (polari-torch-tools/backends.json), for the GPUs' verdicts
        --root DIR      read /proc and /sys under DIR (the selftest's fake device)
        --no-bench      do not measure the CPU or memory (cpu_gflops / mem_gbps 0, and the reading says why)
        --no-programs   start no program (nvidia-smi, docker) when reading the GPUs
stdout  the reading resources-compute-record accepts: {cpu_model, cpu_cores, cpu_flags, cpu_gflops, cpu_gflops_how,
        mem_gbps, load_avg, ram_total_mb, ram_available_mb, nic_mbps, accelerators, torch_backend}

The CPU is MEASURED, not looked up: the best of three fp32 2048x2048 matrix products through numpy (its BLAS uses
every core), at the lowest CPU priority, a few seconds in all. Memory bandwidth is MEASURED too (best of five copies
of a 256 MB array, read + write bytes / time): running a model is bound by it, not by FLOP/s. One numpy copy is one
thread, so it is a floor of what the memory gives. A device that is busy measures what is free then; the
load average goes with the reading so the backend can say so. No numpy here: not measured, and the reading says so.
Nothing is installed or written.
"""
import argparse
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
AI_FLAGS = ('avx2', 'fma', 'avx512f', 'avx512_bf16', 'avx512_vnni', 'avx_vnni', 'amx_bf16', 'amx_int8', 'amx_tile')
BENCH_N, BENCH_REPS = 2048, 3


def _read(root, path):
    try:
        with open(os.path.join(root, path.lstrip('/'))) as f:
            return f.read()
    except OSError:
        return ''


def cpu(root):
    info = _read(root, '/proc/cpuinfo')
    model = next((l.split(':', 1)[1].strip() for l in info.splitlines() if l.startswith('model name')), '')
    cores = sum(1 for l in info.splitlines() if l.startswith('processor')) or (os.cpu_count() or 1)
    flags = set(next((l.split(':', 1)[1].split() for l in info.splitlines() if l.startswith('flags')), []))
    return model, cores, ' '.join(f for f in AI_FLAGS if f in flags)


def memory(root):
    m = {}
    for line in _read(root, '/proc/meminfo').splitlines():
        k, _, v = line.partition(':')
        if v.strip().split():
            m[k] = int(v.strip().split()[0]) // 1024
    return m.get('MemTotal', 0), m.get('MemAvailable', 0)


def load(root):
    parts = _read(root, '/proc/loadavg').split()
    return float(parts[0]) if parts else 0.0


def nic_mbps(root):
    """Fastest wired interface that is up: a physical device (has device/), not wireless (no wireless/), operstate up."""
    base = os.path.join(root, 'sys/class/net')
    best = 0
    for name in sorted(os.listdir(base)) if os.path.isdir(base) else []:
        d = '/sys/class/net/%s' % name
        if not os.path.exists(os.path.join(root, d.lstrip('/'), 'device')) or \
                os.path.exists(os.path.join(root, d.lstrip('/'), 'wireless')):
            continue
        if _read(root, d + '/operstate').strip() != 'up':
            continue
        try:
            best = max(best, int(_read(root, d + '/speed').strip()))
        except ValueError:
            pass
    return best


def bench():
    try:
        import numpy as np
    except ImportError:
        return 0.0, 'not measured (no numpy on this device)'
    try:
        os.nice(19)
    except OSError:
        pass
    import time
    a = np.random.default_rng(0).random((BENCH_N, BENCH_N), dtype=np.float32)
    a @ a                                                     # warm the BLAS threads
    best = 0.0
    for _ in range(BENCH_REPS):
        t = time.perf_counter()
        a @ a
        best = max(best, 2.0 * BENCH_N ** 3 / (time.perf_counter() - t) / 1e9)
    blas = ''
    try:
        cfg = np.show_config(mode='dicts')
        blas = (cfg.get('Build Dependencies', {}).get('blas', {}) or {}).get('name', '')
    except Exception:                                         # noqa: BLE001 - older numpy: no dict mode
        pass
    return round(best, 1), 'measured numpy %s%s, fp32 %dx%d, best of %d, nice 19' % (
        np.__version__, (' ' + blas) if blas else '', BENCH_N, BENCH_N, BENCH_REPS)


def mem_bench():
    try:
        import numpy as np
    except ImportError:
        return 0.0
    import time
    a = np.ones(64 * 1024 * 1024, dtype=np.float32)
    b = np.empty_like(a)
    b[:] = a
    best = 0.0
    for _ in range(5):
        t = time.perf_counter()
        b[:] = a
        best = max(best, 2.0 * a.nbytes / (time.perf_counter() - t) / 1e9)
    return round(best, 1)


def accelerators(table, root, programs):
    sys.path.insert(0, HERE)
    import accelerator_reading as ar
    with open(table) as f:
        rules = json.load(f)
    gpus = ar.read_gpus(root, rules, programs)
    mods, runtimes = ar.loaded_modules(root), ar.docker_runtimes(programs)
    verdicts = {b: ar.verdict(b, rules['backends'][b], gpus, mods, root, runtimes)[0] for b in rules['order']}
    out = []
    for g in gpus:
        mine = [b for b in rules['order'] if rules['backends'][b].get('vendor') == g['vendor']]
        best = next((b for b in mine if verdicts[b] == 'ready'), next((b for b in mine if verdicts[b] == 'host-setup'), ''))
        out.append({'pci': g['pci'], 'vendor': g['vendor'], 'deviceId': g['deviceId'], 'name': g.get('name', g.get('family', '')),
                    'memoryMb': g.get('memoryMb', 0), 'backend': best, 'verdict': verdicts[best] if best else 'unsupported',
                    'tflops': None, 'gbps': None})
    return out, next(b for b in rules['order'] if verdicts[b] == 'ready')


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--table', required=True)
    ap.add_argument('--root', default='/')
    ap.add_argument('--no-bench', action='store_true')
    ap.add_argument('--no-programs', action='store_true')
    a = ap.parse_args(argv)
    if not os.path.isfile(a.table):
        print('compute_reading: no backend table at %s' % a.table, file=sys.stderr)
        return 2
    model, cores, flags = cpu(a.root)
    total, avail = memory(a.root)
    ld = load(a.root)                                          # before the benchmark adds to it
    gflops, how = (0.0, 'not measured (--no-bench)') if a.no_bench else bench()
    gbps = 0.0 if a.no_bench else mem_bench()
    accs, backend = accelerators(a.table, a.root, not a.no_programs)
    print(json.dumps({'cpu_model': model, 'cpu_cores': cores, 'cpu_flags': flags, 'cpu_gflops': gflops,
                      'cpu_gflops_how': how, 'mem_gbps': gbps, 'load_avg': ld, 'ram_total_mb': total, 'ram_available_mb': avail,
                      'nic_mbps': nic_mbps(a.root), 'accelerators': accs, 'torch_backend': backend}, indent=1))
    return 0


if __name__ == '__main__':
    sys.exit(main())
