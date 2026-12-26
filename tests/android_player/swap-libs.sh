#!/usr/bin/env bash
# Replace the arm64 media pair in an existing lab APK. Local debug key only.
# swap-libs.sh path/to/arm64-v8a [input.apk] [output.apk]
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="$root/build/android-player"
source_dir="${1:?pass the folder with libmpv.so and libmediakitandroidhelper.so}"
apk="${2:-$out/build/app/outputs/flutter-apk/app-release.apk}"
result="${3:-$out/playerlab-candidate.apk}"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
tools="${ANDROID_BUILD_TOOLS:-$sdk/build-tools/36.0.0}"
if [ -z "${JAVA_HOME:-}" ] && [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
    export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
work="$(mktemp -d "$out/swap.XXXXXX")"
trap 'rm -rf "$work"' EXIT
abi=lib/arm64-v8a
mkdir -p "$work/$abi"
cp "$source_dir"/{libmpv.so,libmediakitandroidhelper.so} "$work/$abi/"
cp "$apk" "$work/staged.apk"
(
    cd "$work"
    zip -qd staged.apk 'lib/armeabi-v7a/*' 'lib/x86_64/*' 'lib/x86/*' "$abi/libmpv.so" "$abi/libmediakitandroidhelper.so" 'META-INF/*.RSA' 'META-INF/*.SF' META-INF/MANIFEST.MF
    zip -q0 staged.apk "$abi/libmpv.so" "$abi/libmediakitandroidhelper.so"
)
"$tools/zipalign" -P 16 4 "$work/staged.apk" "$work/aligned.apk"
"$tools/apksigner" sign --ks "$HOME/.android/debug.keystore" --ks-key-alias androiddebugkey \
    --ks-pass pass:android --key-pass pass:android --out "$work/signed.apk" "$work/aligned.apk"
"$tools/apksigner" verify "$work/signed.apk"
"$tools/zipalign" -c -P 16 4 "$work/signed.apk"
for lib in libmpv.so libmediakitandroidhelper.so; do
    unzip -p "$work/signed.apk" "$abi/$lib" | cmp - "$source_dir/$lib"
done
mv "$work/signed.apk" "$result"
echo "$result"
