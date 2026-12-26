"""Sample existing SDK counters around warm player seeks, apart from timing runs."""
import argparse
import json
from pathlib import Path
import re
import secrets
import select
import time

from capture import PACKAGE, foreground, local_engine, log, shell

METRICS = ('range_requests', 'disk_reads', 'piece_reads', 'read_timeouts')
TARGETS = [17625, 35125, 8625, 31375, 12000]


def delta(events, before, after, targets):
    if ('event=ERROR' in events or 'event=DONE' not in events or not targets
            or before['disk_reads'] < 1 or before['range_requests'] < 1):
        raise ValueError('The launch or seek sequence did not complete')
    markers = re.findall(r'elapsedNs=(\d+) .*?event=SEEK_(START|DONE) index=(\d+) target=(\d+)', events)
    expected = [(phase, i, ms) for i, ms in enumerate(targets) for phase in ('START', 'DONE')]
    if [(phase, int(i), int(ms)) for _, phase, i, ms in markers] != expected:
        raise ValueError('Missing or unordered seek')
    stamps = [before['ns'], *(int(m[0]) for m in markers), after['ns']]
    if any(b <= a for a, b in zip(stamps, stamps[1:])):
        raise ValueError('The snapshots do not bracket every seek')
    if any(before[k] < 0 or after[k] < before[k] for k in METRICS):
        raise ValueError('A source or counter was reset')
    return {k: after[k] - before[k] for k in METRICS}


def snapshot(media, index):
    server = media.process
    server.stdin.write(str(index))
    server.stdin.flush()
    if not select.select([server.stdout], [], [], 10)[0]:
        raise RuntimeError('No response from seekserve-chart')
    data = server.stdout.readline()
    if not data:
        raise RuntimeError('Rebuild and push the matching seekserve-chart')
    values = json.loads(data)
    if set(values) != {'ns', *METRICS}:
        raise ValueError('Unexpected chart response')
    return values


def run(remote, name):
    with local_engine(remote) as media:
        index = list(media).index(name)
        tag = 'reads' + secrets.token_hex(6)
        shell('am', 'start', '-S', '-n', PACKAGE + '/.MainActivity', '--es', 'url',
              media[name], '--es', 'mode', 'ss', '--es', 'run', tag, '--ei', 'delay', 6000,
              '--es', 'seeks', ','.join(map(str, TARGETS)), '--ei', 'interval', 1950)
        deadline = time.monotonic() + 60
        before = None
        while time.monotonic() < deadline:
            events = log(tag)
            if 'event=ERROR' in events:
                raise RuntimeError(events)
            if 'event=OPEN_DONE' in events and before is None:
                # The first snapshot follows startup, before the first seek.
                time.sleep(3.5)
                before = snapshot(media, index)
            if 'event=DONE' in events:
                if before is None or not foreground():
                    raise RuntimeError('Missing foreground lab')
                after = snapshot(media, index)
                return dict(film=name, before=before, after=after,
                            delta=delta(events, before, after, TARGETS), events=events)
            time.sleep(.25)
    raise RuntimeError('Incomplete run')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('remote')
    parser.add_argument('output', type=Path)
    opt = parser.parse_args()
    with opt.output.open('x') as out:
        for movie in ('fast.mp4', 'film.mkv', 'tail.mp4'):
            result = run(opt.remote, movie)
            print(movie, result['delta'], flush=True)
            print(json.dumps(result), file=out, flush=True)
