import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve/seekserve.dart';
import 'package:flutter_seekserve_app/main.dart';
import 'package:flutter_seekserve_app/router.dart';
import 'package:flutter_seekserve_app/subtitle_preference.dart';
import 'package:flutter_seekserve_app/screens/player_screen.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:flutter_test/flutter_test.dart';

const _args = PlayerArgs(
  streamUrl: 'http://127.0.0.1:12345/test?token=sample-only',
  torrentId: 'film',
  fileName: 'Beyond the Tide.mkv',
);

class _PreferenceFile extends Fake implements File {
  _PreferenceFile(this.http, this.saved);
  final _Http http;
  final String? saved;
  final requestsAtRead = <int>[];

  @override
  String get path => throw const FileSystemException('No test storage');

  @override
  Stream<List<int>> openRead([int? start, int? end]) {
    requestsAtRead.add(http.clients.where((c) => c.requested).length);
    return Stream.value((saved ?? '').codeUnits);
  }
}

class _Manager extends SsTorrentManager {
  int peers = 1;

  @override
  TorrentStatus? getStatus(String torrentId) =>
      TorrentStatus.fromJson({'torrent_id': torrentId, 'num_peers': peers});

  void report({int? count}) {
    peers = count ?? peers;
    notifyListeners();
  }
}

class _Http extends HttpOverrides {
  String expectedUrl = _args.streamUrl;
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
  final pending = Completer<HttpClientRequest>();
  bool requested = false;
  int closes = 0;
  @override
  set connectionTimeout(Duration? timeout) {}
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    expect(method, 'HEAD');
    requested = true;
    expect(url.toString(), expectedUrl);
    return pending.future;
  }

  @override
  void close({bool force = false}) {
    expect(force, isTrue);
    closes++;
  }
}

void main() {
  late _Http http;
  late _Manager manager;
  late _PreferenceFile file;
  late GlobalKey<NavigatorState> nav;
  final platform = <MethodCall>[];
  final finder = find.byType(SsVideoPlayer);
  SsVideoPlayer shared(WidgetTester tester) => tester.widget(finder);

  Future<void> open(WidgetTester tester, {String? storedPercent}) async {
    final original = HttpOverrides.current;
    HttpOverrides.global = http = _Http();
    addTearDown(() => HttpOverrides.global = original);
    final messenger = tester.binding.defaultBinaryMessenger;
    platform.clear();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platform.add(call);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    manager = _Manager();
    addTearDown(manager.dispose);
    nav = GlobalKey<NavigatorState>();
    file = _PreferenceFile(http, storedPercent);
    final preference = SubtitlePreference(file);
    addTearDown(preference.dispose);
    await tester.pumpWidget(
      SsTheme(
        data: SsThemeData.dark(),
        child: ManagerScope(
          manager: manager,
          subtitleScale: preference,
          child: WidgetsApp(
            navigatorKey: nav,
            color: const Color(0xff000000),
            onGenerateRoute: AppRouter.generateRoute,
          ),
        ),
      ),
    );
    expect(file.requestsAtRead, isEmpty);
    nav.currentState!.pushNamed('/player', arguments: _args);
    await tester.pumpAndSettle();
  }

  void checkSystemUi({required bool fullscreen}) {
    expect(
      platform
          .lastWhere((c) => c.method == 'SystemChrome.setEnabledSystemUIMode')
          .arguments,
      fullscreen ? 'SystemUiMode.immersiveSticky' : 'SystemUiMode.edgeToEdge',
    );
    expect(
      platform
          .lastWhere((c) => c.method == 'SystemChrome.setPreferredOrientations')
          .arguments,
      (fullscreen
              ? [
                  DeviceOrientation.landscapeLeft,
                  DeviceOrientation.landscapeRight,
                ]
              : DeviceOrientation.values)
          .map((o) => o.toString())
          .toList(),
    );
  }

  testWidgets('no preference I/O until a subtitle or its controls listen', (
    tester,
  ) async {
    await open(tester, storedPercent: '145');
    expect(http.clients, hasLength(1));
    expect(file.requestsAtRead, isEmpty);
    shared(tester).onFullscreenToggle!();
    await tester.pump();
    expect(file.requestsAtRead, isEmpty);
    final scale = shared(tester).subtitleScale!;
    expect(scale.value, 1.0);
    final updates = <double>[];
    void read() => updates.add(scale.value);
    scale.addListener(read);
    await tester.pump();
    expect(file.requestsAtRead, [1]);
    expect(updates, [1.45]);
    scale.removeListener(read);
    scale.addListener(read);
    await tester.pump();
    scale.removeListener(read);
    expect(file.requestsAtRead, [1]);
    expect(http.clients, hasLength(1));
  });

  testWidgets('subtitle size survives fullscreen and a different film', (
    tester,
  ) async {
    await open(tester);
    final first = shared(tester);
    expect(first.subtitleScale, isNotNull, reason: 'Missing app preference');
    final scale = first.subtitleScale!;
    expect(scale.value, 1.0);
    scale.value = 1.35;
    await tester.pump();
    expect(shared(tester), same(first));
    first.onFullscreenToggle!();
    await tester.pump();
    expect(shared(tester).subtitleScale, same(scale));
    expect(http.clients, hasLength(1));
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(http.clients.single.closes, 1);
    http.expectedUrl = _args.streamUrl.replaceFirst('/test?', '/second?');
    nav.currentState!.pushNamed(
      '/player',
      arguments: PlayerArgs(
        streamUrl: http.expectedUrl,
        torrentId: 'film-two',
        fileName: 'Second film.mkv',
      ),
    );
    await tester.pumpAndSettle();
    expect(shared(tester).title, 'Second film.mkv');
    expect(shared(tester).subtitleScale, same(scale));
    expect(shared(tester).subtitleScale!.value, 1.35);
    expect(file.requestsAtRead, isEmpty);
    expect(http.clients, hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the player occupies the full route and owns back and title', (
    tester,
  ) async {
    await open(tester);
    expect(finder, findsOneWidget);
    expect(
      tester.getRect(finder),
      tester.getRect(find.byType(AppPlayerScreen)),
    );
    expect(shared(tester).title, _args.fileName);
    expect(shared(tester).onBack, isNotNull);
    expect(shared(tester).showStreamUrl, isFalse);
    expect(
      shared(tester).strings.playerError(_args.streamUrl),
      isNot(contains('sample-only')),
    );
    expect(find.bySemanticsLabel('Back'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(finder, findsNothing);
    expect(http.clients.single.closes, 1);
  });

  testWidgets(
    'Back leaves fullscreen before leaving playback and never opens a second stream',
    (tester) async {
      await open(tester);
      final state = tester.state(finder);
      shared(tester).onFullscreenToggle!();
      await tester.pump();
      checkSystemUi(fullscreen: true);
      expect(shared(tester).isFullscreen, isTrue);
      expect(shared(tester).torrentStatus, isNull);
      final full = shared(tester);
      manager.report(count: 4);
      await tester.pump();
      expect(shared(tester), same(full));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      checkSystemUi(fullscreen: false);
      expect(shared(tester).isFullscreen, isFalse);
      expect(shared(tester).torrentStatus?.numPeers, 4);
      expect(tester.state(finder), same(state));
      expect(http.clients, hasLength(1));
      expect(http.clients.single.closes, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(finder, findsNothing);
      expect(http.clients.single.closes, 1);
    },
  );

  testWidgets(
    'the overlay back button first restores the original orientation',
    (tester) async {
      await open(tester);
      shared(tester).onFullscreenToggle!();
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      checkSystemUi(fullscreen: false);
      expect(shared(tester).isFullscreen, isFalse);
      expect(http.clients.single.closes, 0);
    },
  );

  testWidgets(
    'forced removal during fullscreen restores system bars and rotation',
    (tester) async {
      await open(tester);
      shared(tester).onFullscreenToggle!();
      await tester.pump();
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      checkSystemUi(fullscreen: false);
      expect(http.clients.single.closes, 1);
    },
  );

  testWidgets(
    'unchanged transfers skip rebuilds and changed peers update in place',
    (tester) async {
      await open(tester);
      final state = tester.state(finder);
      var previous = shared(tester);
      var replacements = 0;
      for (var i = 0; i < 10; i++) {
        manager.report();
        await tester.pump();
        final current = shared(tester);
        if (!identical(previous, current)) replacements++;
        previous = current;
      }
      expect(replacements, 0, reason: 'player updates for 10 unchanged polls');
      manager.report(count: 3);
      await tester.pump();
      expect(shared(tester).torrentStatus?.numPeers, 3);
      expect(tester.state(finder), same(state));
      expect(http.clients, hasLength(1));
    },
  );

  testWidgets(
    'retry hides connection details and late failures cannot revive a closed route',
    (tester) async {
      await open(tester);
      final first = http.clients.single;
      first.pending.completeError(SocketException(_args.streamUrl));
      await tester.pumpAndSettle();
      expect(find.text('Could not connect to the stream.'), findsOneWidget);
      expect(find.textContaining('sample-only'), findsNothing);
      expect(first.closes, 1);
      await tester.tap(find.bySemanticsLabel('Retry'));
      await tester.pump();
      expect(http.clients, hasLength(2));
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      final second = http.clients.last;
      second.pending.completeError(SocketException(_args.streamUrl));
      await tester.pump();
      expect(finder, findsNothing);
      expect([first.closes, second.closes], [1, 1]);
      expect(tester.takeException(), isNull);
    },
  );
}
