// Launched in its own Dart VM so a callback left open also fails the test.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_seekserve/seekserve.dart';

Future<void> main(List<String> args) async {
  final lib = DynamicLibrary.open(args.single);
  int count(String name) =>
      lib.lookupFunction<Int32 Function(), int Function()>('fixture_$name')();

  final failures = <String>[];
  void check(bool valid, String name) {
    if (!valid) failures.add(name);
    stdout.writeln('${valid ? "PASS" : "FAIL"} $name');
  }

  final client = SeekServeClient();
  for (final size in [40, 64]) {
    final id = 'a' * size;
    check(client.addTorrent(id) == id, 'preserve $size-digit torrent ID');
  }
  try {
    client.listTorrents();
    failures.add('expected malformed response');
  } on FormatException {
    check(count('released') == 1, 'free malformed return value');
  }

  final events = <SeekServeEvent>[];
  final ready = Completer<void>();
  final closed = Completer<void>();
  client.events.listen((event) {
    events.add(event);
    if (event is UnknownEvent) ready.complete();
  }, onDone: closed.complete);
  // The fixture echoes the string on a worker thread. These first four
  // payloads exercise early returns, broken UTF-8, JSON and type errors.
  for (final payload in [
    '',
    'bad-utf8',
    '{',
    '{"type":"metadata_received","data":false}',
    '{"type":"metadata_received","data":{"torrent_id":"α"}}',
    '{"type":"file_completed","data":{"torrent_id":"t","file_index":3}}',
    '{"type":"torrent_paused","data":{"torrent_id":"p"}}',
    '{"type":"torrent_resumed","data":{"torrent_id":"r"}}',
    '{"type":"error","data":{"torrent_id":"e","message":"disk"}}',
    '{"type":"future","data":{"value":7}}',
  ]) {
    client.pauseTorrent(payload);
  }
  await ready.future.timeout(const Duration(seconds: 10));
  check(
    events.length == 6 &&
        (events[0] as MetadataReceived).torrentId == 'α' &&
        (events[1] as FileCompleted).fileIndex == 3 &&
        (events[2] as TorrentPaused).torrentId == 'p' &&
        (events[3] as TorrentResumed).torrentId == 'r' &&
        (events[4] as TorrentError).message == 'disk' &&
        (events[5] as UnknownEvent).data['value'] == 7,
    'preserve valid events and discard invalid payloads',
  );
  check(count('allocated') == count('released'), 'free every live event');
  for (var i = 0; i < 32; i++) {
    client.pauseTorrent('{"type":"torrent_paused"}');
  }
  client.dispose();
  client.dispose();
  await closed.future.timeout(const Duration(seconds: 10));
  check(events.length == 6, 'drop queued events after disposal');
  check(count('attached_at_destroy') == 0, 'unregister before engine shutdown');

  final limit = Stopwatch()..start();
  while (count('released') < count('allocated') &&
      limit.elapsed < const Duration(seconds: 2)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  final total = count('allocated');
  final freed = count('released');
  check(
    total == 43 && freed == total,
    'free queued buffers ($freed/$total total)',
  );

  lib.lookupFunction<Void Function(), void Function()>(
    'fixture_fail_registration',
  )();
  try {
    SeekServeClient().dispose();
    failures.add('expected registration failure');
  } on SeekServeException catch (error) {
    check(error.errorCode == -5, 'surface registration error');
  }
  check(count('engines') == 0, 'destroy engine on registration failure');
  if (failures.isNotEmpty) {
    stderr.writeln(failures.join(', '));
    exit(1);
  }
  // Success must terminate naturally. A live NativeCallable keeps the VM up.
}
