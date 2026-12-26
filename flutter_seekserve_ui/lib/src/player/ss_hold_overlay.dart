import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/ss_theme.dart';
import 'ss_player_accent.dart';
import 'ss_extra_subtitles.dart';
import 'ss_hold_button.dart';
import 'ss_hold_transport.dart';
import 'ss_strings.dart';

/// The host's hold over the video (app WORK-47, DEC-988, DEC-1012): the
/// waiting button and, with the panel, what the video waits for, what to
/// expect, the bar, the time left once known and the host's ways out; a
/// stopped hold without the ring, the bar and the time (app DEC-1015). Nothing
/// without a hold, or with a hold that is not visible (app BUG-336). With the
/// person's pause only the button stays, unless the hold is stopped
/// ([pauseHidesPanel], app DEC-1056). Only the
/// button and the ways out take a tap: elsewhere a tap still reaches the
/// player, which shows its controls.
class SsHoldOverlay extends StatelessWidget {
  const SsHoldOverlay({
    super.key,
    required this.hold,
    required this.paused,
    required this.onTogglePause,
    required this.strings,
    this.pauseHidesPanel = false,
  });

  /// The hold of [host], whose pause is the person's alone: it takes the
  /// panel away (app DEC-1056).
  SsHoldOverlay.host(SsSubtitleHostController host, {super.key, required this.strings})
      : hold = host.held,
        paused = host.holdPaused,
        onTogglePause = host.toggleHoldPause,
        pauseHidesPanel = true;

  final ValueListenable<SsHold?> hold;

  /// Whether the person paused the video during the hold.
  final ValueListenable<bool> paused;

  /// The person's tap on the waiting button.
  final VoidCallback onTogglePause;
  final SsStrings strings;

  /// Whether [paused] is the person's pause alone, never the player still
  /// by itself: the panel of a hold that is not stopped then goes with it,
  /// and only the button stays (app DEC-1056).
  final bool pauseHidesPanel;

  /// How much at most the text grows with the phone's big text.
  static const maxTextScale = 1.3;

  static const _text = TextStyle(fontSize: 15, color: Color(0xFFFFFFFF));
  static const _small = TextStyle(fontSize: 13, color: Color(0xCCFFFFFF));

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<SsHold?>(
        valueListenable: hold,
        builder: (context, value, _) {
          if (value == null || !value.visible) return const SizedBox.shrink();
          // Big text grows at most 130 %, and the panel scrolls within the
          // screen, in landscape with two ways out too (app DEC-1016).
          return MediaQuery.withClampedTextScaling(
            maxScaleFactor: maxTextScale,
            child: Center(
              child: SingleChildScrollView(
                child: ValueListenableBuilder<bool>(
                  valueListenable: paused,
                  builder: (context, isPaused, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      HoldTransport.around(context, SsHoldButton(
                        paused: isPaused,
                        stopped: value.stopped,
                        onPressed: onTogglePause,
                        label: isPaused
                            ? strings.holdPausedLabel
                            : (value.stopped ? strings.holdStoppedLabel : strings.holdWaitingLabel),
                      )),
                      if (value.panel && !_hiddenByPause(value, isPaused)) ...[
                        const SizedBox(height: 12),
                        _panel(value, isPaused, playerAccent(SsTheme.of(context))),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );

  // A stopped hold waits for the person's choice: its ways out stay.
  bool _hiddenByPause(SsHold value, bool isPaused) => pauseHidesPanel && isPaused && !value.stopped;

  Widget _panel(SsHold value, bool isPaused, Color accent) {
    final remaining = value.remaining;
    final detail = value.detail;
    return Container(
      constraints: const BoxConstraints(maxWidth: 320),
      margin: const EdgeInsets.symmetric(horizontal: 24),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: const Color(0xCC000000), borderRadius: BorderRadius.circular(12)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IgnorePointer(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(value.message, style: _text, textAlign: TextAlign.center),
                ),
                if (detail != null) ...[
                  const SizedBox(height: 4),
                  Text(detail, style: _small, textAlign: TextAlign.center),
                ],
                // A stopped hold waits for no work: nothing moves (app DEC-1015).
                if (!value.stopped) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: value.progress, color: accent),
                ],
                if (remaining != null && !value.stopped) ...[
                  const SizedBox(height: 8),
                  Text(strings.holdRemaining(remaining), style: _small),
                ],
              ],
            ),
          ),
          if (value.actions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [for (final action in value.actions) _action(action, isPaused, accent)],
            ),
          ],
        ],
      ),
    );
  }

  Widget _action(SsHoldAction action, bool isPaused, Color accent) {
    // A way out that puts the wait back to work also ends the person's
    // pause, after its own work (app DEC-1057).
    void onPressed() {
      action.onPressed();
      if (action.backToWaiting && isPaused) onTogglePause();
    }

    return action.emphasized
        ? FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: accent.computeLuminance() > .179 ? Colors.black : Colors.white,
            ),
            onPressed: onPressed, child: Text(action.label))
        : TextButton(
            onPressed: onPressed,
            child: Text(action.label, style: const TextStyle(color: Color(0xFFFFFFFF))),
          );
  }
}
