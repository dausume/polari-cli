#!/usr/bin/env python3
"""tool_reading.py: which of the wanted programs THIS device has, read-only (`pol resources tools`, iwd-7a).

A Polari backend in a container cannot see the device's own programs, so the look happens here.

stdin   the answer of the analysis resources-tools-wanted: {"tools": [{"tool", "probe", "probes", "knob", "modules"}]}
args    --path TOOL=/abs/path   a person states where one tool is (repeatable)
        --no-version            do not start any program to ask its version
stdout  {"observed_at": ISO, "readings": [{tool, probe, program_path, version, found_by, notes}]}
        the shape the analysis resources-tools-record accepts; an empty program_path = looked for, not there

Where each tool is looked for, first hit wins:
  stated   the --path given for it (must be a program, else exit 2: a stated path is never silently dropped)
  knob     the environment knob the backend names for it (POLARI_BLENDER ...), when it points at a program
  path     each program name the backend gives for it (`probes`: freecadcmd, then a snap's freecad.cmd), on the PATH

The version is the first line with a number like 3.6 that the program prints for `--version` within 5 seconds
(else its first line; '' when it does not say).
Nothing is installed, moved or written.
"""
import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime, timezone

VERSION_TIMEOUT_S = 5
VERSION_LIKE = re.compile(r'\d+\.\d+')


def is_program(path):
    return bool(path) and os.path.isfile(path) and os.access(path, os.X_OK)


def version_of(program):
    try:
        done = subprocess.run([program, '--version'], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=VERSION_TIMEOUT_S, check=False)
    except (OSError, subprocess.SubprocessError):
        return ''
    lines = [' '.join(l.split())[:160] for l in done.stdout.decode('utf-8', 'replace').splitlines() if l.strip()]
    # Some programs print warnings first (an older Blender: two "Color management" lines, then "Blender 3.0.1").
    return next((l for l in lines if VERSION_LIKE.search(l)), lines[0] if lines else '')


def read_tool(entry, stated, ask_version):
    tool, probe, knob = entry['tool'], entry.get('probe', ''), entry.get('knob', '')
    names = [n for n in (entry.get('probes') or [probe]) if isinstance(n, str) and n]
    path, found_by, notes = '', '', ''
    if tool in stated:
        path, found_by = stated[tool], 'stated'
    else:
        named = os.path.expanduser(os.environ.get(knob, '').strip()) if knob else ''
        if named and is_program(named):
            path, found_by = os.path.abspath(named), 'knob'
        else:
            if named:
                notes = '%s names %s, which is not a program' % (knob, named)
            on_path = next((p for p in map(shutil.which, names) if p), None)
            if on_path:
                path, found_by = os.path.abspath(on_path), 'path'
    return {'tool': tool, 'probe': probe, 'program_path': path,
            'version': version_of(path) if path and ask_version else '', 'found_by': found_by, 'notes': notes}


def parse_args(argv):
    stated, ask_version, i = {}, True, 0
    while i < len(argv):
        if argv[i] == '--no-version':
            ask_version = False
        elif argv[i] == '--path' and i + 1 < len(argv):
            tool, sep, path = argv[i + 1].partition('=')
            if not sep or not tool or not path:
                raise ValueError('--path takes TOOL=/abs/path, got: ' + argv[i + 1])
            stated[tool] = os.path.abspath(os.path.expanduser(path))
            i += 1
        else:
            raise ValueError('unknown argument: ' + argv[i])
        i += 1
    return stated, ask_version


def main(argv):
    try:
        stated, ask_version = parse_args(argv)
        wanted = json.load(sys.stdin).get('tools') or []
    except (ValueError, AttributeError) as err:
        sys.stderr.write('[FAIL] %s\n' % err)
        return 2
    known = [w['tool'] for w in wanted]
    for tool, path in sorted(stated.items()):
        if tool not in known:
            sys.stderr.write('[FAIL] --path names "%s", which no manifest asks for (asked for: %s)\n'
                             % (tool, ', '.join(known) or 'nothing'))
            return 2
        if not is_program(path):
            sys.stderr.write('[FAIL] --path %s=%s: that is not a program on this device\n' % (tool, path))
            return 2
    print(json.dumps({'observed_at': datetime.now(timezone.utc).isoformat(),
                      'readings': [read_tool(w, stated, ask_version) for w in wanted]}))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
