#!/usr/bin/env python3
"""Compare the C and C++ declarations with a released header, then check the ELF.

    source scripts/android-toolchain.sh
    git show 41bb711:seekserve-capi/include/seekserve_c.h > build/released.h
    NDK_BIN="$NDK_BIN" scripts/check-cpp-abi.py build/released.h \
        build/android-arm64-v8a/stripped/libseekserve.so 3450000

Exported symbol names alone don't capture argument or callback types. Use the
same NDK Clang for both snapshots. The engine is intentionally opaque.
"""

import difflib
import json
import os
from pathlib import Path
import subprocess
import sys


def declarations(node):
    kind, name = node["kind"], node.get("name", "")
    if name.startswith("ss_") or name == "SeekServeEngine":
        if kind in ("RecordDecl", "CXXRecordDecl") and node.get("completeDefinition"):
            sys.exit(f"Non-opaque {name} needs a layout check.")
        if kind in ("FunctionDecl", "TypedefDecl"):
            yield f'{kind} {name} {node["type"]["qualType"]} {node.get("mangledName", "")}'.rstrip()
    for child in node.get("inner", []):
        yield from declarations(child)


def snapshot(clang, target, header):
    lines = []
    for language, standard in (("c", "c11"), ("c++", "c++17")):
        args = [clang, f"--target={target}", "-Werror", "-x", language, f"-std={standard}", header]
        tree = subprocess.check_output([*args, "-fsyntax-only", "-Xclang", "-ast-dump=json"])
        public = sorted(declarations(json.loads(tree)))
        if not any(item.startswith("FunctionDecl ss_") for item in public):
            sys.exit(f"No SeekServe functions in {header} ({language}).")
        macros = subprocess.check_output([*args, "-E", "-dM"], text=True).splitlines()
        public.extend(sorted(line for line in macros if line.startswith("#define SS_")))
        lines.extend(f"{language} {line}\n" for line in public)
    return lines


def main():
    if len(sys.argv) not in (3, 4):
        sys.exit("Usage: check-cpp-abi.py <released header> <stripped .so> [max bytes]")
    if not os.getenv("NDK_BIN"):
        sys.exit("Source scripts/android-toolchain.sh in bash and export NDK_BIN.")
    ndk = Path(os.environ["NDK_BIN"])
    scripts = Path(__file__).resolve().parent
    current = scripts.parent / "seekserve-capi/include/seekserve_c.h"
    reference, library = map(Path, sys.argv[1:3])
    elf = subprocess.check_output([ndk / "llvm-readelf", "-hW", library], text=True)
    fields = {k.strip(): v.strip() for k, sep, v in
              (line.partition(":") for line in elf.splitlines()) if sep}
    targets = {"AArch64": "aarch64-linux-android28",
               "Advanced Micro Devices X86-64": "x86_64-linux-android28"}
    target = targets.get(fields.get("Machine"))
    if not target or fields.get("Class") != "ELF64" or not fields.get("Type", "").startswith("DYN "):
        sys.exit("Expected a shared arm64-v8a or x86_64 Android library.")
    previous = snapshot(ndk / "clang", target, reference)
    proposed = snapshot(ndk / "clang", target, current)
    if previous != proposed:
        sys.exit("".join(difflib.unified_diff(previous, proposed, str(reference), str(current))))
    print(f"  C11 and C++17 declarations match for {target}", flush=True)
    subprocess.run([scripts / "check-android-lib.sh", *sys.argv[2:]], check=True)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
    except (OSError, ValueError) as error:
        sys.exit(str(error))
