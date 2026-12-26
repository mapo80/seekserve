"""Measure the production Flutter overlay during continuous touch input on Android.

Each frame contains monotonic times in microseconds, in increasing order for
vsync, build start/end and raster start/end. SurfaceFlinger reports nanoseconds.
The budget gate includes the *tails* of both stages and dropped presentations,
not just a comparison of p95 with one display period.
"""
import argparse
import json
import math
from pathlib import Path
import re
import secrets
import time

from capture import PACKAGE, foreground, local_engine, log, read_latency, shell


def stats(times):
    ordered = sorted(times)
    return {f'p{p}': ordered[math.ceil(len(times)*p/100)-1] for p in (50, 95, 99, 100)}


def gaps(timestamps, period):
    return sum(max(0, round((b-a) / period) - 1) for a,b in zip(timestamps,timestamps[1:]))


def sample_phase(name, start, end, moves, frames, fences, period):
    if (start >= end or period <= 0 or not frames or
            any(len(row)!=5 or sorted(row)!=list(row) for row in frames) or
            any(a[0]>=b[0] for a,b in zip(frames,frames[1:]))):
        raise ValueError(f'Invalid frame data for {name}')
    chosen = [f for f in frames if start<=f[0]<end]
    if not chosen:
        raise ValueError(f'No Flutter samples for {name}')
    # Flutter's build and raster threads are pipelined. Keep total span as
    # latency evidence alongside the two independent throughput budgets.
    ui = [f[2]-f[1] for f in chosen]
    raster = [f[4]-f[3] for f in chosen]
    total = [f[4]-f[0] for f in chosen]
    missed = gaps([f[0] for f in chosen],period/1000)
    # This is presentation cadence for the Flutter surface during the gesture.
    # It does not identify a fence for any specific Flutter frame.
    presents = sorted({f[1] for f in fences if start*1000 <= f[1] < end*1000})
    empty = gaps(presents,period)
    hz = (len(presents)-1) * 1e9 / (presents[-1]-presents[0]) if len(presents)>1 else None
    slow_ui = sum(t*1000 > period for t in ui)
    slow_raster = sum(t*1000 > period for t in raster)
    active = name in ('drag','fine')
    if active and moves < 2:
        raise ValueError(f'No continuous touch input for {name}')
    # Stationary menus do not need a continuous stream of frames. The two
    # drag phases, by contrast, require a visible update on every refresh.
    budget = not (slow_ui or slow_raster)
    passed = (budget and 59.5 <= 1e9 / period <= 60.5 and bool(presents) and
              (not active or (hz is not None and hz >= 59.5 and
               len(chosen)>=moves and len(presents)>=moves-1 and not (empty or missed))))
    return dict(name=name, duration_us=end-start, moves=moves, frames=len(chosen),
                ui_us=stats(ui), raster_us=stats(raster), total_us=stats(total),
                ui_over_budget=slow_ui, raster_over_budget=slow_raster,
                missed_vsync=missed if active else None, presents=len(presents),
                present_hz=round(hz,3) if active and hz else None,
                present_gaps=empty if active else None, passed=passed)


def evaluate(text, fences, period):
    if ('event=ERROR' in text or 'event=DONE' not in text or
            not re.search(r'event=UI_RESULT commits=2 panels=1\b',text)):
        raise ValueError('The UI driver did not complete two seeks and one track selection')
    frames = []
    for line in re.findall(r'event=UI_SAMPLES data=(\S+)',text):
        frames.extend([list(map(int,row.split(','))) for row in line.split('|')])
    phases = re.findall(r'event=UI_PHASE name=(\w+) start=(\d+) end=(\d+) moves=(\d+)',text)
    if [p[0] for p in phases] != ['controls','drag','fine','tracks']:
        raise ValueError('Missing or repeated UI phases')
    if any(int(a[2])>int(b[1]) for a,b in zip(phases,phases[1:])):
        raise ValueError('Overlapping UI phases')
    rows = [sample_phase(name,int(start),int(end),int(moves),frames,fences,period)
            for name,start,end,moves in phases]
    return dict(refresh_ns=period, phases=rows, passed=all(row['passed'] for row in rows))


def collect(remote, directory):
    directory.mkdir(exist_ok=False, parents=True)
    tag = 'ui'+secrets.token_hex(6)
    with local_engine(remote, ui=True) as media:
        shell('am','start','-S','-n',PACKAGE+'/.MainActivity','--es','url',media['ui.mkv'],
              '--es','mode','ui','--es','run',tag,'--ei','delay',4300)
        deadline = time.monotonic()+70
        layer = None
        fences = set()
        period = int(shell('dumpsys','SurfaceFlinger','--latency').splitlines()[0])
        (directory/'period-ns.txt').write_text(str(period))
        while True:
            text = log(tag)
            if 'event=READY' in text and not layer:
                if not foreground():
                    raise RuntimeError('Test app left foreground')
                layers = [s for s in shell('dumpsys','SurfaceFlinger','--list').splitlines()
                          if PACKAGE in s and 'SurfaceView' in s and 'BLAST' in s]
                if not layers:
                    raise RuntimeError('Missing Flutter surface')
                layer = layers[-1].removeprefix('RequestedLayerState{').split(' parentId=')[0].rstrip('}')
                (directory/'surface.txt').write_text(layer)
            if layer:
                fences.update(tuple(f) for f in read_latency(layer) if 0 < f[1] < 1<<62)
            if 'event=DONE' in text or 'event=ERROR' in text or time.monotonic()>deadline:
                break
            # The ring has 128 entries. Do not record video or issue a shell
            # command per display frame during throughput measurement.
            time.sleep(1.15)
        (directory/'events.log').write_text(text+'\n')
        (directory/'fences.json').write_text(json.dumps(sorted(fences))+'\n')
    return text,sorted(fences),period


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('remote',help='Isolated chart folder, or replay for an existing report')
    parser.add_argument('directory',type=Path)
    opt = parser.parse_args()
    base = opt.directory
    data = ((base/'events.log').read_text(),json.loads((base/'fences.json').read_text()),
            int((base/'period-ns.txt').read_text())) if opt.remote=='replay' else collect(opt.remote,base)
    report = evaluate(*data)
    result = json.dumps(report,indent=2)
    print(result)
    (base/'ui.json').write_text(result+'\n')
    raise SystemExit(0 if report['passed'] else 1)
