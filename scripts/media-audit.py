#!/usr/bin/env python3
"""Check a rebuilt Android library pair against the media_kit video release."""
import hashlib
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zlib


def run(name, *args):
    return subprocess.check_output([name, *args], text=True)


def symbols(path, dynamic=False):
    flags = ['-D'] if dynamic else []
    return set(run('llvm-nm', *flags, '--defined-only', '-j', path).splitlines())


# Count the registration tables, not coincidental suffixes on internal
# helpers such as ff_find_decoder. The shipped archive is the reference.
TABLES = {
    'libavcodec.a': ('allcodecs.o', 'bitstream_filters.o', 'parsers.o'),
    'libavformat.a': ('allformats.o', 'protocols.o'),
    'libavfilter.a': ('allfilters.o',),
}

# Additional probes outside the FFmpeg component tables. These live in
# the linked player, including the subtitle renderer and DASH XML reader.
DEPENDENCIES = {
    'FT_Get_Char_Index', 'FT_Init_FreeType', 'FT_Load_Glyph', 'ass_add_font',
    'ass_render_frame', 'ass_set_fonts', 'dav1d_open', 'dav1d_send_data',
    'fribidi_reorder_line', 'hb_shape', 'mbedtls_ssl_handshake',
    'xmlEncodeSpecialChars', 'xmlReadMemory',
}


# Keep optimized inverse transforms for software H.264, HEVC and VP9 decoding.
NEON = {'ff_h264_idct_add_neon', 'ff_hevc_idct_16x16_10_neon', 'ff_vp9_idct_iadst_16x16_add_neon'}
X86 = {'ff_h264_idct_add_8_sse2', 'ff_hevc_idct_16x16_10_avx', 'ff_vp9_idct_iadst_16x16_add_avx2'}


def section_sizes(path):
    rows = run('llvm-readelf', '-SW', path)
    sizes = {name: int(size, 16) for name, size in re.findall(
        r'\[\s*\d+\]\s+(\.\S+)\s+\S+\s+\S+\s+\S+\s+(\S+)', rows)}
    return {
        'dynamic tables': sum(sizes.get(s, 0) for s in (
            '.dynsym', '.dynstr', '.hash', '.gnu.hash', '.gnu.version', '.gnu.version_r')),
        'relocations': sum(v for s, v in sizes.items() if s.startswith('.rel')),
        'machine code': sizes['.text'],
        'unwind': sum(sizes.get(s, 0) for s in (
            '.eh_frame', '.eh_frame_hdr', '.ARM.exidx', '.ARM.extab')),
    }


def deflated_size(path):
    compressor = zlib.compressobj(9, wbits=-15)
    return len(compressor.compress(path.read_bytes())) + len(compressor.flush())


def registry(directory):
    result = set()
    for library, members in TABLES.items():
        for member in members:
            obj = subprocess.check_output(['llvm-ar', 'p', directory / library, member])
            names = subprocess.check_output(['llvm-nm', '-j', '--undefined-only', '-'],
                                            input=obj).decode('utf-8').splitlines()
            entries = {s for s in names if s.startswith('ff_')}
            if not entries:
                raise SystemExit(f'Empty registry for {member}')
            result.update(entries)
    return result


def features(path):
    return set(next(line for line in run('llvm-strings', path).splitlines()
                    if line.startswith('android android-media-ndk ')).split())


def verify_stripped(symbol_file, binary):
    # The symbol manifest must describe the exact bytes that go into the APK.
    with tempfile.TemporaryDirectory() as tmp:
        stripped = Path(tmp) / 'check.so'
        subprocess.run(['llvm-strip', '--strip-all', symbol_file, '-o', stripped], check=True)
        if stripped.read_bytes() != binary.read_bytes():
            raise SystemExit(f'Stripped binary does not match {symbol_file}')


def dynamic_tags(path):
    dyn = run('llvm-readelf', '-dW', path)
    return set(re.findall(r'\((SONAME|NEEDED)\).*?\[(.*?)\]', dyn))


def check(reference, candidate, debug):
    errors = []
    before = after = 0
    compressed_before = compressed_after = 0
    for name in ('libmediakitandroidhelper.so', 'libmpv.so'):
        orig, target = reference / name, candidate / name
        before += orig.stat().st_size
        after += target.stat().st_size
        compressed_before += deflated_size(orig)
        compressed_after += deflated_size(target)
        print(name, orig.stat().st_size, '->', target.stat().st_size,
              hashlib.sha256(target.read_bytes()).hexdigest())
        tags = dynamic_tags(target)
        if ('SONAME', name) not in tags or not tags <= dynamic_tags(orig):
            errors.append(f'{name} changed SONAME or introduced dependencies')
        if name == 'libmpv.so' and tags != dynamic_tags(orig):
            errors.append('mpv runtime dependencies changed')
        machine = {'arm64-v8a': 'AArch64', 'armeabi-v7a': 'ARM',
                   'x86_64': 'X86-64'}[candidate.name]
        if machine.lower() not in run('llvm-readelf', '-h', target).lower():
            errors.append(f'{name} wrong architecture for {candidate.name}')
        loads = [s for s in run('llvm-readelf', '-lW', target).splitlines()
                 if s.strip().startswith('LOAD ')]
        if not loads or any(int(s.split()[-1], 16) < 16384 for s in loads):
            errors.append(f'{name} alignment below 16 KiB')
        original = symbols(orig, True)
        api = {s for s in original
               if s.startswith(('mpv_', 'av_jni_', 'MediaKitAndroidHelper', 'Java_', 'JNI_'))}
        actual = symbols(target, True)
        if not api or api - actual:
            errors.append(f'{name} missing API symbols {sorted(api - actual)}')
        if actual - original:
            errors.append(f'{name} unexpected symbols {sorted(actual - original)}')
        if actual != api:
            errors.append(f'{name} has {len(actual - api)} exports outside public API')
        print('  exports', len(original), '->', len(actual), 'required', len(api))

    helper = candidate / 'libmediakitandroidhelper.so'
    if helper.read_bytes() != (reference / helper.name).read_bytes():
        verify_stripped(candidate.parent / 'unstripped' / helper.name, helper)
    verify_stripped(debug / 'libmpv.so', reference / 'libmpv.so')
    rebuilt = candidate.parent / 'unstripped/libmpv.so'
    verify_stripped(rebuilt, candidate / 'libmpv.so')
    ref = registry(debug)
    # On a source build, verify the tables themselves as well. A
    # component can have a linked symbol without being registered.
    stage = candidate.parent.parent / 'stage/lib'
    if stage.is_dir():
        changed = ref ^ registry(stage)
        if changed:
            errors.append(f'FFmpeg registration tables changed {sorted(changed)}')
        print('  FFmpeg table differences', len(changed))
    before_symbols = symbols(debug / 'libmpv.so')
    after_symbols = symbols(rebuilt)
    print('  FFmpeg registrations', len(ref & before_symbols), '->', len(ref & after_symbols))
    if ref - before_symbols or ref - after_symbols:
        errors.append(f'Missing FFmpeg components {sorted(ref - (before_symbols & after_symbols))}')
    missing = DEPENDENCIES - (before_symbols & after_symbols)
    if missing:
        errors.append(f'Missing dependency symbols {sorted(missing)}')
    print('  dependency symbols', len(DEPENDENCIES) - len(missing), '/', len(DEPENDENCIES))
    transforms = X86 if candidate.name == 'x86_64' else NEON
    missing = transforms - (before_symbols & after_symbols)
    if missing:
        errors.append(f'Missing optimized video transforms {sorted(missing)}')
    print('  optimized transforms', len(transforms) - len(missing), '/', len(transforms))
    old_features = features(reference / 'libmpv.so')
    new_features = features(candidate / 'libmpv.so')
    print('  mpv features added', sorted(new_features - old_features))
    if old_features - new_features:
        errors.append(f'mpv lost features {sorted(old_features - new_features)}')
    old_sizes = section_sizes(reference / 'libmpv.so')
    for label, size in section_sizes(candidate / 'libmpv.so').items():
        print(' ', label, old_sizes[label], '->', size)
    print('raw DEFLATE-9', compressed_before, '->', compressed_after)
    print('total', before, '->', after, 'saved', before - after)
    if after >= before:
        errors.append('no reduction')
    if errors:
        raise SystemExit('\n'.join(errors))


if __name__ == '__main__':
    if len(sys.argv) != 4:
        raise SystemExit('usage: media-audit.py REFERENCE_DIR CANDIDATE_DIR UPSTREAM_SYMBOL_DIR')
    check(*map(Path, sys.argv[1:]))
