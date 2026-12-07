import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// A port whose playing state the test drives, as the user's ▶ would.
class _PlayingPort implements SsSubtitlePort {
  _PlayingPort({this.isPlaying = true});

  bool isPlaying;
  var pauses = 0;
  var plays = 0;
  final calls = <String>[];
  final _playing = StreamController<bool>.broadcast(sync: true);

  /// The user pressed ▶ or ⏸ on the player.
  void userPlays(bool value) {
    isPlaying = value;
    _playing.add(value);
  }

  @override
  bool get playing => isPlaying;

  @override
  Stream<bool> get playingChanges => _playing.stream;

  @override
  Future<void> pause() async {
    pauses++;
    isPlaying = false;
    _playing.add(false);
  }

  @override
  Future<void> play() async {
    plays++;
    calls.add('play');
    isPlaying = true;
    _playing.add(true);
  }

  @override
  Stream<Duration> get position => const Stream.empty();

  @override
  Stream<List<String>> get subtitleLines => const Stream.empty();

  @override
  List<SsSubtitleTrackInfo> get tracks => const [];

  @override
  Future<void> selectTrack(String id) async {}

  @override
  Future<void> selectUri(String uri, {String? title}) async {}

  @override
  Future<void> selectNone() async => calls.add('track off');
}

void main() {
  const hold = SsHold(message: 'Preparo i sottotitoli…', progress: 0.2);

  test('a hold pauses, and releasing resumes only what was playing', () async {
    final port = _PlayingPort();
    final host = SsSubtitleHostController(port);
    host.hold(hold);
    await pumpEventQueue();
    expect(port.pauses, 1);
    expect(host.held.value, hold);
    host.hold(null);
    await pumpEventQueue();
    expect(port.plays, 1);
    expect(host.held.value, isNull);

    final stopped = _PlayingPort(isPlaying: false);
    final other = SsSubtitleHostController(stopped);
    other.hold(hold);
    other.hold(null);
    await pumpEventQueue();
    expect(stopped.pauses, 0, reason: 'a film paused by the user stays as it was');
    expect(stopped.plays, 0);
  });

  test('a new hold updates without a second pause', () async {
    final port = _PlayingPort();
    final host = SsSubtitleHostController(port);
    host.hold(hold);
    await pumpEventQueue();
    host.hold(const SsHold(message: 'Preparo i sottotitoli…', progress: 0.7, remaining: Duration(seconds: 4)));
    await pumpEventQueue();
    expect(port.pauses, 1);
    expect(host.held.value!.progress, 0.7);
  });

  // App DEC-988, DEC-1012: with the subtitles on the video never goes on
  // without the lines of its point. The button during a hold is a real pause.
  test('a pause during a hold keeps the video paused after the hold', () async {
    final port = _PlayingPort();
    final host = SsSubtitleHostController(port);
    host.hold(hold);
    await pumpEventQueue();
    expect(host.holdPaused.value, isFalse);
    host.toggleHoldPause();
    expect(host.holdPaused.value, isTrue);
    expect(host.held.value, hold, reason: 'still waiting for the lines');
    host.hold(null);
    await pumpEventQueue();
    expect(port.plays, 0, reason: 'the person paused it');
    expect(host.holdPaused.value, isFalse);
  });

  test('a second tap goes back to waiting, and the video goes on at the end', () async {
    final port = _PlayingPort();
    final host = SsSubtitleHostController(port);
    host.hold(hold);
    await pumpEventQueue();
    host
      ..toggleHoldPause()
      ..toggleHoldPause();
    expect(host.holdPaused.value, isFalse);
    expect(port.plays, 0, reason: 'the video waits for its lines');
    host.hold(null);
    await pumpEventQueue();
    expect(port.plays, 1);
  });

  test('a video paused before the hold waits paused, and a tap makes it wait to go on', () async {
    final port = _PlayingPort(isPlaying: false);
    final host = SsSubtitleHostController(port);
    host.hold(hold);
    expect(host.holdPaused.value, isTrue);
    host.toggleHoldPause();
    host.hold(null);
    await pumpEventQueue();
    expect(port.plays, 1);
  });

  test('the video started from elsewhere during a hold stops again and keeps waiting', () async {
    final port = _PlayingPort();
    final host = SsSubtitleHostController(port);
    host.hold(hold);
    await pumpEventQueue();
    host.toggleHoldPause();
    port.userPlays(true);
    await pumpEventQueue();
    expect(host.held.value, hold);
    expect(port.isPlaying, isFalse);
    expect(port.pauses, 2);
    expect(host.holdPaused.value, isFalse, reason: 'a play is a wish to go on: back to waiting');
    host.hold(null);
    await pumpEventQueue();
    expect(port.plays, 1);
  });

  test('handing over to a real subtitle ends the hold', () async {
    final port = _PlayingPort();
    final host = SsSubtitleHostController(port);
    host.hold(hold);
    await pumpEventQueue();
    await host.selectEmbedded('2');
    await pumpEventQueue();
    expect(host.held.value, isNull);
    expect(port.plays, 1);
  });

  testWidgets('a hold shows the message with the bar, and the time left once known', (tester) async {
    final held = ValueNotifier<SsHold?>(
      const SsHold(message: 'Preparo i sottotitoli…', progress: 0.4, remaining: Duration(seconds: 12)),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SsHoldOverlay(
          hold: held,
          paused: ValueNotifier(false),
          onTogglePause: () {},
          strings: SsStrings(holdRemainingBuilder: (d) => 'circa ${d.inSeconds} secondi'),
        ),
      ),
    ));
    expect(find.text('Preparo i sottotitoli…'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0.4);
    expect(find.text('circa 12 secondi'), findsOneWidget);

    held.value = const SsHold(message: 'Preparo i sottotitoli…');
    await tester.pump();
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, isNull);
    expect(find.textContaining('secondi'), findsNothing);

    held.value = null;
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('a hidden hold keeps the video held and draws nothing (app BUG-336)', (tester) async {
    final held = ValueNotifier<SsHold?>(const SsHold(message: 'Carico… 26 persone collegate', visible: false));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SsHoldOverlay(hold: held, paused: ValueNotifier(false), onTogglePause: () {}, strings: SsStrings()),
      ),
    ));
    expect(find.text('Carico… 26 persone collegate'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    held.value = const SsHold(message: 'Carico… 26 persone collegate');
    await tester.pump();
    expect(find.text('Carico… 26 persone collegate'), findsOneWidget);
  });

  test('a hidden hold still holds the video (app BUG-336)', () async {
    final port = _PlayingPort();
    final host = SsSubtitleHostController(port);
    host.hold(const SsHold(message: 'm', visible: false));
    await pumpEventQueue();
    expect(port.pauses, 1);
    host.hold(const SsHold(message: 'm'));
    await pumpEventQueue();
    expect(port.pauses, 1, reason: 'shown again, still the same hold');
    expect(port.plays, 0);
  });

  test('a hold is visible unless the host says otherwise', () {
    expect(const SsHold(message: 'm').visible, isTrue);
  });

  testWidgets('the panel says what the video waits for and the host\'s exits take a tap', (tester) async {
    var withoutSubtitles = 0;
    final held = ValueNotifier<SsHold?>(SsHold(
      message: 'Preparo i sottotitoli…',
      detail: 'Il film riparte da solo quando sono pronti',
      progress: 0.3,
      actions: [SsHoldAction(label: 'Guarda senza sottotitoli', onPressed: () => withoutSubtitles++, emphasized: true)],
    ));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SsHoldOverlay(hold: held, paused: ValueNotifier(false), onTogglePause: () {}, strings: SsStrings()),
      ),
    ));
    expect(find.text('Il film riparte da solo quando sono pronti'), findsOneWidget);
    await tester.tap(find.text('Guarda senza sottotitoli'));
    expect(withoutSubtitles, 1);
  });

  testWidgets('waiting, the button is a pause with a ring; paused, a play without it', (tester) async {
    final paused = ValueNotifier(false);
    var toggles = 0;
    final held = ValueNotifier<SsHold?>(const SsHold(message: 'Preparo i sottotitoli…'));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SsHoldOverlay(
          hold: held,
          paused: paused,
          onTogglePause: () => toggles++,
          strings: const SsStrings(holdWaitingLabel: 'In attesa, tocca per mettere in pausa', holdPausedLabel: 'In pausa'),
        ),
      ),
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.bySemanticsLabel('In attesa, tocca per mettere in pausa'), findsOneWidget);
    await tester.tap(find.byType(SsHoldButton));
    expect(toggles, 1);

    paused.value = true;
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.bySemanticsLabel('In pausa'), findsOneWidget);
  });

  testWidgets('a hold without the panel draws only the button with its ring', (tester) async {
    final held = ValueNotifier<SsHold?>(const SsHold(message: 'Preparo i sottotitoli…', panel: false));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SsHoldOverlay(hold: held, paused: ValueNotifier(false), onTogglePause: () {}, strings: SsStrings()),
      ),
    ));
    expect(find.byType(SsHoldButton), findsOneWidget);
    expect(find.text('Preparo i sottotitoli…'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  test('a hold has its panel unless the host says otherwise', () {
    expect(const SsHold(message: 'm').panel, isTrue);
    expect(const SsHold(message: 'm').actions, isEmpty);
  });

  // App DEC-1015: «Guarda senza sottotitoli» is «None» without the choice.
  test('turning off from the host takes the track off first, then tells it, and the video goes on even paused', () async {
    final port = _PlayingPort();
    final host = SsSubtitleHostController(port, onTurnedOff: () => port.calls.add('told'));
    host.hold(hold);
    host.toggleHoldPause();
    host.showLine('Ciao');
    await host.turnOff();
    expect(port.calls, ['track off', 'play', 'told']);
    expect(host.held.value, isNull);
    expect(host.holdPaused.value, isFalse);
    expect(host.line.value, isNull);
  });

  // App DEC-1018 step 2b.2: the app has the host of every new player at once,
  // before any tap, and «Guarda senza sottotitoli» is never told as a choice.
  test('a new player tells its host at once, and its turn off only as a host choice cleared', () async {
    final port = _PlayingPort();
    final told = <SsSubtitleHost>[];
    var cleared = 0;
    final host = ssNewSubtitleHost(port, onTurnedOff: () => cleared++, onHost: told.add);
    expect(told, [host]);
    await host.turnOff();
    expect(cleared, 1);
    expect(port.calls, ['track off']);
  });

  testWidgets('a stopped hold has no ring and no bar, and the button says so', (tester) async {
    final held = ValueNotifier<SsHold?>(
      const SsHold(message: 'I sottotitoli si sono fermati', progress: 0.4, remaining: Duration(seconds: 10), stopped: true),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SsHoldOverlay(
          hold: held,
          paused: ValueNotifier(false),
          onTogglePause: () {},
          strings: SsStrings(holdStoppedLabel: 'Fermo', holdRemainingBuilder: (left) => '${left.inSeconds} s'),
        ),
      ),
    ));
    expect(find.text('I sottotitoli si sono fermati'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('10 s'), findsNothing);
    expect(find.bySemanticsLabel('Fermo'), findsOneWidget);
  });

  // App DEC-1017: «Continua» goes on even when the person paused.
  test('going on ends the hold and plays, even paused by the person', () async {
    final port = _PlayingPort();
    final host = SsSubtitleHostController(port);
    host.hold(hold);
    host.toggleHoldPause();
    final plays = port.plays;
    host.goOn();
    await Future<void>.delayed(Duration.zero);
    expect(host.held.value, isNull);
    expect(host.holdPaused.value, isFalse);
    expect(port.plays, plays + 1);
  });

  // App DEC-1056, DEC-1057: a wait that goes on by itself shows its panel
  // only for a film that wants to go.
  group('the person\'s pause takes the panel away', () {
    const pausedLabel = 'In pausa';
    const strings = SsStrings(holdWaitingLabel: 'In attesa', holdPausedLabel: pausedLabel, holdStoppedLabel: 'Fermo');
    SsHold waiting({List<SsHoldAction> actions = const []}) => SsHold(
          message: 'Preparo i sottotitoli…',
          detail: 'Il film riparte da solo quando sono pronti',
          progress: 0.3,
          actions: actions,
        );
    SsHold stopped(List<SsHoldAction> actions) =>
        SsHold(message: 'I sottotitoli si sono fermati', stopped: true, actions: actions);
    Widget app(Widget child) => MaterialApp(home: Scaffold(body: child));

    test('a hold is on from its first hold to its end, whatever its pause says meanwhile', () async {
      final port = _PlayingPort(isPlaying: false);
      final host = SsSubtitleHostController(port);
      final seen = <(bool, bool)>[];
      host.holdPaused.addListener(() => seen.add((host.holdPaused.value, host.holding)));
      expect(host.holding, isFalse);
      // The start: the player is still, the hold is not on yet.
      host.hold(waiting());
      expect(host.holding, isTrue);
      // Played from elsewhere, then the person's tap: both during the hold.
      port.userPlays(true);
      host.toggleHoldPause();
      // The end, as the menu's «None» makes it.
      host.clear();
      expect(host.holding, isFalse);
      expect(seen, [(true, false), (false, true), (true, true), (false, false)]);
    });

    testWidgets('the host\'s hold in pause: one button in the centre and no panel; ▶ brings the panel back', (tester) async {
      final host = SsSubtitleHostController(_PlayingPort())
        ..hold(waiting(actions: [SsHoldAction(label: 'Guarda senza sottotitoli', onPressed: () {})]));
      await tester.pumpWidget(app(Stack(
        children: [
          SsHoldOverlay.host(host, strings: strings),
          SsWaitPlayButton(
            plain: const Text('plain'),
            size: 52,
            center: true,
            playing: ValueNotifier(false),
            onPlayOrPause: () {},
            strings: strings,
            host: host,
          ),
        ],
      )));
      expect(find.text('Preparo i sottotitoli…'), findsOneWidget);
      await tester.tap(find.byType(SsHoldButton));
      await tester.pump();
      expect(host.holdPaused.value, isTrue);
      expect(find.text('Preparo i sottotitoli…'), findsNothing);
      expect(find.text('Il film riparte da solo quando sono pronti'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('Guarda senza sottotitoli'), findsNothing);
      expect(find.byType(SsHoldButton), findsOneWidget);
      expect(find.bySemanticsLabel(pausedLabel), findsOneWidget);
      await tester.tap(find.byType(SsHoldButton));
      await tester.pump();
      expect(host.holdPaused.value, isFalse);
      expect(find.text('Preparo i sottotitoli…'), findsOneWidget);
      expect(find.text('Guarda senza sottotitoli'), findsOneWidget);
    });

    testWidgets('a wait that does not say so keeps its panel when paused', (tester) async {
      await tester.pumpWidget(app(SsHoldOverlay(
        hold: ValueNotifier(waiting()),
        paused: ValueNotifier(true),
        onTogglePause: () {},
        strings: strings,
      )));
      expect(find.text('Preparo i sottotitoli…'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('a stopped hold keeps its panel in pause, and one that stops in pause shows it', (tester) async {
      final held = ValueNotifier<SsHold?>(waiting());
      await tester.pumpWidget(app(SsHoldOverlay(
        hold: held,
        paused: ValueNotifier(true),
        onTogglePause: () {},
        strings: strings,
        pauseHidesPanel: true,
      )));
      expect(find.text('Preparo i sottotitoli…'), findsNothing);
      held.value = stopped([SsHoldAction(label: 'Riprova', onPressed: () {})]);
      await tester.pump();
      expect(find.text('I sottotitoli si sono fermati'), findsOneWidget);
      expect(find.text('Riprova'), findsOneWidget);
      expect(find.bySemanticsLabel(pausedLabel), findsOneWidget);
    });

    testWidgets('a way out that goes back to waiting ends the pause after its work, another leaves it', (tester) async {
      final order = <String>[];
      final paused = ValueNotifier(true);
      await tester.pumpWidget(app(SsHoldOverlay(
        hold: ValueNotifier(stopped([
          SsHoldAction(label: 'Riprova', onPressed: () => order.add('retry'), backToWaiting: true),
          SsHoldAction(label: 'Guarda senza sottotitoli', onPressed: () => order.add('without')),
        ])),
        paused: paused,
        onTogglePause: () => order.add('toggle'),
        strings: strings,
        pauseHidesPanel: true,
      )));
      await tester.tap(find.text('Riprova'));
      expect(order, ['retry', 'toggle']);
      await tester.tap(find.text('Guarda senza sottotitoli'));
      expect(order, ['retry', 'toggle', 'without']);
      // Not paused: the way out does only its work.
      paused.value = false;
      await tester.pump();
      await tester.tap(find.text('Riprova'));
      expect(order, ['retry', 'toggle', 'without', 'retry']);
    });

    testWidgets('«Riprova» in pause on the host\'s stopped hold: back to waiting, the panel stays', (tester) async {
      final host = SsSubtitleHostController(_PlayingPort());
      host
        ..hold(stopped([
          SsHoldAction(label: 'Riprova', onPressed: () => host.hold(waiting()), backToWaiting: true),
        ]))
        ..toggleHoldPause();
      await tester.pumpWidget(app(SsHoldOverlay.host(host, strings: strings)));
      expect(find.text('I sottotitoli si sono fermati'), findsOneWidget);
      await tester.tap(find.text('Riprova'));
      await tester.pump();
      expect(host.holdPaused.value, isFalse);
      expect(host.holding, isTrue);
      expect(find.text('Preparo i sottotitoli…'), findsOneWidget);
    });
  });
}
