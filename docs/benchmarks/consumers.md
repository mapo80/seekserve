# Flutter consumers from another checkout

The [standalone app](../../flutter_seekserve_app/pubspec.yaml) can use either a
local SeekServe checkout or a single Git revision. Use the same source for
all packages from this repository. Pub rejected a test consumer that combined
`flutter_seekserve_ui` from Git and `media_kit` from pub.dev, even when the
version numbers matched.

## Git integration

For **v0.6.0**, replace all four `FULL_COMMIT_SHA` placeholders with the
same 40-character commit ID. A tag name in `ref` can cause Pub to reject
the app's direct and transitive dependencies. The release commit must be
available on the remote, including the native build scripts and patches.

Merge the following entries into the app's `pubspec.yaml`. Keep a single
`dependencies` section. These entries match the standalone app.

```yaml
dependencies:
  flutter:
    sdk: flutter
  flutter_seekserve:
    git:
      url: https://github.com/mapo80/seekserve.git
      ref: FULL_COMMIT_SHA
      path: flutter_seekserve
  flutter_seekserve_ui:
    git:
      url: https://github.com/mapo80/seekserve.git
      ref: FULL_COMMIT_SHA
      path: flutter_seekserve_ui
  media_kit:
    git:
      url: https://github.com/mapo80/seekserve.git
      ref: FULL_COMMIT_SHA
      path: external/media_kit/media_kit
  media_kit_libs_ios_video: ^1.1.4
  media_kit_libs_android_video:
    git:
      url: https://github.com/mapo80/seekserve.git
      ref: FULL_COMMIT_SHA
      path: external/media_kit/media_kit_libs_android_video
  path_provider: ^2.1.4
```

Run this once from the app directory. It reads the commit behind the
annotated release tag, replaces the four placeholders and runs Pub.
If you already have the tagged checkout, you can get the same ID with
`git -C "$SEEKSERVE" rev-list -n 1 v0.6.0`.

```bash
python3 - <<'PY'
from pathlib import Path
import re
import subprocess

url = "https://github.com/mapo80/seekserve.git"
commit = subprocess.check_output(
    ["git", "ls-remote", "--exit-code", url, "refs/tags/v0.6.0^{}"],
    text=True,
).split()[0]
file = Path("pubspec.yaml")
text = file.read_text()
if not re.fullmatch("[0-9a-f]{40}", commit) or text.count("FULL_COMMIT_SHA") != 4:
    raise SystemExit("Check the tag and the four Git entries in pubspec.yaml")
file.write_text(text.replace("FULL_COMMIT_SHA", commit))
print("SeekServe commit", commit)
subprocess.run(["flutter", "pub", "get"], check=True)
PY
```

Pub followed the UI package's relative dependency on `media_kit_video` to
the same Git revision. Apps that import `package:media_kit_video` directly
should also declare it with the same URL and commit and the path
`external/media_kit/media_kit_video`. The plugin alone resolves without the
player packages. The iOS playback package still comes from pub.dev.

In `pubspec.lock`, check `flutter_seekserve`, `flutter_seekserve_ui`,
`media_kit`, `media_kit_video` and `media_kit_libs_android_video`. All five
must have the same Git URL and the printed commit as both `ref` and
`resolved-ref`. Keep the app's lockfile in source control.

## Local development

Keep the checkout layout intact. The UI depends on its siblings through
relative paths. For another application on the same machine, use local
`path` entries to the four directories above, as in the standalone app.
Run these commands from the repository root, including when its path contains
spaces. The script runs every analysis and reports a failure at the end if
any analysis failed, including deprecations under strict analysis.

```bash
set -e
status=0
for package in flutter_seekserve flutter_seekserve/example flutter_seekserve_ui flutter_seekserve_app; do
  (
    cd "$package"
    flutter pub get
    flutter test --no-pub -r expanded
  )
  (cd "$package" && flutter analyze --no-pub) || status=1
done
(cd flutter_seekserve_app && flutter pub deps --json)
(cd external/media_kit/media_kit && dart pub get && dart analyze && dart test -r expanded)
test "$status" -eq 0
```

For a separate Git consumer, use the same commands in that app's directory.
To reproduce the Git comparison before pushing a **committed** checkout, copy
the standalone app's `lib/`, `test/` and `pubspec.yaml` into an independent
directory. Replace the four path dependencies with the Git entries above.
For the local test only, get the URL and revision from the checkout with
`python3 -c 'from pathlib import Path; print(Path.cwd().as_uri())'` and
`git rev-parse HEAD`. A file URL preserves spaces in the repository path.
Use `flutter pub get --offline` when the hosted dependencies are cached.

### Regression test for Git tags

On 26 December 2026 a temporary bare repository had a local annotated
`v0.6.0` tag pointing to `24b1aa50c4e0606db39df65e253ccdc76e2888e2`.
This was a test fixture. Resolve the published tag for installation.

On Flutter 3.50.4 with Dart 3.14.4, `flutter pub get --offline` failed
when the app used the tag name in all four Git entries. Pub resolved the
UI's relative dependency on `media_kit` to the commit ID and reported a
conflict with the app's direct dependency on the same package by tag.
The failure reproduced with both a URL containing spaces and one without.
Changing only the four refs to the full commit ID resolved all five
packages at that commit. Analysis and all seven app tests passed.

## 0.6.0 release candidate

On 26 December 2026 the standalone app was exported from commit
`3e677e4997178c6c3c3373a68c2987a0f27af752` into a fresh directory on
macOS arm64. A separate bare Git repository had an annotated local
`v0.6.0` tag at that commit. The test copied the corrected YAML and
Python command from this guide, replacing only the GitHub URL with the
local file URL. The app, repository and private Pub cache paths contained
spaces. This checks installation before publication. The local tag and
APK hashes identify this test run only.

Flutter 3.50.4 and Dart 3.14.4 resolved 60 packages including the app.
All five Git packages had the expected URL, commit ID and package paths.
Android registered all three native plugins from the same checkout.
Static analysis passed and all 16 standalone app tests passed. The
[separate plugin example suite](subtitle-preferences.md#regression-checks)
passed all 12 tests. These are host tests with controlled inputs.

The [release build](#android-packaging) used the arm64 engine from that
revision and a private copy of the compiled media cache. The test APK
used the local debug key. Its minimum SDK was 28. Only `arm64-v8a` was
advertised. The launcher in the manifest matched the `MainActivity` class
definition in `classes.dex`. Signature verification, 16 KB ZIP alignment,
the [consumer check](../../scripts/check-flutter-consumer.py) and the
Java 17 check on all eight video plugin classes passed.

| Candidate artifact | Bytes | SHA-256 |
| --- | ---: | --- |
| Standalone APK | 29,533,876 | `d50a90c4d9cb3639f1743b52474519e03ed31bcb1572e5b310397cc9872733be` |
| Bundled `libseekserve.so` | 3,310,272 | `294a153188cdc50619a63c93b97f878d27df2f73ddb6c17f7033c12c40e0095b` |
| Bundled `libmpv.so` | 9,779,696 | `7f34e69e97cc610940f9bd95c0bb168925633e4ed307a44140dafe3f9f3c9c1f` |
| Bundled `libmediakitandroidhelper.so` | 9,656 | `104ffc2c4d7fae9be9186876204cdb94705fa9aa03dd49ed6f965e40041b491a` |

This packaging check did not run the app on a device or test resolution
from the published GitHub tag.

## Earlier 0.6.0 development snapshot

On 26 December 2026 a clean app directory on macOS arm64 used Git commit
`537a2474ec33186dcedc255e3ef875febe3532ec`. The app came from
`git archive` of `flutter_seekserve_app` at that commit. Its four local
dependencies were replaced with Git declarations using a local file URL
and that exact commit ID. The fifth package, `media_kit_video`, resolved transitively.
The app and private Pub cache paths both contained spaces.

Flutter 3.50.4 with Dart 3.14.4 resolved all five packages to the same
commit with `flutter pub get --offline`. Static analysis passed and all
seven app tests passed. The app graph from `flutter pub deps --json`
contained 60 packages including the app, down from 74 in the 0.5.7
comparison below. Fourteen packages disappeared, including `wakelock_plus`.
No packages were added. Only the two SeekServe package versions changed.

The [Android packaging commands](#android-packaging) produced a signed
arm64-only release APK of 29,465,624 bytes. Its SHA-256 was
`48975b2dd213c125f5a883a4ed080e18212c75b1855ea8a36c2f66cc5c73f173`.
The consumer check verified all five package paths, three Android plugin
registrations and the native libraries. The bundled engine matched the
0.6.0 development input byte for byte, with SHA-256
`4f6ed84fc56315afd751ff7736167e1f80c5272b6e28b78601dba7140561963e`.
`apksigner verify` and `zipalign -c -P 16 4` passed. The manifest required
API 28. The build reused a private copy of the compiled arm64 player cache.
This run covered local Git resolution and packaging. It did not download
the SDK from GitHub or launch the app on a device.

### Java 17 on Android

The original build emitted three compiler warnings about Java 8 options.
All eight compiled classes from `media_kit_video` had class file major
version 52 (Java 8). A second checkout used the same lockfile and changed
only the Java source and target levels in the
[video plugin](../../external/media_kit/media_kit_video/android/build.gradle).
All eight classes then had major version 61 (Java 17) and the three warnings
disappeared. The plugin and app minimum SDK settings were unchanged.

The second APK passed the same checks and had exactly the same size. Its
SHA-256 was `37b4cb00ecf8a89964accca0384193d987ebbe1410547dda1928f7912175cb8a`.
The DEX files and the SeekServe, mpv, JNI helper and Flutter engine libraries
were identical. Only `libapp.so` and `libdartjni.so` changed among ZIP entries
across the two build directories. These digests identify the tested APKs
and do not imply bit-for-bit reproducibility across Macs.

## Dependency graph on 0.5.7

The test snapshot used the 0.5.7 manifests during development of 0.6.0.
The measurements below apply to this snapshot.
The macOS arm64 test resolved the same standalone app twice per Flutter SDK.
The first copy used relative paths. The second used a separate Git repository
with a pinned commit containing a snapshot of the working packages. The
checkout, local Git repository and Pub cache all had spaces in their paths.
The test did not fetch the SeekServe packages from GitHub.

| SDK | Dart | Total packages with path dependencies | Total with Git dependencies |
| --- | --- | ---: | ---: |
| Flutter 3.38.9 before trimming the core | 3.10.8 | 76 | 76 |
| Flutter 3.38.9 | 3.10.8 | 73 | 73 |
| Flutter 3.50.4 | 3.14.4 | 74 | 74 |

Each pair had identical dependency edges and versions. All five SeekServe
package roots, three Android plugin paths and four media build scripts
resolved under the expected checkout. The five app source files and two
test files matched byte for byte across the two consumers.

The player core now depends directly on `collection`, `meta`, `path`,
`synchronized` and `uri_parser`. The app graph lost `uuid`,
`safe_local_storage` and `fixnum` on 3.38.9 without any other version
changes. None of the three remained as a transitive dependency on either
SDK. Flutter 3.50.4 adds `listen` through the framework.

## Host checks on 0.5.7

Both example apps used the shared player. Each SDK ran a separate copy of
the source tree. The counts below refer to passing tests. The Git consumer
had its own lockfile and fetched the five SDK packages from the local test
repository. The three media forks were kept at the snapshot with the five
core dependencies for the duration of this comparison.

| Consumer | Flutter 3.38.9 | Flutter 3.50.4 |
| --- | ---: | ---: |
| `external/media_kit/media_kit` | 20 | 20 |
| `flutter_seekserve` | 33 | 33 |
| `flutter_seekserve/example` | 11 | 11 |
| `flutter_seekserve_app` | 7 | 7 |
| Same app in a separate directory, pinned Git SHA | 7 | 7 |

The standalone app and its pinned Git copy passed static analysis on both
SDKs. On 3.50.4 the example reported five Material import deprecations
and the core reported a `dart:mirrors` deprecation in its test fixture.
The initial UI check produced three `invalid_dependency` warnings about
publishing a package with path dependencies. Setting `publish_to: none`
cleared them without changing its dependency graph.

The Git consumer reproduced the asynchronous retry test failure on 3.38.9.
The test now waits for the error view before tapping the retry control.
All seven app tests then passed on both SDKs. The plugin tests include a
native event buffer lifetime check. The app tests use controlled fixtures
and make no claims about real playback or the torrent network.

## Android packaging

For these Android builds use Flutter 3.50.4. The Android Gradle plugin
and Kotlin versions below were tested with this SDK. The 3.38.9 results
above cover Dart and widget tests.

Running `flutter build apk` on 3.50.4 initially rejected Gradle 8.14. The
SDK requires Gradle 9.3.1 or later, Android Gradle plugin 9.1.1 or later
and Kotlin Gradle plugin 2.4.10 or later. The migrated app uses Gradle
9.5.0, Android Gradle plugin 9.3.1 and Kotlin 2.4.20 with JVM target 17.
The build used JBR 21.0.8, Android compile and target SDK 36, minimum SDK 28
and NDK 28.2.13676358.
It follows [Flutter’s built-in Kotlin migration](https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin/for-app-developers).
Flutter no longer warned about the app applying the Kotlin plugin directly.
The 0.5.7 test snapshot still triggered that warning in `wakelock_plus`.
The 0.6.0 Git consumer had no such warning.

An FFI consumer needs matching native SeekServe artifacts. Follow the
[plugin build instructions](../../flutter_seekserve/README.md#build-the-engine)
for a local checkout. With Git dependencies, package the matching native
engine in the host build and avoid editing the Pub cache. For an arm64
build, put `libseekserve.so` in
`android/app/src/main/jniLibs/arm64-v8a/` if the plugin does not already
provide it. The [Android player build](media-size.md) provides the media
libraries separately.

Set `SEEKSERVE` to an absolute path to the checkout used to build the
native engine. Run the [consumer check](../../scripts/check-flutter-consumer.py)
from the application directory, where `pubspec.yaml` and `android/`
are siblings. Use the same commit for the native binary and the Flutter
packages. The [adoption guide](../ADOPTION.md) describes the full setup.

```bash
flutter pub get
flutter build apk --release --no-pub --target-platform android-arm64
python3 "$SEEKSERVE/scripts/check-flutter-consumer.py" . \
  build/app/outputs/flutter-apk/app-release.apk \
  "$SEEKSERVE/build/android-arm64-v8a/stripped/libseekserve.so"
```

### Packaging comparison on 0.5.7

For the standalone APK, the initial arm64 build advertised two extra
architectures. The archive contained `libdartjni.so` for `armeabi-v7a` and
`x86_64` without corresponding Flutter, SeekServe or playback libraries.
Restricting packaging to the requested targets reduced the signed APK from
29,891,218 to 29,673,505 bytes. Only those two entries disappeared. Every
retained entry had the same SHA-256 digest. The difference of 217,713 bytes
includes ZIP alignment and packaging overhead.

The same consumer check rejected the first standalone APK for extra ABIs
and passed both corrected builds.

| Local consumer | Signed arm64 APK bytes | SHA-256 |
| --- | ---: | --- |
| `flutter_seekserve_app` | 29,673,505 | `3bf65294dcfa96e05e971c920f7d72385298cd0c69fe129152017a8504e6ddc3` |
| `flutter_seekserve/example` | 30,919,049 | `29dfad10e7c4c4732e9a69d1377e948f57ba33bb598ee9c3ce1bcd2bd8fefcd3` |

Both releases passed signature verification, 16 KB ZIP alignment
and a minimum SDK 28 check. Each launcher class was present in the DEX.
The packaged engine, mpv and JNI helper matched the input binaries.
The APK digests identify the tested builds. They depend on the local
signing key and can differ on another Mac.
This test reused the compiled arm64 media cache for the pinned source
snapshot and did not verify a clean rebuild of its codecs. The Android
checks ran on a Mac with a local checkout. The Git consumer was tested
on the host. The two example apps use local debug signing for their
release builds. Configure a release key before distribution.
