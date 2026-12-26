import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_seekserve/seekserve.dart';
import 'package:flutter_seekserve_example/providers/seekserve_provider.dart';
import 'package:flutter_seekserve_example/screens/file_selection_screen.dart';
import 'package:flutter_seekserve_example/screens/home_screen.dart';
import 'package:flutter_seekserve_example/screens/player_screen.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

const _id = 'example-torrent';
const _url = 'http://127.0.0.1:12345/video?token=sample-only';
const _title = 'Beyond the Tide.mkv';

class _Engine extends Fake implements SeekServeClient {
  final changes = StreamController<SeekServeEvent>.broadcast(sync: true);
  final selected = <int>[];
  bool fail = false;
  bool metadataReady = true;
  int fileReads = 0;

  @override
  Stream<SeekServeEvent> get events => changes.stream;
  @override
  int startServer({int port = 0}) => 12345;
  @override
  String addTorrent(String uri) => _id;
  @override
  List<FileInfo> listFiles(String torrentId) {
    fileReads++;
    if (!metadataReady) return const [];
    return const [
      FileInfo(index: 0, path: 'Sample.mp4', size: 10),
      FileInfo(index: 1, path: _title, size: 100),
      FileInfo(index: 2, path: 'Captions.vtt', size: 2),
    ];
  }

  @override
  TorrentStatus getStatus(String torrentId) =>
      TorrentStatus.fromJson({'torrent_id': torrentId, 'has_metadata': true});
  @override
  void selectFile(String torrentId, int fileIndex) => selected.add(fileIndex);
  @override
  String getStreamUrl(String torrentId, int fileIndex) {
    if (fail) throw StateError(_url);
    return _url;
  }

  @override
  void dispose() => changes.close();
}

class _Http extends HttpOverrides {
  String expectedUrl = _url;
  final clients = <_Client>[];
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = _Client(expectedUrl);
    clients.add(client);
    return client;
  }
}

class _Client extends Fake implements HttpClient {
  _Client(this.expectedUrl);

  final String expectedUrl;
  final pending = Completer<HttpClientResponse>();
  int closes = 0;
  @override
  set connectionTimeout(Duration? timeout) {}
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    expect(method, 'HEAD');
    expect(url.toString(), expectedUrl);
    return _Request(pending.future);
  }

  @override
  void close({bool force = false}) {
    expect(force, isTrue);
    closes++;
  }
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.future);
  final Future<HttpClientResponse> future;
  @override
  Future<HttpClientResponse> close() => future;
}

void main() {
  test('the demo has no built-in source or startup torrent', () {
    final entry = File('lib/main.dart').readAsStringSync();
    expect(entry.contains('addTorrent('), isFalse);
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      expect(
        source.contains(
          RegExp(r'https?://|magnet:\?|debugPrint\(|logLevel:\s*.debug'),
        ),
        isFalse,
        reason: file.path,
      );
    }
  });

  test('stream selection and engine errors never log or display the URL', () {
    final log = <String?>[];
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) => log.add(message);
    addTearDown(() => debugPrint = previous);
    final engine = _Engine();
    final source = SeekServeProvider.forTesting(engine);
    addTearDown(source.dispose);
    expect(source.torrents, isEmpty);
    expect(source.selectAndStream(_id, 1), _url);
    expect(log.join().contains('sample-only'), isFalse);
    engine.fail = true;
    expect(source.selectAndStream(_id, 1), isNull);
    expect(source.errorMessage, isNotEmpty);
    expect(source.errorMessage, isNot(contains('sample-only')));
    engine.changes.add(const TorrentError(torrentId: _id, message: _url));
    expect(source.errorMessage, isNot(contains('sample-only')));
    engine.changes.addError(StateError(_url));
    expect(source.errorMessage, isNot(contains('sample-only')));
    expect(log.join().contains('sample-only'), isFalse);
  });

  late _Http http;
  late _Engine engine;
  late SeekServeProvider source;
  const player = PlayerScreen(
    streamUrl: _url,
    torrentId: _id,
    fileName: _title,
  );

  Future<void> mount(WidgetTester tester, {Widget home = player}) async {
    final original = HttpOverrides.current;
    HttpOverrides.global = http = _Http();
    addTearDown(() => HttpOverrides.global = original);
    engine = _Engine();
    source = SeekServeProvider.forTesting(engine);
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => source,
        child: MaterialApp(home: home),
      ),
    );
  }

  testWidgets('subtitle size follows the session across film routes', (
    tester,
  ) async {
    await mount(tester, home: const SizedBox());
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    final finder = find.byType(SsVideoPlayer);
    nav.push(MaterialPageRoute<void>(builder: (_) => player));
    await tester.pumpAndSettle();
    final first = tester.widget<SsVideoPlayer>(finder);
    expect(first.subtitleScale, isNotNull, reason: 'Missing demo preference');
    final scale = first.subtitleScale!;
    expect(scale.value, 1.0);
    scale.value = 1.35;
    await tester.pump();
    expect(tester.widget(finder), same(first));
    expect(http.clients, hasLength(1));
    nav.pop();
    await tester.pumpAndSettle();
    expect(http.clients.single.closes, 1);
    http.expectedUrl = _url.replaceFirst('/video?', '/second?');
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          streamUrl: http.expectedUrl,
          torrentId: 'next',
          fileName: 'Second film.mkv',
        ),
      ),
    );
    await tester.pumpAndSettle();
    final second = tester.widget<SsVideoPlayer>(finder);
    expect(second.title, 'Second film.mkv');
    expect(second.subtitleScale, same(scale));
    expect(second.subtitleScale!.value, 1.35);
    expect(http.clients, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    expect(() => scale.addListener(() {}), throwsFlutterError);
  });

  testWidgets('only tapping the chosen video starts a stream', (tester) async {
    await mount(tester, home: const HomeScreen());
    await tester.enterText(find.byType(TextField), 'local.torrent');
    await tester.tap(find.text('Add'));
    engine.changes.add(const MetadataReceived(torrentId: _id));
    // Give both routes enough time to open even if a spinner never settles.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));
    expect(engine.selected, isEmpty);
    expect(http.clients, isEmpty);
    expect(find.byType(FileSelectionScreen), findsNothing);
    await tester.tap(find.text('Tap to view files'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Captions.vtt'));
    await tester.pump();
    expect(engine.selected, isEmpty);
    await tester.tap(find.text(_title));
    await tester.pumpAndSettle();
    expect(engine.selected, [1]);
    expect(http.clients, hasLength(1));
    expect(
      tester.widget<SsVideoPlayer>(find.byType(SsVideoPlayer)).title,
      _title,
    );
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(FileSelectionScreen), findsOneWidget);
    expect(http.clients.single.closes, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'opening files before metadata keeps the eventual selection available',
    (tester) async {
      await mount(tester, home: const HomeScreen());
      engine.metadataReady = false;
      source.addTorrent('local.torrent');
      await tester.pump();
      await tester.tap(find.text(_id.substring(0, 8)));
      await tester.pumpAndSettle();
      expect(find.text('Waiting for metadata...'), findsOneWidget);
      engine.metadataReady = true;
      engine.changes.add(const MetadataReceived(torrentId: _id));
      await tester.pump();
      expect(find.text(_title), findsOneWidget);
      expect(engine.fileReads, 1);
      expect(engine.selected, isEmpty);
      expect(http.clients, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('one edge-to-edge player owns controls, title and fullscreen', (
    tester,
  ) async {
    await mount(tester);
    final finder = find.byType(SsVideoPlayer);
    expect(finder, findsOneWidget);
    expect(tester.getRect(finder), tester.getRect(find.byType(PlayerScreen)));
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(SelectableText), findsNothing);
    expect(find.textContaining('sample-only'), findsNothing);
    final shared = tester.widget<SsVideoPlayer>(finder);
    expect(shared.title, _title);
    expect(shared.onBack, isNotNull);
    expect(shared.showStreamUrl, isFalse);
    expect(shared.strings.playerError(_url), isNot(contains('sample-only')));
    final state = tester.state(finder);
    shared.onFullscreenToggle!();
    await tester.pump();
    expect(tester.widget<SsVideoPlayer>(finder).isFullscreen, isTrue);
    expect(tester.state(finder), same(state));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(tester.widget<SsVideoPlayer>(finder).isFullscreen, isFalse);
    expect(http.clients, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a failed HEAD can only retry the selected stream', (
    tester,
  ) async {
    await mount(tester);
    final first = http.clients.single;
    first.pending.completeError(const SocketException(_url));
    await tester.pumpAndSettle();
    expect(find.text('Could not connect to the stream.'), findsOneWidget);
    expect(first.closes, 1);
    expect(find.textContaining('sample-only'), findsNothing);
    expect(find.text('Test Public URL'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Retry'));
    await tester.pump();
    expect(http.clients, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    final second = http.clients.last;
    expect(second.closes, 1);
    second.pending.completeError(const SocketException(_url));
    await tester.pump();
    expect([first.closes, second.closes], [1, 1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('duplicate status reports do not rebuild or reopen the player', (
    tester,
  ) async {
    await mount(tester);
    source.addTorrent('local.torrent');
    await tester.pump(const Duration(seconds: 1));
    final finder = find.byType(SsVideoPlayer);
    final current = tester.widget<SsVideoPlayer>(finder);
    expect(current.torrentStatus?.torrentId, _id);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget(finder), same(current));
    expect(http.clients, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });
}
