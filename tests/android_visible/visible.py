"""Decode the frame number composed by Android. No player callback required."""
from fractions import Fraction
import json
import re
import struct
import subprocess
from pathlib import Path

FPS = 24
MAGIC = b"#VV1NSC0PET1ME2#"


def stamps(data):
    # AOSP screenrecord, writeWinscopeMetadata v2 (elapsedRealtimeNanos).
    pos = data.find(MAGIC)
    if pos == -1 or pos + 32 > len(data):
        raise ValueError('Missing Winscope v2 clock')
    version, _, count = struct.unpack_from('<IqI', data, pos + 16)
    if version != 2 or not count or count > (len(data)-pos-32)//8:
        raise ValueError('Invalid Winscope v2 header')
    times = list(struct.unpack_from(f'<{count}Q', data, pos+32))
    if any(b <= a for a, b in zip(times, times[1:])):
        raise ValueError('Reordered timestamps')
    return times


def pattern(index):
    return [1,0,1,1,0] + [(index >> n) & 1 for n in range(10)] + [0,1,1,0,1]


def read_bands(top, bottom):
    if len(top) != 20 or len(bottom) != 20:
        return None
    diff = [u-v for u,v in zip(top,bottom)]
    if min(map(abs,diff)) < 45:
        return None
    bits = [int(x>0) for x in diff]
    value = sum(b << i for i,b in enumerate(bits[5:15]))
    return value if pattern(value) == bits else None


def timestamp_prefix(times, pts, time_base):
    """Allow one trailing encoder timestamp only with independent PTS proof."""
    tick = Fraction(time_base) * 1_000_000_000
    if tick <= 0 or len(pts) < 2 or len(times) != len(pts)+1:
        raise ValueError('Unverified timestamp count')
    if (any(b <= a for a,b in zip(pts,pts[1:])) or
            any(abs(t-times[0] - (p-pts[0])*tick) > tick for t,p in zip(times,pts))):
        raise ValueError('Missing frame is not a verified trailing timestamp')
    return times[:-1]


def frames(path):
    times = stamps(Path(path).read_bytes())
    # Full-screen landscape 16:9 video, BoxFit.contain. Crop pillarboxing.
    filters = r'crop=min(iw\,ih*16/9):min(ih\,iw*9/16),scale=320:180:flags=area,format=gray,setpts=N/FRAME_RATE/TB'
    with subprocess.Popen(['ffmpeg','-nostdin','-v','error','-xerror','-i',str(path),
                           '-map','0:v:0','-vf',filters,'-fps_mode','passthrough',
                           '-f','rawvideo','-'], stdout=subprocess.PIPE) as ff:
        for i,t in enumerate(times):
            raw = ff.stdout.read(320*180)
            if not raw and i == len(times)-1 and ff.wait() == 0:
                # screenrecord can stop between submitting a timestamp and
                # draining the final packet. Fail on any interior mismatch.
                probe = json.loads(subprocess.check_output([
                    'ffprobe','-v','error','-select_streams','v:0','-show_entries',
                    'packet=pts:stream=time_base','-of','json',str(path)]))
                timestamp_prefix(times,[p['pts'] for p in probe['packets']],
                                 probe['streams'][0]['time_base'])
                return
            if len(raw) != 320*180:
                raise ValueError('Missing video frame for timestamp')
            yield t, read_bands(raw[49*320+8:50*320:16],raw[130*320+8:131*320:16])
        if ff.stdout.read() or ff.wait():
            raise ValueError('Recording frame count differs from timestamp count')


def markers(text):
    events = []
    for line in text.splitlines():
        tags = dict(re.findall(r'(\w+)=(\S+)',line))
        if tags.get('event') in ('OPEN_START','SEEK_START'):
            events.append((int(tags['elapsedNs']), int(tags.get('target',0))))
    if not events:
        raise ValueError('No start markers')
    return events


def measure(events, samples):
    # Do not let a stale frame, a blank, or a previous keyframe count as a seek.
    result = []
    for i,(start,ms) in enumerate(events):
        end = events[i+1][0] if i+1<len(events) else float('inf')
        target = round(ms*FPS/1000)
        row = dict(target_ms=ms, start_ns=start, visible_ns=None, ms=None, frame=None, exact=False)
        for t,n in samples:
            if start <= t < end and n is not None and target <= n <= target+5:
                row.update(visible_ns=t, ms=round((t-start)/1e6,3), frame=n, exact=n==target)
                break
        result.append(row)
    return result


def present(rows, log, fences, period):
    """Corroborate the virtual display sample with a single layer present.

    There is no frame ID shared by the virtual and primary outputs. Preserve
    the video observation separately. If the match is ambiguous, report none.
    """
    clocks = []
    for line in log.splitlines():
        tags = dict(re.findall(r'(\w+)=(\S+)',line))
        if tags.get('event') in ('OPEN_START', 'SEEK_START'):
            clocks.append(int(tags['elapsedNs']) - int(tags['ns']))
    result = []
    for row, offset in zip(rows, clocks, strict=True):
        sample = row['visible_ns']
        matched = set()
        if sample is not None and period > 0:
            t = sample - offset
            for desired, actual, ready in fences:
                if (0 < desired <= t and 0 < ready <= t and
                        t <= actual <= t + period and actual < 1 << 62):
                    matched.add((desired,actual,ready))
        p = next(iter(matched))[1] + offset if len(matched)==1 else None
        result.append(dict(row, present_ns=p,
                           present_ms=round((p-row['start_ns'])/1e6,3)
                           if p is not None else None))
    return result


def validate(rows, targets, times):
    if not rows or [r['target_ms'] for r in rows] != targets:
        raise ValueError('Mismatched or missing targets')
    if not times or times[0] > rows[0]['start_ns']:
        raise ValueError('Recording started late')
    missing = [row['target_ms'] for row in rows if row['visible_ns'] is None]
    if missing:
        raise ValueError(f'Visible frames missing for {missing}')


def cold(rows, text):
    match = re.fullmatch(r'ADD (\d+) SELECTED (\d+)',text.strip())
    if not match:
        raise ValueError('No valid engine timestamps')
    added, selected = map(int, match.groups())
    first = rows[0]
    if not (0 < added <= selected <= first['start_ns'] and
            first['visible_ns'] is not None and selected <= first['visible_ns']):
        raise ValueError('Invalid tap/selection order')
    return dict(add_ns=added, select_ms=round((selected-added)/1e6,3),
                open_ms=round((first['start_ns']-added)/1e6,3),
                visible_ms=round((first['visible_ns']-added)/1e6,3))


def prepared(rows, text):
    match = re.fullmatch(r'ADD (\d+) READY (\d+) TAP (\d+) SELECTED (\d+)',text.strip())
    if not match:
        raise ValueError('No valid preparation timestamps')
    added,ready,tap,selected = map(int,match.groups())
    if not 0 < added <= ready <= tap:
        raise ValueError('Invalid preparation order')
    result = cold(rows,f'ADD {tap} SELECTED {selected}')
    result.update(add_ns=added,preparation_ms=round((ready-added)/1e6,3),
                  idle_ms=round((tap-ready)/1e6,3))
    return result
