// Run in a separate Dart VM with the desktop libseekserve on the loader path.
// All data are synthetic. A closed SOCKS5 proxy disables DHT and external peers.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_seekserve/seekserve.dart';

void check(bool valid, String name) {
  if (!valid) throw StateError(name);
  stdout.writeln('PASS $name');
}

Future<void> main(List<String> args) async {
  DynamicLibrary.open(args.single);
  final dir = Directory.systemTemp.createTempSync('seekserve-client-');
  try {
    final path = '${dir.path}/probe.bin';
    final data = List<int>.generate(32, (i) => i);
    File(path).writeAsBytesSync(data);
    // Private v1 torrent with one piece, no trackers, nodes or web seeds.
    final torrent = File('$path.torrent')
      ..writeAsBytesSync([
        ...'d4:infod6:lengthi32e4:name9:probe.bin12:piece lengthi16384e6:pieces20:'
            .codeUnits,
        // SHA-1 of bytes 0 through 31.
        174, 91, 216, 239, 234, 83, 34, 196, 217, 152,
        109, 6, 104, 10, 120, 19, 146, 249, 166, 66,
        ...'7:privatei1eee'.codeUnits,
      ]);
    final client = SeekServeClient(
      config: SeekServeConfig(
        savePath: dir.path,
        cacheDbPath: '${dir.path}/cache.db',
        authToken: 'local-test',
        logLevel: 'error',
        proxyEnabled: true,
        proxyHostname: '127.0.0.1',
        proxyPort: 1,
      ),
    );
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    final events = <SeekServeEvent>[];
    final closed = Completer<void>();
    final sub = client.events.listen(events.add, onDone: closed.complete);
    try {
      final port = client.startServer();
      final metadata = client.events.firstWhere((e) => e is MetadataReceived);
      final id = client.addTorrent(torrent.path);
      check(client.listTorrents().contains(id), 'private torrent registered');
      await metadata.timeout(const Duration(seconds: 10));
      check(client.listFiles(id).single.size == data.length, 'metadata');
      client.selectFile(id, 0);
      final uri = Uri.parse(client.getStreamUrl(id, 0));
      check(
        uri.host == '127.0.0.1' && uri.port != port,
        'distinct loopback ports',
      );
      final req = await http.getUrl(uri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=3-9');
      final res = await req.close().timeout(const Duration(seconds: 10));
      final body = await res
          .expand((e) => e)
          .toList()
          .timeout(const Duration(seconds: 10));
      check(
        res.statusCode == 206 &&
            body.join(',') == data.sublist(3, 10).join(','),
        'partial content and selected bytes',
      );
      final resumed = client.events.firstWhere((e) => e is TorrentResumed);
      client.pauseTorrent(id);
      client.resumeTorrent(id);
      await resumed.timeout(const Duration(seconds: 10));
      check(
        events.whereType<MetadataReceived>().any((e) => e.torrentId == id) &&
            events.whereType<TorrentPaused>().any((e) => e.torrentId == id),
        'metadata, pause and resume callbacks',
      );
      final v2 = 'a' * 64;
      final added = client.addTorrent('magnet:?xt=urn:btmh:1220$v2');
      check(
        added == v2 && client.listTorrents().contains(added),
        'full v2 ID survives FFI (received ${added.length} digits)',
      );
      client.removeTorrent(added);
      final before = events.length;
      for (var i = 0; i < 32; ++i) {
        client.pauseTorrent(id);
        client.resumeTorrent(id);
      }
      client.dispose();
      await closed.future.timeout(const Duration(seconds: 10));
      check(events.length == before, 'drop 64 queued events on shutdown');
    } finally {
      http.close(force: true);
      client.dispose();
      await sub.cancel();
    }
  } finally {
    dir.deleteSync(recursive: true);
  }
}
