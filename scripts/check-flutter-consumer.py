#!/usr/bin/env python3
"""Verify one checkout of the Flutter player and the native payload of its release APK."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import sys
from urllib.parse import unquote, urljoin, urlsplit
from zipfile import BadZipFile, ZipFile

PACKAGES = {
    'flutter_seekserve': 'flutter_seekserve',
    'flutter_seekserve_ui': 'flutter_seekserve_ui',
    'media_kit': 'external/media_kit/media_kit',
    'media_kit_video': 'external/media_kit/media_kit_video',
    'media_kit_libs_android_video': 'external/media_kit/media_kit_libs_android_video',
}
LIBS = {'libapp.so', 'libflutter.so', 'libseekserve.so', 'libmpv.so',
        'libmediakitandroidhelper.so'}
MACHINES = {(1, 40): 'armeabi-v7a', (2, 183): 'arm64-v8a', (2, 62): 'x86_64'}


def check_packages(app):
    config = (app / '.dart_tool/package_config.json').resolve()
    entries = json.loads(config.read_text())['packages']
    roots = {}
    for entry in entries:
        name = entry['name']
        if name not in PACKAGES:
            continue
        uri = urlsplit(urljoin(config.as_uri(), entry['rootUri']))
        if name in roots or uri.scheme != 'file' or uri.netloc:
            raise ValueError(f'{name} has a duplicate or non-local resolution')
        roots[name] = Path(unquote(uri.path)).resolve()
    if missing := PACKAGES.keys() - roots.keys():
        raise ValueError(f'Missing packages {sorted(missing)}. Run flutter pub get.')
    checkout = roots['flutter_seekserve'].parent
    for name, relative in PACKAGES.items():
        path = roots[name]
        if path != (checkout / relative).resolve() or not (path/'pubspec.yaml').is_file():
            raise ValueError(f'{name} is missing or comes from a different checkout: {path}')
    registry = json.loads((app / '.flutter-plugins-dependencies').read_text())
    android = registry['plugins']['android']
    for name in ('flutter_seekserve', 'media_kit_video', 'media_kit_libs_android_video'):
        actual = [Path(row['path']).resolve() for row in android if row['name'] == name]
        if actual != [roots[name]]:
            raise ValueError(f'Stale Android plugin registration for {name}. Run flutter pub get.')
    print('PASS Flutter packages and Android plugin paths', checkout)


def abi(header, name):
    if (header[:4] != b'\x7fELF' or header[5:7] != b'\x01\x01' or
            header[16:18] != b'\x03\x00' or len(header) < 20):
        raise ValueError(f'Expected a little-endian ELF shared library in {name}')
    machine = (header[4], int.from_bytes(header[18:20], 'little'))
    if machine not in MACHINES:
        raise ValueError(f'Unsupported ELF architecture {machine} in {name}')
    return MACHINES[machine]


def check_apk(apk, engines):
    expected = {}
    for path in engines:
        data = path.read_bytes()
        target = abi(data, path)
        if target in expected:
            raise ValueError(f'duplicate engine for {target}')
        expected[target] = sha256(data).hexdigest()

    with ZipFile(apk) as archive:
        bundled = {}
        for file in archive.infolist():
            parts = file.filename.split('/')
            if len(parts) != 3 or parts[0] != 'lib' or not parts[2].endswith('.so'):
                continue
            _, target, name = parts
            entries = bundled.setdefault(target, {})
            if name in entries:
                raise ValueError(f'duplicate APK entry {file.filename}')
            entries[name] = file
        if bundled.keys() != expected.keys():
            raise ValueError(f'APK ABI set {sorted(bundled)} differs from engines {sorted(expected)}')
        for target, entries in sorted(bundled.items()):
            if missing := LIBS - entries.keys():
                raise ValueError(f'{target} missing {sorted(missing)}')
            for name in sorted(LIBS):
                data = archive.read(entries[name])
                if abi(data, name) != target:
                    raise ValueError(f'{name} has the wrong ELF architecture for {target}')
                digest = sha256(data).hexdigest()
                if name == 'libseekserve.so' and digest != expected[target]:
                    raise ValueError(f'{target} engine differs from the supplied SDK binary')
                print(target, name, len(data), digest)
    print('PASS release APK architecture, required libraries and engine digest')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path, help='Flutter application folder after flutter pub get')
    parser.add_argument('apk', type=Path, help='Release APK containing the engine and full player')
    parser.add_argument('engines', type=Path, nargs='+', help='One stripped libseekserve.so per ABI')
    args = parser.parse_args()
    try:
        check_packages(args.app)
        check_apk(args.apk, args.engines)
    except (OSError, KeyError, TypeError, ValueError, BadZipFile) as exc:
        sys.exit(f'FAIL {exc}')


if __name__ == '__main__':
    main()
