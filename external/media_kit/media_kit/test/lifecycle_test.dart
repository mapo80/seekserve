@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:async';
import 'dart:io';
import 'dart:mirrors';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit/ffi/ffi.dart';
import 'package:media_kit/src/player/native/utils/android_helper.dart';
import 'package:media_kit/src/player/native/utils/local_path.dart';
import 'package:path/path.dart' as path;

import 'package:media_kit/src/player/native/core/fallback_bitrate_handler.dart';

import 'package:test/test.dart';
import 'package:media_kit/src/player/native/core/initializer_isolate.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as generated;

void main() {
  final dir = Directory.systemTemp.createTempSync('seekserve_mpv_');
  final lib = '${dir.path}/mpv_test.so';
  final cc = Process.runSync(
      'cc', ['-fPIC', '-shared', 'test/mpv_double.c', '-o', lib]);
  if (cc.exitCode != 0) throw StateError(cc.stderr.toString());
  tearDownAll(() => dir.deleteSync(recursive: true));
  MediaKit.ensureInitialized(libmpv: lib);

  int count(String key) => DynamicLibrary.open(lib)
      .lookupFunction<Int32 Function(), int Function()>(key)();
  int pending(NativePlayer player, String field) {
    final mirror = reflect(player);
    final owner = mirror.type.owner as LibraryMirror;
    return (mirror.getField(MirrorSystem.getSymbol(field, owner)).reflectee
            as Map)
        .length;
  }

  for (final async in [false, true]) {
    test(
        'no retained request on ${async ? "failed asynchronous" : "synchronous"} submission',
        () async {
      final player =
          NativePlayer(configuration: PlayerConfiguration(async: async));
      await player.waitForPlayerInitialization;
      addTearDown(() => player.dispose());
      await player.stop();
      expect(pending(player, '_setPropertyRequests'), 0);
      expect(pending(player, '_commandRequests'), 0);
    });
  }

  test('single URL skips playlist file and redundant initial stop', () async {
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    final start = count('command_count');
    await player.open(Media('http://127.0.0.1:1/test.mp4'));
    expect(count('file_count'), 1);
    expect(count('list_count'), 0);
    expect(count('command_count') - start, 1);
    await player.open(Media('http://127.0.0.1:1/next.mp4'));
    expect(count('file_count'), 2);
    expect(count('command_count') - start, 5);
  });

  test('dispose waits for native termination and clears release callbacks',
      () async {
    final start = count('destroy_count');
    for (var i = 0; i < 20; i++) {
      final player =
          NativePlayer(configuration: const PlayerConfiguration(async: false));
      var released = 0;
      player.release.add(() async {
        released++;
      });
      await player.dispose();
      expect(released, 1);
      expect(count('destroy_count'), start + i + 1);
      expect(player.release, isEmpty);
    }
  });
  test('a stalled release does not block a different playback session',
      () async {
    final a =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    final b =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    await Future.wait(
        [a.waitForPlayerInitialization, b.waitForPlayerInitialization]);
    final releasing = Completer<void>();
    final proceed = Completer<void>();
    a.release.add(() {
      releasing.complete();
      return proceed.future;
    });
    final closing = a.dispose();
    await releasing.future;
    try {
      await b
          .open(Media('http://127.0.0.1:1/b'))
          .timeout(const Duration(milliseconds: 500));
    } finally {
      proceed.complete();
      await closing;
      await b.dispose();
    }
  });

  test('loopback URLs do not accumulate in global state', () {
    // Look up the legacy maps only when present, without requiring that
    // bookkeeping to remain part of the production package.
    final mirror = reflectClass(Media);
    int keys(String name) => mirror.declarations.containsKey(Symbol(name))
        ? (mirror.getField(Symbol(name)).reflectee as Map).length
        : 0;
    final start = keys('ref') + keys('cache');
    final items =
        List.generate(1000, (i) => Media('http://127.0.0.1:123/stream/$i'));
    expect(items.last.uri, endsWith('/999'));
    expect(keys('ref') + keys('cache'), start);
  });

  test('headers and extras stay with the media and its copies', () {
    const url = 'http://127.0.0.1:123/video';
    final a = Media(url, httpHeaders: {'X-Lab': 'a'}, extras: {'episode': 3});
    final b = Media(url);
    expect(a.copyWith().httpHeaders, {'X-Lab': 'a'});
    expect(a.copyWith().extras, {'episode': 3});
    expect(b.httpHeaders, isNull);
    expect(b.extras, isNull);
  });

  test('all 10000 time-pos events reach the stream in order', () async {
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    await player.waitForPlayerInitialization;
    addTearDown(() => player.dispose());
    final emit = DynamicLibrary.open(lib)
        .lookupFunction<Void Function(IntPtr, Int32), void Function(int, int)>(
            'emit_positions');
    final ticks = player.stream.position.take(10000).toList();
    emit(await player.handle, 10000);
    final delivered = await ticks;
    expect(
        delivered.map((d) => d.inSeconds), List.generate(10000, (i) => i + 1));
  });

  test('stop releases the entire previous playlist, also before add', () async {
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    final one = Media('http://127.0.0.1:1/one');
    final two = Media('http://127.0.0.1:1/two');
    await player.open(one);
    await player.stop();
    expect(player.current, isEmpty);
    await player.add(two);
    expect(player.state.playlist.medias, [two]);
  });

  test(
      'reopen publishes the new playlist before any asynchronous property event',
      () async {
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    await player.open(Media('http://127.0.0.1:1/first'));
    final next = Media('http://127.0.0.1:1/second');
    await player.open(next);
    expect(player.state.playlist.medias, [next]);
  });

  Future<void> triggerLoad(NativePlayer player, int index) async {
    final countBefore = count('hook_count');
    DynamicLibrary.open(lib)
        .lookupFunction<Void Function(IntPtr, Int32), void Function(int, int)>(
            'emit_load')(await player.handle, index);
    for (var i = 0; i < 100 && count('hook_count') == countBefore; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(count('hook_count'), countBefore + 1);
  }

  test('single-load hook applies headers and start without a playlist query',
      () async {
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    await player.open(Media('http://127.0.0.1:1/episode',
        start: const Duration(milliseconds: 8625),
        httpHeaders: {'X-Lab': '42'}));
    final reads = count('property_reads');
    await triggerLoad(player, -1);
    expect(count('header_value'), 42);
    expect(count('start_value'), 8625);
    expect(count('property_reads'), reads);
  });

  test('duplicate playlist URLs retain headers for the selected index',
      () async {
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    const url = 'http://127.0.0.1:1/episode';
    await player.open(Playlist([
      Media(url, httpHeaders: {'X-Lab': '1'}),
      Media(url, httpHeaders: {'X-Lab': '2'})
    ], index: 1));
    await triggerLoad(player, 1);
    expect(count('header_value'), 2);
    await triggerLoad(player, 0);
    expect(count('header_value'), 1);
    await triggerLoad(player, -1);
    expect(count('header_value'), 0);
  });

  test('failed native initialization reaches open and frees the handle once',
      () async {
    final before = count('destroy_count');
    count('fail_initialize');
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    await expectLater(
        player
            .open(Media('http://127.0.0.1:1/a'))
            .timeout(const Duration(seconds: 3)),
        throwsA(isA<StateError>()));
    expect(count('destroy_count'), before + 1);
  });

  test('isolate initializer propagates failure and releases the handle',
      () async {
    final before = count('destroy_count');
    count('fail_initialize');
    final init = InitializerIsolate();
    final work = init.create((_) async {});
    await expectLater(
        work.then((handle) async {
          final mpv = generated.MPV(DynamicLibrary.open(lib));
          await init.dispose(mpv, handle);
          mpv.mpv_destroy(handle);
        }).timeout(const Duration(seconds: 3)),
        throwsA(isA<StateError>()));
    expect(count('destroy_count'), before + 1);
  });

  int persistentFileKeys() {
    for (final entry in currentMirrorSystem().libraries.entries) {
      if (entry.key.toString() ==
          'package:safe_local_storage/file_system.dart') {
        return (entry.value
                .getField(MirrorSystem.getSymbol('_locks', entry.value))
                .reflectee as Map)
            .length;
      }
    }
    return 0;
  }

  String fileArgument() => DynamicLibrary.open(lib)
      .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
          'file_arg')()
      .toDartString();

  test('playlist input is deleted after the loadlist reply', () async {
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    final start = count('list_count');
    await player.open(Playlist([Media('/tmp/a.mkv'), Media('/tmp/b.mkv')]));
    expect(count('list_count'), start + 1);
    expect(count('playlist_valid'), 1);
    expect(File(fileArgument()).existsSync(), isFalse);
  });

  test(
      'reselecting the auto-picked sid keeps the current subtitle until the next cue',
      () async {
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    await player.waitForPlayerInitialization;
    expect(player.state.track.subtitle.id, 'auto');
    final before = count('subtitle_reads');
    final released = count('subtitle_frees');
    const cue = ['Night falls.', ''];
    player.state = player.state.copyWith(subtitle: cue);
    final emitted = <List<String>>[];
    final listener = player.stream.subtitle.listen(emitted.add);
    addTearDown(listener.cancel);
    await player.setSubtitleTrack(const SubtitleTrack('1', 'English', 'eng'));
    await Future<void>.delayed(Duration.zero);
    expect(player.state.subtitle, cue);
    expect(player.state.track.subtitle.id, '1');
    expect(emitted, isEmpty);
    expect(count('subtitle_reads') - before, 1);
    expect(count('subtitle_frees') - released, 1);
  });

  test('a different track clears old text and an empty cue needs no sid query',
      () async {
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    await player.waitForPlayerInitialization;
    final before = count('subtitle_reads');
    await player.setSubtitleTrack(const SubtitleTrack('1', 'English', 'eng'));
    expect(count('subtitle_reads'), before);
    player.state = player.state.copyWith(subtitle: const ['Old cue', '']);
    await player.setSubtitleTrack(const SubtitleTrack('2', 'Italian', 'ita'));
    expect(player.state.subtitle, const PlayerState().subtitle);
    player.state = player.state.copyWith(subtitle: const ['Another cue', '']);
    await player.setSubtitleTrack(SubtitleTrack.no());
    expect(player.state.subtitle, const PlayerState().subtitle);
  });

  test('subtitle temp files disappear without accumulating path locks',
      () async {
    final before = persistentFileKeys();
    final paths = <String>{};
    for (var i = 0; i < 32; i++) {
      final player =
          NativePlayer(configuration: const PlayerConfiguration(async: false));
      try {
        await player.setSubtitleTrack(SubtitleTrack.data('subtitle $i'));
        final file = File.fromUri(Uri.parse(fileArgument()));
        expect(file.readAsStringSync(), 'subtitle $i');
        expect(paths.add(file.path), isTrue);
      } finally {
        await player.dispose();
      }
    }
    expect(paths.where((path) => File(path).existsSync()), isEmpty);
    expect(persistentFileKeys() - before, 0);
  });

  test('file paths, loopback query encoding and audio fallback stay intact',
      () async {
    final file = File('${dir.path}/local clip.M4a');
    await file.writeAsBytes(List.filled(2000, 0));
    expect(Media(file.uri.toString()).uri, file.path);
    expect(FallbackBitrateHandler.supported(file.path), isTrue);
    expect(
        await FallbackBitrateHandler.calculateBitrate(
            file.path, const Duration(seconds: 2)),
        8000);
    expect(FallbackBitrateHandler.supported('http://127.0.0.1:8080/a.opus'),
        isFalse);
    final player =
        NativePlayer(configuration: const PlayerConfiguration(async: false));
    addTearDown(() => player.dispose());
    const url = 'http://127.0.0.1:8123/stream/a/0?token=q%20r%26s';
    await player.open(Media(url));
    expect(fileArgument(), url);
  });

  test('Android VM registration rejects missing or refused VM without polling',
      () {
    final cls = reflectClass(AndroidHelper);
    final attach =
        MirrorSystem.getSymbol('_attach', cls.owner as LibraryMirror);
    final testLib = DynamicLibrary.open(lib);
    void bind() => cls.invoke(attach, [testLib, testLib]);
    count('vm_reset');
    expect(bind, throwsStateError);
    expect(count('vm_probes'), 1);
    count('vm_refuse');
    expect(bind, throwsStateError);
    expect(count('vm_probes'), 2);
    count('vm_allow');
    bind();
    expect(count('vm_probes'), 3);
  });

  test('preserve UNC and extended roots and normalize Windows drive paths', () {
    final windows = path.Context(style: path.Style.windows);
    String local(String value) => localPath(value, context: windows);
    expect(local('C:/data/sub/../clip.mp4'), r'\\?\C:\data\clip.mp4');
    expect(local(r'\\server\folder\clip.mp4'), r'\\server\folder\clip.mp4');
    expect(local(r'\\?\C:\folder\clip.mp4'), r'\\?\C:\folder\clip.mp4');
  });
}
