"""Exercise the Android consumer check against synthetic resolved paths and APK entries."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from zipfile import ZipFile

CHECK = Path(__file__).resolve().parents[1] / 'scripts/check-flutter-consumer.py'


def elf(machine, payload):
    bits = 1 if machine == 40 else 2
    return b'\x7fELF' + bytes([bits, 1, 1]) + bytes(9) + b'\x03\0' + machine.to_bytes(2, 'little') + payload


class Consumer(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='SDK with spaces ')
        self.addCleanup(temporary.cleanup)
        home = Path(temporary.name)
        self.app = home / 'app'
        self.config = self.app / '.dart_tool/package_config.json'
        self.config.parent.mkdir(parents=True)
        self.plugins = self.app / '.flutter-plugins-dependencies'
        self.apk = home / 'release.apk'
        self.engine = home / 'libseekserve.so'
        self.engine.write_bytes(elf(183,b'current'))
        self.names = ['libapp.so','libflutter.so','libseekserve.so','libmpv.so','libmediakitandroidhelper.so']
        self.paths = {}
        for name in ['flutter_seekserve','flutter_seekserve_ui','media_kit',
                     'media_kit_video','media_kit_libs_android_video']:
            base = home / 'checked out'
            path = base / name if name.startswith('flutter_') else base / 'external/media_kit' / name
            path.mkdir(parents=True)
            (path/'pubspec.yaml').write_text('name: '+name+'\n')
            self.paths[name] = path
        self.resolve()
        self.package()

    def resolve(self):
        pkgs = [dict(name=name,rootUri=path.as_uri()+'/') for name,path in self.paths.items()]
        self.config.write_text(json.dumps(dict(packages=pkgs)))
        plugins = [dict(name=name,path=str(self.paths[name])) for name in
                   ['flutter_seekserve','media_kit_video','media_kit_libs_android_video']]
        self.plugins.write_text(json.dumps(dict(plugins=dict(android=plugins))))

    def package(self, extra=None):
        with ZipFile(self.apk,'w') as archive:
            for name in self.names:
                archive.writestr('lib/arm64-v8a/'+name,self.engine.read_bytes())
            for key, data in (extra or {}).items():
                archive.writestr('lib/'+key, data)

    def verify(self, error='', *artifacts):
        run = subprocess.run([sys.executable,CHECK,self.app,self.apk,self.engine,*artifacts],
                             capture_output=True,text=True)
        if error:
            self.assertNotEqual(run.returncode,0)
            self.assertIn(error,run.stderr)
        else:
            self.assertEqual(run.returncode,0,run.stderr)
            self.assertIn('PASS',run.stdout)

    def test_one_checkout_and_relative_uri(self):
        doc = json.loads(self.config.read_text())
        doc['packages'][0]['rootUri']='../../checked%20out/flutter_seekserve/'
        self.config.write_text(json.dumps(doc))
        self.verify()

    def test_mixed_checkout(self):
        self.paths['media_kit'] = self.app/'hosted'
        self.resolve()
        self.verify('media_kit')

    def test_stale_plugin_registration(self):
        self.plugins.write_text('{"plugins":{"android":[]}}')
        self.verify('plugin')

    def test_missing_helper(self):
        self.names.remove('libmediakitandroidhelper.so')
        self.package()
        self.verify('libmediakitandroidhelper.so')

    def test_stale_sdk_in_apk(self):
        self.engine.write_bytes(elf(183,b'updated'))
        self.verify('engine differs')

    def test_orphan_abi(self):
        self.package({'x86_64/libdartjni.so':elf(62,b'jni')})
        self.verify('ABI')

    def test_multi_abi_and_wrong_machine(self):
        other = self.engine.with_name('x64.so')
        other.write_bytes(elf(62,b'x64'))
        files = {'x86_64/'+n:other.read_bytes() for n in self.names}
        self.package(files)
        self.verify('',other)
        files['x86_64/libmpv.so'] = elf(183,b'wrong')
        self.package(files)
        self.verify('libmpv.so',other)

    def test_duplicate_abi_input(self):
        self.verify('duplicate',self.engine)

    def test_media_only_abi_is_not_an_engine_target(self):
        other = self.engine.with_name('arm32.so')
        other.write_bytes(elf(40,b'arm32'))
        self.package({'armeabi-v7a/'+n:other.read_bytes() for n in self.names})
        self.verify('Unsupported ELF architecture', other)


if __name__ == '__main__':
    unittest.main()
