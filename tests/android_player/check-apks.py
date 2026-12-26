#!/usr/bin/env python3
"""Check a 2x2 lab APK comparison. Report signed package and raw library bytes."""
from hashlib import sha256
from pathlib import Path
import sys
import zipfile


def audit(folder: Path) -> None:
    media = {"lib/arm64-v8a/libmpv.so", "lib/arm64-v8a/libmediakitandroidhelper.so"}
    dart = "lib/arm64-v8a/libapp.so"
    # v1 signing metadata necessarily changes with the signed payload.
    signatures = {"META-INF/ANDROIDD.SF", "META-INF/ANDROIDD.RSA", "META-INF/MANIFEST.MF"}
    hashes = {}
    print("apk,signed_bytes,native_bytes,mpv_pair_bytes,sha256")
    for ui in ("base", "current"):
        for mpv in ("base", "candidate"):
            apk = folder / f"ui-{ui}-mpv-{mpv}.apk"
            with zipfile.ZipFile(apk) as archive:
                files = archive.infolist()
                libs = {f.filename for f in files if f.filename.startswith("lib/")}
                if libs != media | {dart, "lib/arm64-v8a/libflutter.so"}:
                    raise ValueError(f"{apk}: unexpected library set {libs}")
                if any(f.compress_type for f in files if f.filename in libs):
                    raise ValueError(f"{apk}: native libraries should be uncompressed")
                contents = {f.filename: sha256(archive.read(f)).digest() for f in files}
                hashes[ui, mpv] = contents
                size = sum(f.file_size for f in files if f.filename in libs)
                pair = sum(f.file_size for f in files if f.filename in media)
            print(f"{apk.name},{apk.stat().st_size},{size},{pair},{sha256(apk.read_bytes()).hexdigest()}")
    for ui in ("base", "current"):
        a, b = hashes[ui, "base"], hashes[ui, "candidate"]
        delta = {key for key in a.keys() | b.keys() if a.get(key) != b.get(key)}
        if delta - signatures != media:
            raise ValueError(f"UI {ui}: unexpected files changed {delta}")
    for mpv in ("base", "candidate"):
        a, b = hashes["base", mpv], hashes["current", mpv]
        if a[dart] == b[dart] or any(a[k] != b[k] for k in media):
            raise ValueError(f"mpv {mpv}: inconsistent UI comparison")


if __name__ == "__main__":
    audit(Path(sys.argv[1]))
