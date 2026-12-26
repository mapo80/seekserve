#!/usr/bin/env python3
"""Exercise the pinned ZIP downloader with tiny deterministic HTTP responses."""
import hashlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile


def digest(b):
    return hashlib.sha256(b).hexdigest()


spec = importlib.util.spec_from_file_location('symbols', Path(__file__).with_name('media-symbols.py'))
symbols = importlib.util.module_from_spec(spec)
spec.loader.exec_module(symbols)


class AndroidSymbols(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.cache = Path(tmp.name) / 'symbols.bin'
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, 'w') as archive:
            for name in ('arm64-v8a', 'armeabi-v7a', 'x86_64'):
                archive.writestr(f'prefix/{name}/lib/test.a', name.encode())
            archive.writestr('prefix/other/lib/test.a', b'other ABI')
        self.body = buf.getvalue()
        with zipfile.ZipFile(buf) as archive:
            members = archive.infolist()
            symbols.ENTRIES = {}
            for entry, following in zip(members, members[1:]):
                start, end = entry.header_offset, following.header_offset
                symbols.ENTRIES[entry.filename.split('/')[1]] = (
                    start, end, digest(self.body[start:end]))
            start = archive.start_dir
        symbols.TOTAL = len(self.body)
        symbols.SHA = digest(self.body)
        symbols.DIRECTORY = (start, len(self.body), digest(self.body[start:]))
        self.requests = []

    def fetch(self, mode, abi='arm64-v8a'):
        def response(url, first, last):
            self.requests.append((first, last))
            if mode == 'full':
                return 200, '', self.body
            if mode == 'bad-full':
                # A changed byte only in the discarded ABI still invalidates the full archive.
                return 200, '', self.body.replace(b'other ABI', b'wrong ABI')
            data = self.body[first:last + 1]
            if mode == 'corrupt' and first:
                data = data[:-1] + b'X'
            if mode == 'wrong-offset':
                first += 1
            header = f'bytes {first}-{last}/{len(self.body)}'
            return 206, header, data
        with patch.object(symbols, 'request', response):
            return symbols.download('fixture', self.cache, abi)

    def test_selects_only_requested_abi_and_directory_then_hits_cache(self):
        for abi, entry in symbols.ENTRIES.items():
            with self.subTest(abi=abi):
                self.requests.clear()
                data = self.fetch('partial', abi)
                self.assertEqual(self.requests, [(a, b - 1) for a, b, _ in (entry, symbols.DIRECTORY)])
                self.assertLess(len(data), len(self.body))
                self.assertNotIn(b'other ABI', data)
                self.assertEqual(self.fetch('partial', abi), data)
                self.assertEqual(len(self.requests), 2)
                with tempfile.TemporaryDirectory() as out:
                    symbols.extract(data, Path(out), abi)
                    self.assertEqual((Path(out) / f'prefix/{abi}/lib/test.a').read_bytes(), abi.encode())
                    self.assertEqual([p.name for p in (Path(out) / 'prefix').iterdir()], [abi])
                self.cache.unlink()

    def test_rejects_another_architecture_in_cache(self):
        self.fetch('partial', 'armeabi-v7a')
        with self.assertRaises(ValueError):
            self.fetch('partial', 'x86_64')

    def test_200_fallback_checks_entire_archive(self):
        self.assertNotIn(b'other ABI', self.fetch('full'))
        self.assertEqual(len(self.requests), 1)
        self.cache.unlink()
        with self.assertRaises(ValueError):
            self.fetch('bad-full')
        self.assertFalse(self.cache.exists())

    def test_rejects_offset_even_with_correct_bytes(self):
        with self.assertRaises(ValueError):
            self.fetch('wrong-offset')
        self.assertFalse(self.cache.exists())

    def test_rejects_corrupt_directory_and_cache(self):
        with self.assertRaises(ValueError):
            self.fetch('corrupt')
        self.assertFalse(self.cache.exists())
        self.cache.write_bytes(self.fetch('partial')[:-1])
        with self.assertRaises(ValueError):
            self.fetch('partial')


if __name__ == '__main__':
    unittest.main(verbosity=2)
