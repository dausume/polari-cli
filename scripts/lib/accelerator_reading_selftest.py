#!/usr/bin/env python3
"""accelerator_reading_selftest.py: `pol resources accelerators` against FAKE devices (a fake /sys, /dev, /proc under a
temp root, fake nvidia-smi and docker on a fake PATH). No real GPU, driver or Docker is asked.

  python3 accelerator_reading_selftest.py [-v]     -> N/N, non-zero exit on a miss
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
READER = os.path.join(HERE, 'accelerator_reading.py')
TABLE = os.path.join(HERE, '..', '..', '..', 'polari-rf-node', 'polari-torch-tools', 'backends.json')
VERBOSE = '-v' in sys.argv
PASS = FAIL = 0


def check(name, cond, got=''):
    global PASS, FAIL
    if cond:
        PASS += 1
        if VERBOSE:
            print('  ok   ' + name)
    else:
        FAIL += 1
        print('  MISS %s\n     got: %s' % (name, got))


def device(root, addr, vendor, dev, driver):
    d = os.path.join(root, 'sys/bus/pci/devices', addr)
    os.makedirs(d)
    for k, v in (('class', '0x030000'), ('vendor', vendor), ('device', dev)):
        open(os.path.join(d, k), 'w').write(v + '\n')
    if driver:
        os.makedirs(os.path.join(root, 'sys/bus/pci/drivers', driver), exist_ok=True)
        os.symlink(os.path.join(root, 'sys/bus/pci/drivers', driver), os.path.join(d, 'driver'))


def fake(root, modules=(), nodes=(), kfd=()):
    os.makedirs(os.path.join(root, 'proc'), exist_ok=True)
    open(os.path.join(root, 'proc/modules'), 'w').write(''.join('%s 1 0 - Live 0x0\n' % m for m in modules))
    for n in nodes:
        p = os.path.join(root, n.lstrip('/'))
        os.makedirs(os.path.dirname(p), exist_ok=True)
        open(p, 'w').close()
    for i, v in enumerate(kfd):
        d = os.path.join(root, 'sys/class/kfd/kfd/topology/nodes', str(i))
        os.makedirs(d)
        open(os.path.join(d, 'properties'), 'w').write('cpu_cores_count 0\ngfx_target_version %d\n' % v)


def programs(bindir, smi=None, runtimes=None):
    os.makedirs(bindir, exist_ok=True)
    if smi is not None:
        open(os.path.join(bindir, 'nvidia-smi'), 'w').write('#!/bin/sh\nprintf "%s\\n"\n' % smi)
        os.chmod(os.path.join(bindir, 'nvidia-smi'), 0o755)
    if runtimes is not None:
        open(os.path.join(bindir, 'docker'), 'w').write("#!/bin/sh\necho '%s'\n" % json.dumps({r: {} for r in runtimes}))
        os.chmod(os.path.join(bindir, 'docker'), 0o755)


def read(root, bindir, *extra):
    env = dict(os.environ, PATH=bindir + ':/usr/bin:/bin')
    out = subprocess.run([sys.executable, READER, '--table', TABLE, '--root', root] + list(extra), env=env,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    return out.returncode, (json.loads(out.stdout) if out.returncode == 0 else out.stderr)


def v(d, bid):
    return next(b for b in d['backends'] if b['id'] == bid)


def case(build):
    t = tempfile.mkdtemp()
    try:
        root, bindir = os.path.join(t, 'root'), os.path.join(t, 'bin')
        os.makedirs(root)
        os.makedirs(bindir)
        return build(root, bindir)
    finally:
        shutil.rmtree(t)


def nvidia_modern(root, bindir):
    device(root, '0000:01:00.0', '0x10de', '0x2204', 'nvidia')
    fake(root, modules=['nvidia'], nodes=['/dev/nvidiactl'])
    programs(bindir, smi='00000000:01:00.0, 8.6, 24576, NVIDIA GeForce RTX 3090', runtimes=['runc', 'nvidia'])
    rc, d = read(root, bindir)
    check('modern NVIDIA: reader exits 0', rc == 0, d)
    check('modern NVIDIA: compute capability read from nvidia-smi', d['gpus'][0].get('computeCapability') == '8.6', d['gpus'])
    check('modern NVIDIA: cu130 ready', v(d, 'cu130')['verdict'] == 'ready', v(d, 'cu130'))
    check('modern NVIDIA: recommended cu130 (first in order)', d['recommended'] == 'cu130', d['recommended'])
    check('modern NVIDIA: run flags pass the GPU in', v(d, 'cu130')['run'] == ['--gpus', 'all'], v(d, 'cu130')['run'])
    check('modern NVIDIA: xpu and rocm say there is no such GPU', v(d, 'rocm')['verdict'] == 'unsupported' and v(d, 'xpu')['verdict'] == 'unsupported')
    check('cpu always ready', v(d, 'cpu')['verdict'] == 'ready')


def nvidia_no_toolkit(root, bindir):
    device(root, '0000:01:00.0', '0x10de', '0x2204', 'nvidia')
    fake(root, modules=['nvidia'], nodes=['/dev/nvidiactl'])
    programs(bindir, smi='00000000:01:00.0, 8.6, 24576, NVIDIA GeForce RTX 3090', runtimes=['runc'])
    rc, d = read(root, bindir)
    check('NVIDIA without the container toolkit: cu130 needs host setup', v(d, 'cu130')['verdict'] == 'host-setup', v(d, 'cu130'))
    check('... and says the nvidia runtime is what is missing', any('nvidia runtime' in r for r in v(d, 'cu130')['reasons']), v(d, 'cu130'))
    check('... so cpu is recommended, never a backend that cannot start', d['recommended'] == 'cpu', d['recommended'])


def nvidia_pascal(root, bindir):
    device(root, '0000:01:00.0', '0x10de', '0x1b80', 'nvidia')
    fake(root, modules=['nvidia'], nodes=['/dev/nvidiactl'])
    programs(bindir, smi='00000000:01:00.0, 6.1, 8192, NVIDIA GeForce GTX 1080', runtimes=['runc', 'nvidia'])
    rc, d = read(root, bindir)
    check('Pascal 6.1: cu130 unsupported (CUDA 13 dropped it)', v(d, 'cu130')['verdict'] == 'unsupported', v(d, 'cu130'))
    check('Pascal 6.1: cu126 ready and recommended', d['recommended'] == 'cu126', d['recommended'])


def nvidia_no_smi(root, bindir):
    device(root, '0000:01:00.0', '0x10de', '0x2204', '')
    fake(root)
    rc, d = read(root, bindir, '--no-programs')
    check('NVIDIA with no driver and --no-programs: host-setup, not ready', v(d, 'cu130')['verdict'] == 'host-setup', v(d, 'cu130'))
    check('... names the missing driver', any('nvidia is not loaded' in r for r in v(d, 'cu130')['reasons']), v(d, 'cu130'))


def amd(root, bindir):
    device(root, '0000:03:00.0', '0x1002', '0x744c', 'amdgpu')
    fake(root, modules=['amdgpu'], nodes=['/dev/kfd', '/dev/dri/renderD128'], kfd=[0, 110000])
    rc, d = read(root, bindir, '--no-programs')
    check('AMD: gfx target read from KFD (110000 -> gfx1100; the CPU node 0 skipped)', d['gpus'][0].get('gfxTarget') == 'gfx1100', d['gpus'])
    check('AMD gfx1100: rocm ready and recommended', d['recommended'] == 'rocm', d['backends'])
    check('rocm rule is marked unconfirmed until a build proves the index', v(d, 'rocm')['ruleVerified'] is False)


def amd_old(root, bindir):
    device(root, '0000:03:00.0', '0x1002', '0x67df', 'amdgpu')
    fake(root, modules=['amdgpu'], nodes=['/dev/kfd', '/dev/dri/renderD128'], kfd=[80003])
    rc, d = read(root, bindir, '--no-programs')
    check('AMD Polaris gfx803: rocm unsupported, with the target named', v(d, 'rocm')['verdict'] == 'unsupported' and 'gfx803' in ' '.join(v(d, 'rocm')['reasons']), v(d, 'rocm'))


def intel_arc(root, bindir):
    device(root, '0000:04:00.0', '0x8086', '0x56a0', 'i915')
    fake(root, modules=['i915'], nodes=['/dev/dri/renderD128'])
    rc, d = read(root, bindir, '--no-programs')
    check('Intel Arc A770 (0x56a0): family alchemist', d['gpus'][0].get('family') == 'alchemist', d['gpus'])
    check('Intel Arc: xpu ready and recommended', d['recommended'] == 'xpu', d['backends'])


def intel_old_igpu(root, bindir):
    device(root, '0000:00:02.0', '0x8086', '0x3e98', 'i915')
    fake(root, modules=['i915'], nodes=['/dev/dri/renderD128'])
    rc, d = read(root, bindir, '--no-programs')
    check('UHD 630 (isle-core): xpu unsupported, recommended cpu', v(d, 'xpu')['verdict'] == 'unsupported' and d['recommended'] == 'cpu', d['backends'])


def mixed(root, bindir):
    device(root, '0000:00:02.0', '0x8086', '0x3e98', 'i915')
    device(root, '0000:01:00.0', '0x10de', '0x2204', 'nvidia')
    fake(root, modules=['i915', 'nvidia'], nodes=['/dev/nvidiactl', '/dev/dri/renderD128'])
    programs(bindir, smi='00000000:01:00.0, 8.6, 24576, NVIDIA GeForce RTX 3090', runtimes=['runc', 'nvidia'])
    rc, d = read(root, bindir)
    check('iGPU + NVIDIA card: both listed, cu130 recommended', len(d['gpus']) == 2 and d['recommended'] == 'cu130', d)


def bad_table():
    rc, err = subprocess.run([sys.executable, READER, '--table', '/nonexistent.json'], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True).returncode, ''
    check('a missing rule table is exit 2, not a guess', rc == 2, rc)


for c in (nvidia_modern, nvidia_no_toolkit, nvidia_pascal, nvidia_no_smi, amd, amd_old, intel_arc, intel_old_igpu, mixed):
    case(c)
bad_table()
print('%d/%d checks passed' % (PASS, PASS + FAIL))
sys.exit(1 if FAIL else 0)
