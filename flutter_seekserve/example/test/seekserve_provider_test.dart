import 'dart:async';

import 'package:flutter_seekserve/seekserve.dart';
import 'package:flutter_seekserve_example/providers/seekserve_provider.dart';
import 'package:flutter_test/flutter_test.dart';

class _Client extends Fake implements SeekServeClient {
  final eventsController = StreamController<SeekServeEvent>.broadcast(
    sync: true,
  );
  final queries = <String>[];
  int fileReads = 0;
  bool paused = false;

  @override
  Stream<SeekServeEvent> get events => eventsController.stream;

  @override
  int startServer({int port = 0}) => 12345;

  @override
  String addTorrent(String uri) => uri;

  @override
  void removeTorrent(String torrentId, {bool deleteFiles = false}) {}

  @override
  TorrentStatus getStatus(String torrentId) {
    queries.add(torrentId);
    return TorrentStatus.fromJson({
      'torrent_id': torrentId,
      'paused': paused,
      'has_metadata': true,
    });
  }

  @override
  List<FileInfo> listFiles(String torrentId) {
    fileReads++;
    return [];
  }

  @override
  void dispose() => eventsController.close();
}

void main() {
  testWidgets('empty sessions stay idle and polling restarts on add', (
    tester,
  ) async {
    final client = _Client();
    final provider = SeekServeProvider.forTesting(client);
    try {
      int changes = 0;
      provider.addListener(() => changes++);
      await tester.pump(const Duration(seconds: 5));
      expect(changes, 0);
      provider.addTorrent('a');
      await tester.pump(const Duration(seconds: 1));
      expect(client.queries, ['a']);
      provider.removeTorrent('a');
      changes = 0;
      await tester.pump(const Duration(seconds: 5));
      expect(changes, 0);
      provider.addTorrent('b');
      await tester.pump(const Duration(seconds: 1));
      expect(client.queries, ['a', 'b']);
    } finally {
      provider.dispose();
    }
  });

  testWidgets(
    'pause and resume refresh only that torrent before the next tick',
    (tester) async {
      final client = _Client();
      final provider = SeekServeProvider.forTesting(client);
      try {
        provider.addTorrent('a');
        provider.addTorrent('b');
        client.paused = true;
        client.eventsController.add(const TorrentPaused(torrentId: 'b'));
        expect(provider.getStatus('b')?.isPaused, true);
        client.paused = false;
        client.eventsController.add(const TorrentResumed(torrentId: 'b'));
        expect(provider.getStatus('b')?.isPaused, false);
        provider.removeTorrent('b');
        client.eventsController.add(const TorrentPaused(torrentId: 'b'));
        expect(client.queries, ['b', 'b']);
      } finally {
        provider.dispose();
      }
    },
  );

  testWidgets('metadata after polling reuses the native file listing', (
    tester,
  ) async {
    final client = _Client();
    final provider = SeekServeProvider.forTesting(client);
    try {
      provider.addTorrent('a');
      await tester.pump(const Duration(seconds: 1));
      expect(client.fileReads, 1);
      client.eventsController.add(const MetadataReceived(torrentId: 'a'));
      provider.listFiles('a');
      expect(client.fileReads, 1);
    } finally {
      provider.dispose();
    }
  });

  testWidgets(
    'metadata before polling is available immediately and only once',
    (tester) async {
      final client = _Client();
      final provider = SeekServeProvider.forTesting(client);
      try {
        provider.addTorrent('a');
        int changes = 0;
        provider.addListener(() => changes++);
        const event = MetadataReceived(torrentId: 'a');
        client.eventsController.add(event);
        expect(provider.torrents.single.metadataReceived, isTrue);
        expect(client.queries, isEmpty);
        expect(client.fileReads, 1);
        client.eventsController.add(event);
        expect(changes, 1);
        await tester.pump(const Duration(seconds: 1));
        expect(client.fileReads, 1);
        provider.removeTorrent('a');
        changes = 0;
        client.eventsController.add(event);
        expect(changes, 0);
      } finally {
        provider.dispose();
      }
    },
  );
}
