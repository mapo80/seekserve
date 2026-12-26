"""Check that iOS can find every generated Dart binding after dead stripping.

Run on a Mac with Xcode. The unsigned arm64 image uses empty C functions
derived from the plugin header. No XCFramework or simulator is required.
"""
from pathlib import Path
import re
import subprocess
import tempfile


PACKAGE = Path(__file__).resolve().parents[2]


def xcrun(*args):
    return subprocess.check_output(
        ["xcrun", "--sdk", "iphoneos", *args], text=True
    )


def main():
    header = PACKAGE / "native_header" / "seekserve_c.h"
    trampoline = PACKAGE / "ios" / "Classes" / "seekserve_ffi_trampoline.m"
    bindings = (PACKAGE / "lib" / "src" / "bindings_generated.dart").read_text()
    expected = set(re.findall(r"""['"](ss_\w+)['"]""", bindings))
    # Stub definitions are compiled against the same declarations as ffigen.
    functions = re.findall(
        r"^(SeekServeEngine\*|ss_error_t|void) (ss_\w+)(\([^;]+\));",
        header.read_text(), re.MULTILINE,
    )
    declared = {name for _, name, _ in functions}
    if not expected or declared != expected:
        raise SystemExit(f"Header and bindings differ: {sorted(declared ^ expected)}")
    with tempfile.TemporaryDirectory(prefix="seekserve-ios-") as directory:
        tmp = Path(directory)
        api = tmp / "api.c"
        api.write_text('#include "seekserve_c.h"\n' + ''.join(
            f"{ret} {name}{args} {{ {'return 0;' if ret != 'void' else ''} }}\n"
            for ret, name, args in functions
        ))
        entry = tmp / "main.c"
        entry.write_text("int main(void) { return 0; }\n")
        compiler = ["clang", "-target", "arm64-apple-ios15.0", "-Os", "-fno-modules"]
        xcrun(*compiler, "-c", trampoline, "-o", tmp / "trampoline.o")
        xcrun(*compiler, "-I", header.parent, "-c", api, "-o", tmp / "api.o")
        # A static archive exercises -ObjC extraction as well as dead stripping.
        archive = tmp / "libfixture.a"
        xcrun("ar", "rcs", archive, tmp / "trampoline.o", tmp / "api.o")
        image = tmp / "probe"
        xcrun(*compiler, "-ObjC", "-Wl,-dead_strip", entry, archive,
              "-framework", "Foundation", "-o", image)
        exports = xcrun("dyld_info", "-exports", image)
        found = set(re.findall(r"\b_(ss_\w+)\b", exports))
        if expected != found:
            raise SystemExit(f"iOS exports differ: {sorted(expected ^ found)}")
        print(f"PASS iOS arm64 exports all {len(found)} generated bindings with -dead_strip")


if __name__ == "__main__":
    main()
