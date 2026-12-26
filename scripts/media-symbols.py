#!/usr/bin/env python3
"""Read only the selected ABI and the directory of the pinned v1.1.7 symbol ZIP."""
import hashlib
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zipfile


TOTAL = 144994685
SHA = '4b2e5a007112897015880a498cafb442aef67b482f588c6da73bc80c6dca24df'
# Exclusive ends. Hashes computed from the verified release archive.
ENTRIES = {
    'arm64-v8a': (0, 35805079, 'f9e7b00745b52dd6a2604b2df1456511cbf88f34367890a3872ffed15bc20e4b'),
    'armeabi-v7a': (35805079, 71186609, 'a09425257a6a65bef96e3ffa404d84f9b45d58db39babc581fe0dd97df73e5d1'),
    'x86_64': (105922372, 144977771, '344fb91501731744e2df83fdf8ae8b1f4f33e2ef671fedf863feb1d8ea20fb17'),
}
DIRECTORY = (144977771, TOTAL, '9cf77c8c263ec9a9c784c98cd03919e1caa018dce7cdfd14020e2a2c25a37d7b')


def request(url, first, last):
    with tempfile.TemporaryDirectory(dir='.') as tmp:
        headers, body = Path(tmp) / 'headers', Path(tmp) / 'body'
        status = subprocess.check_output([
            'curl', '--fail', '--location', '--silent', '--show-error', '--retry', '3',
            '--max-time', '600', '--max-filesize', str(TOTAL), '--range', f'{first}-{last}',
            '--dump-header', headers, '--output', body, '--write-out', '%{http_code}', url,
        ])
        final = headers.read_text(encoding='latin-1').strip().split('\n\n')[-1]
        fields = re.findall(r'(?im)^content-range:[ \t]*(.*)$', final)
        return int(status), fields[0].strip() if len(fields) == 1 else '', body.read_bytes()


def verify(data, parts):
    pos = 0
    for start, stop, expected in parts:
        end = pos + stop - start
        if hashlib.sha256(data[pos:end]).hexdigest() != expected:
            raise ValueError(f'Bad SHA256 for symbol ZIP bytes {start}-{stop - 1}')
        pos = end
    if len(data) != pos:
        raise ValueError('Unexpected symbol ZIP length')
    return data


def download(url, cache, abi):
    parts = ENTRIES[abi], DIRECTORY
    if cache.exists():
        return verify(cache.read_bytes(), parts)
    payload = b''
    for start, stop, _ in parts:
        status, content_range, data = request(url, start, stop - 1)
        if status == 200:
            # A server ignoring Range must provide the exact full archive.
            if len(data) != TOTAL or hashlib.sha256(data).hexdigest() != SHA:
                raise ValueError('Bad SHA256 for complete symbol ZIP')
            payload = b''.join(data[a:b] for a, b, _ in parts)
            break
        if (status != 206 or content_range != f'bytes {start}-{stop - 1}/{TOTAL}'
                or len(data) != stop - start):
            raise ValueError(f'Unexpected HTTP {status} Content-Range {content_range}')
        payload += data
    verify(payload, parts)
    with tempfile.TemporaryDirectory(dir=cache.parent) as tmp:
        file = Path(tmp) / 'verified'
        file.write_bytes(payload)
        file.replace(cache)
    return payload


def extract(data, output, abi):
    parts = ENTRIES[abi], DIRECTORY
    # Keep offsets intact for the standard ZIP reader without storing other ABIs.
    with tempfile.TemporaryFile(dir=output) as sparse:
        pos = 0
        for start, stop, _ in parts:
            sparse.seek(start)
            sparse.write(data[pos:pos + stop - start])
            pos += stop - start
        with zipfile.ZipFile(sparse) as archive:
            members = [m for m in archive.namelist() if m.startswith(f'prefix/{abi}/lib/')]
            archive.extractall(output, members)


if __name__ == '__main__':
    extract(download(sys.argv[1], Path(sys.argv[2]), sys.argv[3]), Path.cwd(), sys.argv[3])
