"""Balanced release A/B on the same headless Android emulator and fixtures."""
import argparse
from collections import defaultdict
import hashlib
import json
from math import ceil
import os
from pathlib import Path
import re
from statistics import median
import subprocess
import sys
import traceback
import zipfile

from capture import adb, capture, local_engine, shell

FILMS = ['fast.mp4','tail.mp4','film.mkv']


def plan(rounds, films):
    for number in range(rounds):
        for i,film in enumerate(films):
            arms = ('control','candidate')
            for arm in (reversed(arms) if (number+i)%2 else arms):
                yield number,arm,film


def summary(records):
    pairs = defaultdict(dict)
    for row in records:
        key = row['film'],row['metric'],row['number']
        if row['arm'] in pairs[key]:
            raise ValueError(f'Duplicate sample at {key}')
        pairs[key][row['arm']] = row['value'] if row['valid'] else None
    groups = defaultdict(list)
    for (film,metric,_),values in pairs.items():
        groups[film,metric].append((values.get('control'), values.get('candidate')))
    results = []
    for (film,metric),samples in sorted(groups.items()):
        valid = [(a,b) for a,b in samples if a is not None and b is not None]
        result = dict(film=film,metric=metric,attempts=len(samples),pairs=len(valid),
                      wins=sum(a>b for a,b in valid),
                      paired_median_delta=round(median([b-a for a,b in valid]),3)
                      if valid else None)
        for i,name in enumerate(('control','candidate')):
            data = sorted(p[i] for p in valid)
            result[name+'_missing'] = sum(p[i] is None for p in samples)
            result[name+'_p50'] = round(median(data),3) if data else None
            result[name+'_p95'] = data[ceil(len(data)*.95)-1] if data else None
        results.append(result)
    return results


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def describe(paths):
    sdk,apk = paths
    with zipfile.ZipFile(apk) as z:
        native = {s.split('/')[-1]:hashlib.sha256(z.read(s)).hexdigest()
                  for s in z.namelist() if s.startswith('lib/arm64-v8a/')}
    return dict(sdk=sha(sdk),apk=sha(apk),native=native)


def collect(directory, number, arm, film, targets, cold, passed, *, prepared=False):
    def read(name,default):
        file=directory/(name+'.json')
        return json.loads(file.read_text()) if file.is_file() else default
    measurements = read('rows',[])
    timings = read('prepared' if prepared else 'cold',{})
    def row(metric, value, exact=False):
        return dict(number=number,arm=arm,film=film,metric=metric,value=value,
                    valid=passed and value is not None, exact=exact)
    if cold or prepared:
        yield row('tap_to_visible', timings.get('tap_to_visible_ms'))
    if prepared:
        yield row('preparation',timings.get('preparation_ms'))
        yield row('select',timings.get('select_ms'))
    elif cold:
        yield row('add_to_frame', timings.get('visible_ms'))
        yield row('add_to_select',timings.get('select_ms'))
    for i,ms in enumerate(targets):
        data = measurements[i] if i<len(measurements) else {}
        metric = f'seek_{i}_{ms}' if i else 'start'
        yield row(metric,data.get('ms'),data.get('exact',False))
        yield row(metric+'_present',data.get('present_ms'))


def run(args):
    if (not re.fullmatch(r'/data/local/tmp/ss-chart-[A-Za-z0-9]+',args.remote)
            or shell('getprop','ro.kernel.qemu') != '1'):
        raise RuntimeError('Supply only the chart directory on the test emulator')
    d = args.output
    d.mkdir(exist_ok=False,parents=True)
    records,errors=[],[]
    arms={'control':args.control,'candidate':args.candidate}
    descriptions={arm:describe(paths) for arm,paths in arms.items()}
    manifest=dict(versions=descriptions,scenario=vars(args),emulator=os.environ['ANDROID_SERIAL'],
                  android=shell('getprop','ro.build.version.sdk'),cpu=shell('getprop','ro.product.cpu.abi'))
    (d/'run.json').write_text(json.dumps(manifest,indent=2,default=str))
    targets = [args.start]+([int(t) for t in args.seeks.split(',')] if args.seeks else [])
    installed = None
    for number,arm,film in plan(args.rounds,args.films):
        sdk,apk = arms[arm]
        case = d/f'{number:02}-{arm}-{film}'
        version=descriptions[arm]
        print('RUN',case.name,'host load',os.getloadavg(),flush=True)
        passed = False
        try:
            if installed is None or installed['apk'] != version['apk']:
                if 'Success' not in adb('install','-r',str(apk),timeout=120):
                    raise RuntimeError('Installation failed')
            if installed is None or installed['sdk'] != version['sdk']:
                adb('push',str(sdk),args.remote+'/libseekserve.so')
            installed=version
            stream = film if args.cold or args.prepared else None
            with local_engine(args.remote,stream,args.cap,prepared=args.prepared) as server:
                capture(case,args.remote,server[film],delay=args.delay,
                        interval=args.interval,seeks=args.seeks,lead=args.lead,
                        engine=server,start=args.start)
            passed = True
        except (ValueError,RuntimeError,subprocess.SubprocessError,OSError) as exc:
            installed = None
            print(f'FAILED {case.name} {exc}',file=sys.stderr,flush=True)
            errors.append(case.name)
            (d/(case.name+'.error')).write_text(traceback.format_exc())
        records.extend(collect(case,number,arm,film,targets,args.cold,passed,
                               prepared=args.prepared))
        (d/'samples.json').write_text(json.dumps(records,indent=2))
        (d/'summary.json').write_text(json.dumps(summary(records),indent=2))
    print('failed attempts',errors)
    return 1 if errors else 0


if __name__ == '__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('remote')
    p.add_argument('output',type=Path)
    p.add_argument('--control',metavar=('SDK','APK'),type=Path,nargs=2,required=True)
    p.add_argument('--candidate',metavar=('SDK','APK'),type=Path,nargs=2,required=True)
    p.add_argument('--rounds',type=int,default=6)
    p.add_argument('--films',choices=FILMS,nargs='+',default=FILMS)
    scenario = p.add_mutually_exclusive_group()
    scenario.add_argument('--cold',action='store_true')
    scenario.add_argument('--prepared',action='store_true')
    p.add_argument('--cap',type=int,default=1048576)
    p.add_argument('--seeks',default='31375,8625,35125,17625')
    p.add_argument('--start',type=int,default=0)
    p.add_argument('--lead',type=int,default=2500)
    p.add_argument('--delay',type=int,default=3000)
    p.add_argument('--interval',type=int,default=1800)
    a=p.parse_args()
    if a.rounds < 1 or len(a.films)!=len(set(a.films)):
        p.error('Use a positive number of rounds and unique films')
    sys.exit(run(a))
