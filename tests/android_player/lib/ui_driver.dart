// Release-mode touch probe for the actual player. No per-frame platform calls.
import 'dart:async';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

class UiDriver {
  UiDriver(this.log, this.commits);

  final Future<void> Function(String) log;
  final int Function() commits;
  final _scheduler = SchedulerBinding.instance;
  final _samples = <FrameTiming>[];
  final _phases = <String>[];
  int _id = 100;
  Offset _position = Offset.zero;

  Element? _element(String label) {
    Element? found;
    void search(Element e) {
      final child = e.widget;
      if (child is Semantics && child.properties.label == label) {
        found = e;
        return;
      }
      if (child is IgnorePointer && child.ignoring) return;
      e.visitChildElements(search);
    }

    search(WidgetsBinding.instance.rootElement!);
    return found;
  }

  RenderBox _box(String label) {
    final box = _element(label)?.findRenderObject();
    if (box is! RenderBox || !box.hasSize)
      throw StateError('missing_${label.replaceAll(' ', '_')}');
    return box;
  }

  Offset _center(String label) {
    final box = _box(label);
    return box.localToGlobal(box.size.center(Offset.zero));
  }

  Future<int> _frame([void Function(Duration)? tick]) {
    final done = Completer<int>();
    _scheduler.scheduleFrameCallback((_) {
      try {
        final time = _scheduler.currentSystemFrameTimeStamp;
        tick?.call(time);
        done.complete(time.inMicroseconds);
      } catch (error, stack) {
        done.completeError(error, stack);
      }
    });
    return done.future;
  }

  void _down(Duration time, Offset at) {
    _position = at;
    GestureBinding.instance.handlePointerEvent(
      PointerDownEvent(
        pointer: ++_id,
        position: at,
        timeStamp: time,
        buttons: kPrimaryButton,
      ),
    );
  }

  void _move(Duration time, Offset to) {
    GestureBinding.instance.handlePointerEvent(
      PointerMoveEvent(
        pointer: _id,
        position: to,
        delta: to - _position,
        timeStamp: time,
        buttons: kPrimaryButton,
      ),
    );
    _position = to;
  }

  void _up(Duration time) {
    GestureBinding.instance.handlePointerEvent(
      PointerUpEvent(pointer: _id, position: _position, timeStamp: time),
    );
  }

  Future<void> _tap(Offset at) async {
    await _frame((t) => _down(t, at));
    await _frame(_up);
    await Future<void>.delayed(const Duration(milliseconds: 320));
  }

  void _phase(String name, int begin, int end, {int moves = 0}) {
    _phases.add('UI_PHASE name=$name start=$begin end=$end moves=$moves');
  }

  Future<void> _drag(bool fine) async {
    final rail = _box('Playback position');
    final span = rail.size.width;
    final start = rail.localToGlobal(
      Offset(span * (fine ? .75 : .15), rail.size.height / 2),
    );
    await _frame((t) => _down(t, start));
    final origin = fine ? start.translate(0, -54) : start;
    if (fine) await _frame((t) => _move(t, origin));
    // Include every motion sample, including the first after the lift.
    const count = 180;
    int? first;
    for (var i = 1; i <= count; i++) {
      final at = origin.translate(span * (fine ? -.60 : .55) * i / count, 0);
      final stamp = await _frame((time) => _move(time, at));
      first ??= stamp;
    }
    final end = await _frame(_up);
    _phase(fine ? 'fine' : 'drag', first!, end, moves: count);
    await Future<void>.delayed(const Duration(milliseconds: 950));
  }

  // Keep the frame rate trial independent from ADB and screenshot latency.
  Future<void> measureCaptions(Size size) async {
    final outside = Offset(size.width * .2, size.height * .32);
    Future<void> tapControl(String label) async {
      final e = _element(label);
      if (e == null) throw StateError('missing_${label.replaceAll(' ', '_')}');
      await Scrollable.ensureVisible(e);
      await _frame();
      await _tap(_center(label));
    }

    Future<void> open() async {
      if (_element('Playback position') == null) await _tap(outside);
      await tapControl('Subtitles');
    }

    Future<void> sample(String stage) async {
      final track = _element('English')?.widget;
      if (track is! Semantics || track.properties.selected != true) {
        throw StateError('subtitle_not_selected');
      }
      await tapControl('Done');
      if (_element('Playback position') != null) await _tap(outside);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (commits() != 0 || _element('Playback position') != null) {
        throw StateError('unexpected_transport_change');
      }
      await log('CAPTION stage=$stage');
      await Future<void>.delayed(const Duration(milliseconds: 3500));
    }

    try {
      await open();
      await tapControl('English');
      await sample('normal');
      await open();
      await tapControl('Text size');
      for (var i = 0; i < 6; i++) {
        await tapControl('Increase subtitle size');
      }
      await tapControl('Back to tracks');
      await sample('large');
      await open();
      await tapControl('Text size');
      await tapControl('Reset');
      await tapControl('Back to tracks');
      await sample('reset');
    } on StateError catch (e) {
      await log('ERROR reason=${e.message}');
    }
  }

  Future<void> measure(Size size) async {
    final accept = _samples.addAll;
    _scheduler.addTimingsCallback(accept);
    try {
      final area = Offset(size.width * .2, size.height * .32);
      final begin = await _frame();
      if (_element('Playback position') == null) await _tap(area);
      _box('Playback position');
      await _tap(area);
      if (_element('Playback position') != null)
        throw StateError('hide_failed');
      await _tap(area);
      _box('Playback position');
      _phase('controls', begin, await _frame());
      await _drag(false);
      await _drag(true);
      final tracks = await _frame();
      await _tap(_center('Audio'));
      await _tap(_center('Italian'));
      final selected = _element('Italian')?.widget;
      if (selected is! Semantics || selected.properties.selected != true) {
        throw StateError('track_not_selected');
      }
      await _tap(_center('Done'));
      if (_element('Done') != null) throw StateError('track_not_closed');
      _phase('tracks', tracks, await _frame());
      // Release engines batch timing callbacks. Flush after interaction.
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      await _frame();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    } on StateError catch (e) {
      await log('ERROR reason=${e.message}');
      return;
    } finally {
      _scheduler.removeTimingsCallback(accept);
    }
    const stages = [
      FramePhase.vsyncStart,
      FramePhase.buildStart,
      FramePhase.buildFinish,
      FramePhase.rasterStart,
      FramePhase.rasterFinish,
    ];
    for (final phase in _phases) {
      await log(phase);
    }
    for (var i = 0; i < _samples.length; i += 24) {
      final data = _samples
          .skip(i)
          .take(24)
          .map((frame) => stages.map(frame.timestampInMicroseconds).join(','))
          .join('|');
      await log('UI_SAMPLES data=$data');
    }
    await log('UI_RESULT commits=${commits()} panels=1');
  }
}
