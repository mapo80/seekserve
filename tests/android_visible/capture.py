"""Measure only the synthetic chart in org.seekserve.playerlab on a headless emulator."""
import argparse
import contextlib
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import subprocess
import time

import visible

PACKAGE = 'org.seekserve.playerlab'


def device():
    serial = os.environ.get('ANDROID_SERIAL', '')
    if not re.fullmatch(r'emulator-[0-9]+',serial):
        raise RuntimeError('Set ANDROID_SERIAL to the test emulator')
    return ['adb','-s',serial]


def adb(*args, timeout=40):
    return subprocess.check_output([*device(), *args], text=True, timeout=timeout).strip()


def shell(*args):
    return adb('shell', shlex.join(str(a) for a in args))


def foreground():
    return any(PACKAGE in line and 'mCurrentFocus=' in line
               for line in adb('shell', 'dumpsys window | grep mCurrentFocus=').splitlines())


def log(run):
    return '\n'.join(line for line in adb('logcat','-d','-v','raw','SsPlayerLab:I','*:S').splitlines()
                     if 'run='+run+' ' in line)


class Engine(dict):
    def __init__(self, process, streamed, prepared):
        super().__init__()
        self.process, self.streamed, self.prepared = process, streamed, prepared

    def report(self, directory, rows):
        if self.streamed:
            line = self.process.stdout.readline()
            (directory/'engine.log').write_text(line)
            name,parse = ('prepared',visible.prepared) if self.prepared else ('cold',visible.cold)
            summary = parse(rows,line)
            events = (directory/'events.log').read_text()
            click = re.findall(r'elapsedNs=(\d+) .*event=TAP\b',events)
            if len(click) != 1 or int(click[0]) > rows[0]['start_ns']:
                raise ValueError('Missing tap before file selection')
            summary['tap_to_visible_ms'] = round((rows[0]['visible_ns']-int(click[0]))/1e6,3)
            (directory/(name+'.json')).write_text(json.dumps(summary,indent=2))
            print(name,summary,flush=True)


@contextlib.contextmanager
def local_engine(remote, film=None, cap=1048576, *, ui=False, prepared=False):
    if not re.fullmatch('/data/local/tmp/ss-chart-[A-Za-z0-9]+',remote):
        raise ValueError('Use the isolated mktemp directory')
    if shell('getprop','ro.kernel.qemu') != '1':
        raise RuntimeError('Expected an emulator')
    if ui and film is not None:
        raise ValueError('The UI benchmark uses a separate preloaded fixture')
    if prepared and film is None:
        raise ValueError('Name the movie to prefetch')
    args = ' ui' if ui else ''
    if film is not None:
        if film not in ('fast.mp4','tail.mp4','film.mkv') or not 1 <= cap < 1<<31:
            raise ValueError('Bad synthetic film or cap')
        args = f' {film} {cap}'+(' prepared' if prepared else '')
    with subprocess.Popen([*device(),'shell','-T',f'cd {remote} && LD_LIBRARY_PATH=. ./serve{args}'],
                          stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as server:
        try:
            urls = Engine(server,film is not None,prepared)
            for line in server.stdout:
                if line.startswith('FILM '):
                    _,name,url = line.strip().split()
                    urls[name.removesuffix('.torrent')] = url
                if line.strip() == 'READY':
                    break
            else:
                raise RuntimeError('No verified film')
            yield urls
        finally:
            with contextlib.suppress(BrokenPipeError):
                server.stdin.close()
            try:
                server.wait(timeout=45)
            except subprocess.TimeoutExpired:
                server.terminate()
                raise
        if server.returncode:
            raise RuntimeError(f'Chart server exited {server.returncode}')


def read_latency(layer):
    lines = shell('dumpsys','SurfaceFlinger','--latency',layer).splitlines()
    return [list(map(int,l.split())) for l in lines if re.fullmatch(r'\d+\s+\d+\s+\d+',l)]


def capture(directory, remote, url, *, mode='ss', options='', diagnostics=False,
            delay=1800, interval=1100, seeks='31375,8625,35125,17625', lead=2500, start=0, engine=None):
    directory.mkdir(parents=True,exist_ok=False)
    run = secrets.token_hex(6)
    plan = dict(run=run, url=url, mode=mode, options=options, diagnostics=diagnostics,
                delay=delay, interval=interval, seeks=seeks, lead=lead, start=start)
    (directory/'plan.json').write_text(json.dumps(plan,indent=2))
    args = ['am','start','-S','-n',PACKAGE+'/.MainActivity']
    for k,v in plan.items():
        typ = {str:'--es',int:'--ei',bool:'--ez'}[type(v)]
        args.extend([typ,k,str(v).lower() if isinstance(v,bool) else str(v)])
    shell(*args)
    deadline = time.monotonic() + 12
    while 'event=READY' not in log(run):
        if time.monotonic()>deadline or 'event=ERROR' in log(run):
            raise RuntimeError('Lab not ready '+log(run))
        time.sleep(0.06)
    if not foreground():
        raise RuntimeError('Test app not in foreground')
    movie = f'{remote}/{run}.mp4'
    duration = int((lead+delay+interval*len(seeks.split(',')))/1000)+4
    cmd = f'echo $$; exec screenrecord --size 960x494 --bit-rate 4M --time-limit {duration} {movie}'
    layers = [s.removeprefix("RequestedLayerState{").split(" parentId=")[0].rstrip("}") for s in shell('dumpsys','SurfaceFlinger','--list').splitlines()
              if PACKAGE in s and 'SurfaceView' in s]
    (directory/'layers.json').write_text(json.dumps(layers))
    layer = next((s for s in layers if 'BLAST' in s), layers[-1] if layers else None)
    period = int(shell('dumpsys','SurfaceFlinger','--latency').splitlines()[0]) if layer else 0
    (directory/'period-ns.txt').write_text(str(period))
    fences = set()
    with subprocess.Popen([*device(),'shell','-T',cmd],stdout=subprocess.PIPE,text=True) as record:
        pid = int(record.stdout.readline())
        deadline = time.monotonic()+duration
        try:
            while time.monotonic() < deadline:
                if not foreground():
                    raise RuntimeError('Test app left foreground')
                if layer:
                    fences.update(tuple(row) for row in read_latency(layer) if 0 < row[1] < (1<<62))
                text = log(run)
                if 'event=DONE' in text or 'event=ERROR' in text:
                    break
                time.sleep(0.34)
        finally:
            if record.poll() is None:
                with contextlib.suppress(subprocess.CalledProcessError):
                    if shell('cat',f'/proc/{pid}/comm') == 'screenrecord':
                        shell('kill','-2',pid)
            try:
                record.wait(timeout=12)
            except subprocess.TimeoutExpired:
                record.terminate()
                raise
    text = log(run)
    (directory/'events.log').write_text(text+'\n')
    (directory/'fences.json').write_text(json.dumps(sorted(fences)))
    try:
        adb('pull',movie,str(directory/'display.mp4'))
    finally:
        shell('rm','-f',movie)
    if 'event=DONE' not in text or 'event=ERROR' in text:
        raise RuntimeError(text)
    samples = list(visible.frames(directory/'display.mp4'))
    (directory/'samples.json').write_text(json.dumps(samples))
    events = visible.markers(text)
    rows = visible.present(visible.measure(events,samples),text,fences,period)
    (directory/'rows.json').write_text(json.dumps(rows,indent=2))
    print(directory.name, [(r['frame'],r['ms']) for r in rows],len(fences),'fences',flush=True)
    targets = [start]+([int(x) for x in seeks.split(',')] if seeks else [])
    visible.validate(rows,targets,[t for t,_ in samples])
    if engine is not None:
        engine.report(directory,rows)
    return rows


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('remote')
    parser.add_argument('directory',type=Path)
    parser.add_argument('--film',default='fast.mp4')
    parser.add_argument('--mode',choices=['direct','ss'],default='ss')
    parser.add_argument('--options',default='')
    parser.add_argument('--diagnostics',action='store_true')
    network = parser.add_mutually_exclusive_group()
    network.add_argument('--cold',action='store_true',help='Empty engine, single capped loopback seeder')
    network.add_argument('--prepared',action='store_true',help='Wait for a complete edge prefetch before selection')
    parser.add_argument('--cap',type=int,default=1048576)
    parser.add_argument('--start',type=int,default=0)
    parser.add_argument('--lead',type=int,default=2500)
    parser.add_argument('--delay',type=int,default=3000)
    parser.add_argument('--interval',type=int,default=2000)
    parser.add_argument('--seeks',default='31375,8625,35125,17625')
    args = parser.parse_args()
    with local_engine(args.remote,args.film if args.cold or args.prepared else None,
                      args.cap,prepared=args.prepared) as urls:
        capture(args.directory,args.remote,urls[args.film],
                mode=args.mode,options=args.options,diagnostics=args.diagnostics,
                start=args.start, lead=args.lead,delay=args.delay,interval=args.interval,
                seeks=args.seeks,engine=urls)
