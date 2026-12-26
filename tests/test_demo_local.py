"""Loopback smoke test. Run with the path to a built seekserve-demo binary."""
import http.client
import os
from pathlib import Path
import re
import selectors
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from urllib.parse import parse_qs, urlsplit

DEMO = Path('build/slim/seekserve-demo/seekserve-demo').resolve()


def read_url(process):
    output = bytearray()
    deadline = time.monotonic() + 10
    with selectors.DefaultSelector() as selector:
        selector.register(process.stdout, selectors.EVENT_READ)
        while selector.select(max(0, deadline - time.monotonic())):
            chunk = os.read(process.stdout.fileno(), 4096)
            if not chunk:
                break
            output.extend(chunk)
            match = re.search(rb'Stream URL: (http://[^\s]+)\s', output)
            if match:
                return urlsplit(match[1].decode('ascii'))
    raise AssertionError('No stream URL from demo\n' + output.decode(errors='replace'))


class DemoLocalFile(unittest.TestCase):
    def test_range_across_pieces_and_shutdown_with_pending_reader(self):
        data = bytes(range(256)) * 8192 + b'last'
        with tempfile.TemporaryDirectory() as folder:
            media = Path(folder) / 'local sample.mp4'
            media.write_bytes(data)
            with subprocess.Popen(
                [str(DEMO), '--local-file', str(media)], cwd=folder,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            ) as process:
                try:
                    url = read_url(process)
                    self.assertEqual((url.scheme, url.hostname), ('http', '127.0.0.1'))
                    self.assertGreater(url.port, 0)
                    self.assertRegex(url.path, r'^/stream/[0-9a-f]+/0$')
                    self.assertTrue(parse_qs(url.query)['token'][0])
                    target = f'{url.path}?{url.query}'

                    def request(method='GET', path=target, **headers):
                        conn = http.client.HTTPConnection(url.hostname, url.port, timeout=5)
                        try:
                            conn.request(method, path, headers=headers)
                            response = conn.getresponse()
                            return response.status, response.headers, response.read()
                        finally:
                            conn.close()

                    status, headers, body = request('HEAD')
                    self.assertEqual((status, body), (200, b''))
                    self.assertEqual(int(headers['Content-Length']), len(data))
                    self.assertEqual(headers['Accept-Ranges'], 'bytes')
                    self.assertEqual(headers['Content-Type'], 'video/mp4')
                    start, end = (1 << 20) - 7, (1 << 20) + 99
                    status, headers, body = request(Range=f'bytes={start}-{end}')
                    self.assertEqual(status, 206)
                    self.assertEqual(headers['Content-Range'], f'bytes {start}-{end}/{len(data)}')
                    self.assertEqual(body, data[start:end + 1])
                    self.assertEqual(request(Range='bytes=-4')[2], b'last')
                    self.assertEqual(request(Range=f'bytes={len(data)}-')[0], 416)
                    self.assertEqual(request(path=url.path + '?token=wrong')[0], 403)

                    # Keep an incomplete HTTP request alive during shutdown.
                    with socket.create_connection((url.hostname, url.port), timeout=5) as pending:
                        pending.sendall(b'GET / HTTP/1.1\r\n')
                        self.assertEqual(request('HEAD')[0], 200)
                        process.communicate(b'\n', timeout=5)
                        self.assertEqual(process.returncode, 0)
                        try:
                            self.assertEqual(pending.recv(1), b'')
                        except ConnectionResetError:
                            pass
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.wait()


if __name__ == '__main__':
    if len(sys.argv) > 1 and not sys.argv[1].startswith('-'):
        DEMO = Path(sys.argv.pop(1)).resolve()
    unittest.main()
