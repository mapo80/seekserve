"""Measure the lifecycle of the real player without restarting the VM."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import time

from capture import PACKAGE, local_engine, log, shell


def run_cycles(remote, directory, count):
    if not os.environ.get('ANDROID_SERIAL', '').startswith('emulator-'):
        raise RuntimeError('Set ANDROID_SERIAL to the test emulator')
    if shell('getprop','ro.kernel.qemu') != '1':
        raise RuntimeError('Expected an emulator')
    directory.mkdir(exist_ok=False, parents=True)
    tag = 'cycles'+str(time.time_ns())
    (directory/'tag').write_text(tag)
    with local_engine(remote) as media:
        shell('am','start','-S','-n',PACKAGE+'/.MainActivity','--es','url',media['fast.mp4'],
              '--es','mode','ss','--es','run',tag,'--ei','cycles',count,'--es','seeks','15000',
              '--ei','delay',4000,'--ei','interval',1000)
        deadline = time.monotonic() + 22*count + 45
        file = directory/'events.log'
        while time.monotonic()<deadline:
            time.sleep(3)
            events = log(tag)
            if events:
                file.write_text(events+'\n')
            if 'event=DONE' in events or 'event=ERROR' in events:
                break
        (directory/'memory-end.txt').write_text(shell('dumpsys','meminfo','-d',PACKAGE))
        with file.open() as src,(directory/'memory.csv').open('w') as dst:
            subprocess.run([sys.executable,str(Path(__file__).parent.parent/'android_player/check-cycles.py'),
                            tag,'--cycles',str(count)],stdin=src,stdout=dst,check=True)


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('remote')
    p.add_argument('directory',type=Path)
    p.add_argument('--cycles',type=int,default=30)
    a = p.parse_args()
    run_cycles(a.remote,a.directory,a.cycles)
