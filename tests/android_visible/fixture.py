"""Generate an original silent test chart with two complementary frame counters."""
import hashlib
from pathlib import Path
import subprocess
import sys

from visible import FPS, pattern


def make_film(folder):
    filters = []
    for y, invert in [(108, False), (378, True)]:
        filters.append(f'drawbox=x=0:y={y}:w=iw:h=54:c=black:t=fill')
        for col, bit in enumerate(pattern(0)):
            cond = ''
            if 5 <= col < 15:
                cond = f":enable='eq(mod(floor(n/{1<<(col-5)}),2),{int(not invert)})'"
            elif bit == invert:
                continue
            filters.append(f'drawbox=x={48*col}:y={y}:w=48:h=54:c=white:t=fill'+cond)
    subprocess.run(['ffmpeg','-v','error','-nostdin','-y','-f','lavfi','-i',
                    f'testsrc2=size=960x540:rate={FPS}', '-t','40','-an','-vf',
                    ','.join(filters),'-threads','4','-c:v','libx264','-preset','veryfast',
                    '-b:v','2200k','-g','48','-keyint_min','48','-sc_threshold','0',
                    'tail.mp4'], cwd=folder, check=True)
    for name,args in [('fast.mp4',['-movflags','+faststart']),('film.mkv',[])]:
        subprocess.run(['ffmpeg','-nostdin','-v','error','-y','-i','tail.mp4','-c','copy',
                        *args,name],cwd=folder,check=True)
    for name in ['fast.mp4','tail.mp4','film.mkv']:
        torrent(folder/name)


def make_ui_film(folder):
    """Long enough for precise scrubbing, with two selectable silent tracks."""
    segment = folder/'ui-source.mp4'
    subprocess.run(['ffmpeg','-nostdin','-v','error','-y','-f','lavfi','-i',
                    f'testsrc2=size=640x360:rate={FPS}', '-t','4','-an','-threads','2',
                    '-c:v','libx264','-preset','veryfast','-crf','30','-g','48',str(segment)],
                   check=True)
    subprocess.run(['ffmpeg','-nostdin','-v','error','-y','-stream_loop','44','-i',str(segment),
                    '-f','lavfi','-i','anullsrc=r=44100:cl=mono','-map','0:v','-map','1:a',
                    '-map','1:a','-t','180','-c:v','copy','-c:a','aac',
                    '-metadata:s:a:0','language=eng','-metadata:s:a:0','title=English',
                    '-metadata:s:a:1','language=ita','-metadata:s:a:1','title=Italian',
                    str(folder/'ui.mkv')],check=True)
    segment.unlink()
    torrent(folder/'ui.mkv')


def torrent(path, piece_size=512*1024):
    video = path.read_bytes()
    pieces = b''.join(hashlib.sha1(video[i:i+piece_size]).digest()
                     for i in range(0,len(video),piece_size))
    def field(raw):
        return str(len(raw)).encode() + b':' + raw
    info = (b'd6:lengthi'+str(len(video)).encode()+b'e4:name'+field(path.name.encode())
            +b'12:piece lengthi'+str(piece_size).encode()+b'e6:pieces'+field(pieces)
            +b'7:privatei1ee')
    path.with_name(path.name+'.torrent').write_bytes(b'd4:info'+info+b'e')
    path.with_name(path.name+'.hash').write_text(hashlib.sha1(info).hexdigest())


if __name__ == '__main__':
    dest = Path(sys.argv[1])
    dest.mkdir(parents=True,exist_ok=True)
    make_film(dest)
    make_ui_film(dest)
