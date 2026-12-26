#!/usr/bin/env bash
# Build the isolated release in build/android-player/fork. No device required.
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$src/../.." && pwd)"
out="${LAB_BUILD_DIR:-$root/build/android-player/fork}"
python3 -B "$src/test/check_cycles_test.py"
mkdir -p "$out"
cd "$out"
if [ ! -f android/gradlew ]; then
    flutter create --platforms android --project-name playerlab --org org.seekserve --no-pub .
    # The Flutter scaffold's counter sample is unrelated to the lab.
    if grep -q 'counter smoke test' test/widget_test.dart; then
        unlink test/widget_test.dart
    fi
fi
cp "$src"/lib/*.dart lib/
cp "$src"/test/*.dart test/
cp "$src"/android/app.gradle.kts android/app/build.gradle.kts
cp "$src"/android/AndroidManifest.xml android/app/src/main/
cp "$src"/android/MainActivity.kt android/app/src/main/kotlin/org/seekserve/playerlab/
# Use the reference app's AGP, Kotlin and Gradle versions even when reusing
# a generated lab directory from an earlier Flutter SDK.
reference="$root/flutter_seekserve_app/android"
cp "$reference"/{build,settings}.gradle.kts android/
cp "$reference"/gradle/wrapper/gradle-wrapper.properties android/gradle/wrapper/

# Resolve the same local packages from the generated build directory as from
# the source tree. No local paths or generated Android files go into git.
python3 - "$src" <<'PY'
from pathlib import Path
import json, os, re, sys
source = Path(sys.argv[1])
def relocate(match):
    path = os.path.relpath(source / match[1])
    return '    path: ' + json.dumps(path)
pub = (source/'pubspec.yaml').read_text()
Path('pubspec.yaml').write_text(re.sub(r'^    path: (.+)$', relocate, pub, flags=re.MULTILINE))
PY
flutter pub get --offline || flutter pub get
python3 - "$root" <<'PY'
from pathlib import Path
from urllib.parse import urljoin, urlsplit, unquote
import json, shutil, sys
config = Path('.dart_tool/package_config.json').resolve()
packages = {p['name']: p['rootUri'] for p in json.loads(config.read_text())['packages']}
for name in ['media_kit', 'media_kit_video', 'media_kit_libs_android_video']:
    path = Path(unquote(urlsplit(urljoin(config.as_uri(), packages[name])).path)).resolve()
    expected = Path(sys.argv[1]) / 'external' / 'media_kit' / name
    if path != expected.resolve():
        raise SystemExit(f'Expected {expected}, resolved {path}')
    print(f'{name} = {path}')

# Gradle can reuse the previous kernel when only a package path changes.
# Invalidate just generated Flutter outputs, leaving native build caches intact.
controller = Path(sys.argv[1]).resolve() / 'external/media_kit/media_kit_video/lib/src/video_controller/android_video_controller.dart'
kernels = Path('.dart_tool/flutter_build')
for depfile in kernels.glob('*/kernel_snapshot_program.d'):
    deps = depfile.read_text().replace(r'\ ', ' ')
    if 'android_video_controller.dart' in deps and str(controller) not in deps:
        print(f'Invalidating Flutter outputs for a different controller: {depfile}')
        for output in (kernels, Path('build/app/intermediates/flutter/release')):
            if output.is_dir():
                shutil.rmtree(output)
        break
PY
dart analyze lib test/plan_test.dart
flutter test --no-pub -r expanded test/plan_test.dart
flutter build apk --release --no-pub --target-platform android-arm64
apk=build/app/outputs/flutter-apk/app-release.apk
python3 - "$apk" <<'PY'
from pathlib import Path
import sys, zipfile
apk = Path(sys.argv[1])
with zipfile.ZipFile(apk) as archive:
    entries = [f for f in archive.infolist() if f.filename.startswith('lib/')]
    expected = {'lib/arm64-v8a/' + f for f in ['libapp.so', 'libflutter.so', 'libmpv.so', 'libmediakitandroidhelper.so']}
    if {f.filename for f in entries} != expected or any(f.compress_type for f in entries):
        raise SystemExit('APK expected only uncompressed arm64 Flutter and media libraries')
print(apk.resolve(), apk.stat().st_size, 'bytes')
PY
