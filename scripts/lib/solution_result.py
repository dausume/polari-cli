#!/usr/bin/env python3
"""solution_result.py: the answer of a one-call solution, taken out of the generic door's reply.

`POST /executeSolutionStepped` wraps what the solution returned: {"success": true, "trace": {"finalReturnValue":
{...}}}. A `pol` verb wants the returned object itself, judged the way pol-api.sh judges a module door.

stdin   the door's reply
stdout  the returned object (JSON), also when it says no, so --json callers can read it
exit    0 ok · 1 the solution answered {"ok": false} or returned nothing (its words on stderr)
"""
import json
import sys


def main():
    try:
        reply = json.load(sys.stdin)
    except ValueError:
        sys.stderr.write('[REFUSED] the backend did not answer with JSON\n')
        return 1
    trace = reply.get('trace') if isinstance(reply, dict) else None
    result = trace.get('finalReturnValue') if isinstance(trace, dict) else None
    if not isinstance(result, dict):
        why = (trace or {}).get('errorSummary') if isinstance(trace, dict) else None
        sys.stderr.write('[REFUSED] the solution returned no result%s\n' % (': ' + str(why)[:400] if why else ''))
        print(json.dumps({'ok': False, 'error': 'the solution returned no result', 'errorSummary': why}))
        return 1
    print(json.dumps(result))
    if result.get('ok') is False:
        sys.stderr.write('[REFUSED] %s\n' % (result.get('error') or result))
        for line in result.get('refused') or []:
            sys.stderr.write('          %s\n' % line)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
