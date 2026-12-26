import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_start.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

class _Client extends Fake implements HttpClient {
  final request = _Request();
  bool cancelled = false;

  @override
  set connectionTimeout(Duration? v) {}
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    expect(method, 'HEAD');
    return request;
  }

  @override
  void close({bool force = false}) {
    cancelled |= force;
  }
}

class _Request extends Fake implements HttpClientRequest {
  final result = Completer<HttpClientResponse>();
  @override
  Future<HttpClientResponse> close() => result.future;
}

class _Response extends Fake implements HttpClientResponse {
  @override
  final int statusCode;
  _Response(this.statusCode);
}

class _Overrides extends HttpOverrides {
  final clients = <_Client>[];
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = _Client();
    clients.add(client);
    return client;
  }
}

// The actual VideoController asks for a native handle after a Flutter frame.
// Stop at that boundary, without creating an mpv instance.
class _Engine extends PlatformPlayer {
  _Engine(this.onHandle) : super(configuration: const PlayerConfiguration());
  final void Function() onHandle;
  int disposals = 0;
  @override
  Future<int> get handle {
    onHandle();
    return Completer<int>().future;
  }

  @override
  Future<void> dispose() async {
    disposals++;
    await super.dispose();
  }
}

void main() {
  late _Overrides http;
  late List<String> errors;
  Widget episode(int i) => Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: SsVideoPlayer(
        streamUrl: 'http://127.0.0.1/episode$i',
        onError: errors.add,
      ),
    ),
  );
  setUp(() {
    errors = [];
    final old = HttpOverrides.current;
    HttpOverrides.global = http = _Overrides();
    addTearDown(() {
      HttpOverrides.global = old;
    });
  });
  testWidgets(
    'an obsolete HEAD must not overwrite the error of the current episode',
    (tester) async {
      await tester.pumpWidget(episode(1));
      await tester.pumpWidget(episode(2));
      http.clients[1].request.result.complete(_Response(503));
      await tester.pump();
      expect(errors, hasLength(1));
      http.clients[0].request.result.complete(_Response(404));
      await tester.pump();
      expect(
        errors,
        hasLength(1),
        reason: 'Only episode 2 is current: $errors',
      );
    },
  );
  testWidgets('returning to the same URL ignores old failures and successes', (
    tester,
  ) async {
    await tester.pumpWidget(episode(1));
    await tester.pumpWidget(episode(2));
    await tester.pumpWidget(episode(1));
    http.clients[0].request.result.completeError(
      const SocketException('network lost'),
    );
    http.clients[1].request.result.complete(_Response(200));
    await tester.pump();
    expect(errors, isEmpty);
    http.clients[2].request.result.completeError(
      const SocketException('offline'),
    );
    await tester.pump();
    expect(errors.single, contains('offline'));
  });
  testWidgets('changing episode and disposing cancel pending HEAD requests', (
    tester,
  ) async {
    await tester.pumpWidget(episode(1));
    await tester.pumpWidget(episode(2));
    await tester.pumpWidget(const SizedBox());
    expect(http.clients.map((c) => c.cancelled), [true, true]);
  });

  testWidgets('a cancelled opening cannot retry or queue late errors', (
    tester,
  ) async {
    final start = SsPlayerStart();
    var starts = 0;
    start.retry(() => starts++);
    await tester.pump(const Duration(seconds: 3));
    start.cancel();
    start.retry(() => starts++);
    await tester.pump(const Duration(seconds: 5));
    expect(starts, 0);
  });

  testWidgets('remote errors keep their four-second debounce', (tester) async {
    final start = SsPlayerStart();
    var starts = 0;
    final pending = start.probe('https://video.example/episode1');
    await tester.pump();
    http.clients.single.request.result.complete(_Response(200));
    expect(await pending, 200);
    start.retry(() => starts++);
    await tester.pump(const Duration(milliseconds: 100));
    start.retry(() => starts++);
    await tester.pump(const Duration(milliseconds: 3999));
    expect(starts, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(starts, 1);
    start.cancel();
  });

  testWidgets('a local format error retries at 250 ms once then waits 4 s', (
    tester,
  ) async {
    final start = SsPlayerStart();
    final pending = start.probe('http://127.0.0.1/episode1');
    await tester.pump();
    http.clients.single.request.result.complete(_Response(200));
    expect(await pending, 200);
    var starts = 0;
    start.retry(() => starts++);
    await tester.pump(const Duration(milliseconds: 100));
    start.retry(() => starts++);
    await tester.pump(const Duration(milliseconds: 149));
    expect(starts, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(starts, 1);
    start.retry(() => starts++);
    await tester.pump(const Duration(milliseconds: 3999));
    expect(starts, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(starts, 2);
    start.cancel();
  });

  testWidgets('disposing before the local retry prevents another open', (
    tester,
  ) async {
    final start = SsPlayerStart();
    final pending = start.probe('http://[::1]/episode1');
    await tester.pump();
    http.clients.single.request.result.complete(_Response(200));
    expect(await pending, 200);
    var starts = 0;
    start.retry(() => starts++);
    await tester.pump(const Duration(milliseconds: 249));
    start.cancel();
    await tester.pump(const Duration(seconds: 5));
    expect(starts, 0);
  });

  testWidgets('a first frame cancels a stale local retry', (tester) async {
    final start = SsPlayerStart();
    final pending = start.probe('http://localhost/episode1');
    await tester.pump();
    http.clients.single.request.result.complete(_Response(200));
    expect(await pending, 200);
    var starts = 0;
    start.retry(() => starts++);
    await tester.pump(const Duration(milliseconds: 100));
    start.recovered();
    await tester.pump(const Duration(seconds: 5));
    expect(starts, 0);
    start.cancel();
  });

  testWidgets(
    'a local controller uses the mounting frame even with a 0.5 ms HEAD',
    (tester) async {
      final start = SsPlayerStart();
      final clock = tester.binding.clock;
      final begin = clock.now();
      Duration? firstHandle;
      final engine = _Engine(() => firstHandle = clock.now().difference(begin));
      var creations = 0;
      VideoController create() {
        creations++;
        return VideoController(Player(platformPlayer: engine));
      }

      VideoController? active;
      await tester.pumpWidget(
        Builder(
          builder: (_) {
            unawaited(
              start.probe('http://127.0.0.1/video', prepare: create).then((
                status,
              ) {
                if (status == 200) active = start.takePrepared() ?? create();
              }),
            );
            return const SizedBox();
          },
        ),
      );
      expect(active, isNull);
      Timer(const Duration(microseconds: 500), () {
        http.clients.single.request.result.complete(_Response(200));
      });
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(microseconds: 16667));
      expect(active, isNotNull);
      expect(creations, 1);
      debugPrint(
        'Local HEAD=500 us, simulated frame=16667 us, native handle request=${firstHandle?.inMicroseconds} us',
      );
      expect(firstHandle, Duration.zero);
      start.cancel();
      expect(engine.disposals, 0);
      await active!.player.dispose();
      expect(engine.disposals, 1);
    },
  );

  for (final failure in ['cancel', 'server', 'socket']) {
    testWidgets('prepared output is released exactly once after $failure', (
      tester,
    ) async {
      final start = SsPlayerStart();
      final engine = _Engine(() {});
      final probe = start.probe(
        'http://localhost/video',
        prepare: () => VideoController(Player(platformPlayer: engine)),
      );
      await tester.pump();
      final request = http.clients.single.request.result;
      if (failure == 'socket') {
        request.completeError(const SocketException('offline'));
        await expectLater(probe, throwsA(isA<SocketException>()));
      } else {
        if (failure == 'cancel') start.cancel();
        request.complete(_Response(failure == 'cancel' ? 200 : 503));
        expect(await probe, failure == 'cancel' ? isNull : 503);
      }
      expect(start.takePrepared(), isNull);
      expect(engine.disposals, 1);
      start.cancel();
      expect(engine.disposals, 1);
    });
  }

  testWidgets('remote probes never prepare a video output', (tester) async {
    final start = SsPlayerStart();
    final probe = start.probe(
      'https://video.example/movie',
      prepare: () => fail('remote streams must wait for HTTP'),
    );
    http.clients.single.request.result.complete(_Response(200));
    expect(await probe, 200);
    expect(start.takePrepared(), isNull);
    start.cancel();
  });

  testWidgets('back survives initial HEAD and a retry issues one fresh HEAD', (
    tester,
  ) async {
    var back = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SsVideoPlayer(
          streamUrl: 'http://127.0.0.1/film',
          onBack: () => back++,
          onError: errors.add,
        ),
      ),
    );
    await tester.tap(find.bySemanticsLabel('Back'));
    expect(back, 1);
    http.clients.single.request.result.complete(_Response(503));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Retry'));
    await tester.pump();
    expect(http.clients, hasLength(2));
    expect(find.text('Connecting...'), findsOneWidget);
    expect(find.bySemanticsLabel('Retry'), findsNothing);
    http.clients.last.request.result.complete(_Response(404));
    await tester.pump();
    expect(errors, hasLength(2));
    await tester.tap(find.bySemanticsLabel('Back'));
    expect(back, 2);
    await tester.pumpWidget(const SizedBox());
  });
}
