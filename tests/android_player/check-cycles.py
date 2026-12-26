#!/usr/bin/env python3
"""Read SsPlayerLab logcat lines, validate the entire run, then print CSV."""
import argparse
import csv
import re
import sys


FD_CLASSES = (
    'fdSocket', 'fdPipe', 'fdFence', 'fdDmabuf', 'fdGpu', 'fdEmulator',
    'fdVideo', 'fdAshmem', 'fdMemfd', 'fdBinder', 'fdEventfd', 'fdEpoll',
    'fdAnon', 'fdDevice', 'fdFile', 'fdOther', 'fdGone', 'fdUnreadable',
)
SCAN_FIELDS = FD_CLASSES + ('artGcBefore', 'artGcAfter', 'fdScanNs')


def validate(lines, run, count):
    rows = []
    previous = -1
    phase = 'READY'
    measures = ('javaBytes', 'nativeBytes', 'fds', 'threads')
    for line in lines:
        values = dict(re.findall(r'(\w+)=(\S+)', line))
        if values.get('run') != run or 'event' not in values:
            continue
        event = values['event']
        ns = int(values['ns'])
        cycle = len(rows) + 1
        if ns < previous or event == 'ERROR':
            raise ValueError(f'cycle {cycle}: nonmonotonic clock or player error')
        previous = ns
        if event in ('STAGE', 'MPV_RESTART_LOG'):
            continue
        if event != phase and not (phase == 'CYCLE_DISPOSE' and event == 'SEEK_START'):
            raise ValueError(f'cycle {cycle}: expected {phase}, got {event}')
        if event.startswith('CYCLE_') and int(values['cycle']) != cycle:
            raise ValueError(f'cycle {cycle}: out of order')
        if event == 'READY':
            phase = 'CYCLE_OPEN'
        elif event == 'CYCLE_OPEN':
            phase = 'OPEN_START'
            seeks = 0
        elif event == 'OPEN_START':
            phase = 'OPEN_DONE'
        elif event == 'OPEN_DONE':
            phase = 'SEEK_START'
        elif event == 'SEEK_START':
            phase = 'SEEK_DONE'
        elif event == 'SEEK_DONE':
            seeks += 1
            phase = 'CYCLE_DISPOSE'
        elif event == 'CYCLE_DISPOSE':
            detached = ns
            phase = 'CYCLE_CLOSE'
        elif event == 'CYCLE_CLOSE':
            elapsed = ns - detached
            sample = {name: int(values[name]) for name in measures}
            if elapsed < 7_000_000_000 or min(sample.values()) < 0 or values['gc'] != 'false':
                raise ValueError(f'cycle {cycle}: invalid checkpoint')
            # Keep original aggregate-only runs readable. Mixing schemas or
            # partially logged counters would silently distort comparisons.
            has_scan = any(key in values for key in SCAN_FIELDS)
            if rows and has_scan != ('fdScanNs' in rows[0]):
                raise ValueError(f'cycle {cycle}: inconsistent checkpoint schema')
            if has_scan:
                if not all(key in values for key in SCAN_FIELDS):
                    raise ValueError(f'cycle {cycle}: missing descriptor counters')
                counts = {key: int(values[key]) for key in FD_CLASSES}
                before, after = int(values['artGcBefore']), int(values['artGcAfter'])
                scan_ns = int(values['fdScanNs'])
                if min(counts.values()) < 0 or sum(counts.values()) != sample['fds']:
                    raise ValueError(f'cycle {cycle}: descriptor count mismatch')
                if scan_ns < 0 or not ((before, after) == (-1, -1) or 0 <= before <= after):
                    raise ValueError(f'cycle {cycle}: invalid scan or ART collection counts')
                sample.update(counts, artGcBefore=before, artGcAfter=after, fdScanNs=scan_ns)
            rows.append(dict(cycle=cycle, ns=ns, waitNs=elapsed, seeks=seeks, **sample))
            phase = 'DONE' if cycle == count else 'CYCLE_OPEN'
        elif event == 'DONE':
            phase = 'complete'
    if phase != 'complete':
        raise ValueError(f'incomplete run {run}: {len(rows)}/{count} checkpoints, expected {phase}')
    return rows


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('run')
    parser.add_argument('--cycles', type=int, default=30)
    args = parser.parse_args()
    try:
        samples = validate(sys.stdin, args.run, args.cycles)
    except (ValueError, KeyError) as error:
        parser.error(str(error))
    writer = csv.DictWriter(sys.stdout, fieldnames=samples[0])
    writer.writeheader()
    writer.writerows(samples)
