"""Verify subtitle glyphs on the composed headless Android display.

Use a separate, otherwise empty chart directory with just serve and libseekserve.so.
This probe takes screenshots only while the synthetic lab is in front. It cannot
run in parallel with a timing measurement.
"""
import argparse
import json
from pathlib import Path
import re
import secrets
import subprocess
import time

from capture import PACKAGE, adb, device, foreground, local_engine, log, shell
from fixture import torrent


def bounds(grey, width, height):
    if len(grey) != width * height:
        raise ValueError('Unexpected screen dimensions')
    bright = [i for i, g in enumerate(grey) if g >= 200]
    if not bright:
        raise ValueError('No white text on the dark test background')
    left = min(i % width for i in bright)
    right = max(i % width for i in bright)
    top, bottom = bright[0] // width, bright[-1] // width
    if (top < height * .50 or left < width * .05 or right > width * .95
            or bottom >= height - 1 or abs((right + left + 1) - width) > width * .06):
        raise ValueError('Expected one centered cue without player controls')
    return dict(width=right - left + 1, height=bottom - top + 1,
                left=left, top=top, bright_pixels=len(bright))


def verify(takes):
    if len(takes) != 3:
        raise ValueError('Missing a caption measurement')
    normal, large, reset = takes
    for axis in ['width', 'height']:
        if not 1.20 <= large[axis] / normal[axis] <= 1.40:
            raise ValueError(f'Expected 30% growth in {axis}, got {takes}')
        if abs(reset[axis] - normal[axis]) > 1:
            raise ValueError(f'Reset failed for {axis}')


def chart(directory):
    # The server's existing UI mode loads exactly one file named ui.mkv.
    cue = directory / 'english.srt'
    cue.write_text('1\n00:00:00,000 --> 00:01:59,000\nNight falls.\n\n')
    path = directory / 'ui.mkv'
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i',
                    'color=c=0x08131A:s=640x360:r=24:d=120', '-i', str(cue),
                    '-map', '0:v', '-map', '1:s', '-c:v', 'libx264', '-threads', '2',
                    '-preset', 'veryfast', '-c:s', 'srt', '-metadata:s:s:0', 'language=eng',
                    '-metadata:s:s:0', 'title=English', '-disposition:s:0', 'default',
                    str(path)], check=True)
    torrent(path)


def read_screen(path):
    if not foreground():
        raise RuntimeError('Test app left foreground')
    data = subprocess.check_output([*device(), 'exec-out', 'screencap', '-p'], timeout=8)
    if not foreground() or not data.startswith(b'\x89PNG\r\n\x1a\n'):
        raise RuntimeError('Missing lab screenshot')
    path.write_bytes(data)
    return measure_png(data)


def measure_png(data):
    """Run the exact same check on archived lab frames without a device."""
    width = int.from_bytes(data[16:20], 'big')
    height = int.from_bytes(data[20:24], 'big')
    grey = subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-i', 'pipe:0',
                           '-pix_fmt', 'gray', '-f', 'rawvideo', 'pipe:1'],
                          input=data, capture_output=True, check=True).stdout
    return bounds(grey, width, height)


def measure(remote, directory):
    if not re.fullmatch('/data/local/tmp/ss-chart-[A-Za-z0-9]+', remote):
        raise ValueError('Create a separate chart directory')
    if shell('getprop', 'ro.kernel.qemu') != '1':
        raise RuntimeError('Expected an emulator')
    if set(shell('ls', '-A', remote).split()) != {'serve', 'libseekserve.so'}:
        raise ValueError('Use a new folder with only serve and libseekserve.so')
    directory.mkdir(parents=True, exist_ok=False)
    chart(directory)
    for path in directory.glob('ui.mkv*'):
        adb('push', str(path), remote + '/')
    tag = 'sub' + secrets.token_hex(6)
    takes = []
    with local_engine(remote, ui=True) as media:
        shell('am', 'start', '-S', '-n', PACKAGE + '/.MainActivity', '--es', 'url',
              media['ui.mkv'], '--es', 'mode', 'captions', '--es', 'run', tag,
              '--ei', 'delay', 4200)
        end = time.monotonic() + 85
        while time.monotonic() < end:
            text = log(tag)
            if 'event=ERROR' in text or 'event=DONE' in text:
                break
            stages = re.findall(r'event=CAPTION stage=(\w+)', text)
            if len(stages) > len(takes):
                stage = stages[-1]
                if stage != ('normal', 'large', 'reset')[len(takes)]:
                    raise RuntimeError('Missed a capture window')
                takes.append(read_screen(directory / f'{stage}.png'))
            time.sleep(.25)
        (directory / 'events.log').write_text(text + '\n')
        if 'event=ERROR' in text or 'event=DONE' not in text:
            raise RuntimeError(text)
    verify(takes)
    print(takes)
    (directory / 'captions.json').write_text(json.dumps(takes, indent=2) + '\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('remote')
    parser.add_argument('directory', type=Path)
    opt = parser.parse_args()
    measure(opt.remote, opt.directory)
