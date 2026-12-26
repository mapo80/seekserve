// Run in a separate Dart VM with libseekserve on the loader path.
// All files are synthetic. A closed SOCKS5 proxy disables peer discovery.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_seekserve/seekserve.dart';

const block = 16384;

// These three private files use whole 16 KiB pieces. The reader repeats
// 0..255, each piece of the next file repeats its one-based index and the
// subtitle repeats 'Z'. Only the pieces in [present] match the next file.
String fixture(Directory root, Set<int> present) {
  final pair = Directory('${root.path}/pair')..createSync();
  File(
    '${pair.path}/01.mp4',
  ).writeAsBytesSync(List.generate(4 * block, (i) => i % 256));
  final data = Uint8List(8 * block);
  for (final p in present) {
    data.fillRange(p * block, (p + 1) * block, p + 1);
  }
  File('${pair.path}/02.mp4').writeAsBytesSync(data);
  final torrent = File('${root.path}/private.torrent');
  torrent.writeAsBytesSync([
    ...('d4:infod5:filesl'
            'd6:lengthi65536e4:pathl6:01.mp4ee'
            'd6:lengthi131072e4:pathl6:02.mp4ee'
            'd6:lengthi16384e4:pathl6:03.srteee'
            '4:name4:pair12:piece lengthi16384e6:pieces260:')
        .codeUnits,
    ...base64Decode(
      'gMucQw2AwwhGSfZeDKJdq7/7G2KAy5xDDYDDCEZJ9l4Mol2rv/sbYoDLnEMNgMMIRkn2'
      'XgyiXau/+xtigMucQw2AwwhGSfZeDKJdq7/7G2IZ5dw07aeco+5zhgthtmGFFJtvtNdO'
      'X36+UqPtRougjFtq76zNHKiPGux0HpYlZ1tw6JQ4ZAqcL3g0d6kNtPB0SciLk4QGWG2O'
      'jeZXYVjuHFGxe5G0huR7bIgaQa0/BcwmAt2VFyPEWfXC9hOcxjlOkGo89QWXamDm0l0l'
      'gvzQmNKtjKI4N7PCgZl1z8Q+kZ48up1LQ3ZnLte6VY9M3dj2PgObS2zdVPvkxCWRV4lN'
      '6AMFwZk=',
    ),
    ...'7:privatei1eee'.codeUnits,
  ]);
  return torrent.path;
}

void check(bool valid, String name) {
  if (!valid) throw StateError(name);
  stdout.writeln('PASS $name');
}

Future<void> readRange(HttpClient http, Uri url, int offset) async {
  if (url.host != '127.0.0.1') throw StateError('Expected loopback');
  final request = await http.getUrl(url);
  request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-${offset + 6}');
  final response = await request.close().timeout(const Duration(seconds: 5));
  final body = await response
      .expand((b) => b)
      .toList()
      .timeout(const Duration(seconds: 5));
  check(
    response.statusCode == 206 &&
        body.join(',') == List.generate(7, (i) => offset + i).join(','),
    'exact 206 on original URL at $offset',
  );
}

void expectApiError(void Function() call, int expected) {
  try {
    call();
  } on SeekServeException catch (e) {
    check(e.errorCode == expected, 'expected native error $expected');
    return;
  }
  throw StateError('Expected native error $expected');
}

Future<String> scenario(Set<int> present, int? focus, int? left) async {
  final root = Directory.systemTemp.createTempSync('seekserve-ends-');
  try {
    final path = fixture(root, present);
    final client = SeekServeClient(
      config: SeekServeConfig(
        savePath: root.path,
        cacheDbPath: ':memory:',
        authToken: 'local-test',
        enableWebtorrent: false,
        proxyEnabled: true,
        proxyHostname: '127.0.0.1',
        proxyPort: 1,
        startupFocusBytes: focus,
        logLevel: 'error',
      ),
    );
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      client.startServer();
      final metadata = client.events.firstWhere((e) => e is MetadataReceived);
      final id = client.addTorrent(path);
      await metadata.timeout(const Duration(seconds: 5));
      final timer = Stopwatch()..start();
      while (!const {
        'downloading',
        'finished',
        'seeding',
      }.contains(client.getStatus(id).state)) {
        if (timer.elapsed > const Duration(seconds: 5)) {
          throw StateError('Checking local pieces timed out');
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      client.selectFile(id, 0);
      final url = Uri.parse(client.getStreamUrl(id, 0));
      await readRange(http, url, 1);
      client.setWantedFiles(id, readerFile: 0, backgroundFile: 1);
      // libtorrent publishes file priorities asynchronously. Wait for a
      // coherent status before comparing the reader and background roles.
      timer.reset();
      var before = client.getStatus(id);
      while (!before.files!.any((v) => v.role == WantedFileRole.background)) {
        if (timer.elapsed > const Duration(seconds: 5)) {
          throw StateError('Background role did not appear');
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
        before = client.getStatus(id);
      }
      final background = before.files!.singleWhere(
        (v) => v.role == WantedFileRole.background,
      );
      final summary = jsonEncode(background.toJson());
      check(
        before.selectedFile == 0 &&
            before.numPeers == 0 &&
            background.downloaded == present.length * block &&
            background.size == 8 * block &&
            background.isComplete == (present.length == 8) &&
            !before.toJson().containsKey('ends_ahead_file') &&
            !before.toJson().containsKey('ends_ahead_left'),
        'whole background file with reader 0 and no end status $summary',
      );
      await readRange(http, url, 2);
      client.setWantedFiles(id, readerFile: 0);
      client.fetchEndsAhead(id, 0);
      check(client.getStatus(id).endsAheadFile == null, 'reader is a no-op');
      client.fetchEndsAhead(id, 1);
      client.fetchEndsAhead(id, 1);
      final status = client.getStatus(id);
      check(
        status.selectedFile == 0 &&
            status.numPeers == 0 &&
            status.endsAheadFile == (left == null ? null : 1) &&
            status.endsAheadLeft == left,
        'pieces $present focus $focus left $left',
      );
      final copy = TorrentStatus.fromJson(status.toJson());
      check(
        copy.endsAheadFile == status.endsAheadFile &&
            copy.endsAheadLeft == left,
        'round trip preserves absence and zero',
      );
      if (left != null) {
        expectApiError(() => client.fetchEndsAhead(id, -1), -2);
        expectApiError(() => client.fetchEndsAhead(id, 3), -2);
        expectApiError(() => client.fetchEndsAhead('missing', 0), -2);
        client.setWantedFiles(id, readerFile: 0, backgroundFile: 2);
        check(
          client.getStatus(id).endsAheadLeft == left,
          'invalid indices and changing the background preserve prefetch',
        );
        await readRange(http, url, 3);
        check(
          client.getStatus(id).reads?.requests == 3,
          'the reader kept its request history',
        );
        client.fetchEndsAhead(id, 2);
        final single = client.getStatus(id);
        check(
          single.endsAheadFile == 2 && single.endsAheadLeft == 1,
          'replace request and count an overlapping piece once',
        );
        client.fetchEndsAhead(id, 1);
        client.selectFile(id, 1);
        final selected = client.getStatus(id);
        check(
          selected.selectedFile == 1 &&
              selected.endsAheadFile == null &&
              selected.endsAheadLeft == null,
          'select next clears request',
        );
        client.fetchEndsAhead(id, 0);
        final ready = client.getStatus(id);
        check(
          ready.endsAheadFile == 0 && ready.endsAheadLeft == 0,
          'file zero is a valid target',
        );
        // Both values would truncate to the subtitle index in a C int32_t.
        for (final invalid in [0x100000002, -0xfffffffe]) {
          expectApiError(() => client.fetchEndsAhead(id, invalid), -2);
          expectApiError(() => client.selectFile(id, invalid), -2);
          expectApiError(() => client.getStreamUrl(id, invalid), -2);
          expectApiError(
            () => client.setWantedFiles(id, readerFile: invalid),
            -2,
          );
          expectApiError(
            () => client.setWantedFiles(
              id,
              readerFile: 1,
              backgroundFile: invalid,
            ),
            -2,
          );
        }
        final preserved = client.getStatus(id);
        check(
          preserved.selectedFile == 1 && preserved.endsAheadFile == 0,
          'a 64-bit index cannot change the reader or prefetch target',
        );
        final pending = client.addTorrent('magnet:?xt=urn:btih:${'a' * 40}');
        expectApiError(() => client.fetchEndsAhead(pending, 0), -3);
      }
      client.dispose();
      var disposed = false;
      try {
        client.fetchEndsAhead(id, 1);
      } on StateError {
        disposed = true;
      }
      check(disposed, 'reject prefetch after dispose');
      return summary;
    } finally {
      http.close(force: true);
      client.dispose();
    }
  } finally {
    root.deleteSync(recursive: true);
  }
}

Future<void> main(List<String> args) async {
  DynamicLibrary.open(args.single);
  final edges = await scenario({0, 7}, block, 0);
  final middle = await scenario({3, 4}, block, 2);
  check(edges == middle, 'equal progress and different end availability');
  await scenario({0}, block, 1);
  await scenario({}, block, 2);
  await scenario({0, 1, 2, 3, 4, 5, 6, 7}, block, 0);
  await scenario({}, null, null);
  await scenario({}, 0, null);
}
