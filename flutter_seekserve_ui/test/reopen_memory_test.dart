import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// What a stream opened again keeps of the player before (app BUG-836, the
/// code review): playing or not, the audio and subtitle tracks. media_kit's
/// `open()` first stops the player, which then says it is paused and on the
/// automatic tracks: a second reopen asked during the first must not read
/// that.
void main() {
  test('a reopen takes what the player says now', () {
    final memory = SsReopenMemory<String>();
    expect(memory.take('playing, Italian audio', reopening: false), 'playing, Italian audio');
  });

  test('a reopen during another keeps what the first one took', () {
    final memory = SsReopenMemory<String>();
    memory.take('playing, Italian audio', reopening: false);
    expect(memory.take('stopped, auto tracks', reopening: true), 'playing, Italian audio');
  });

  test('once the reopen is over, the next one takes the player again', () {
    final memory = SsReopenMemory<String>();
    memory.take('playing, Italian audio', reopening: false);
    memory.take('stopped, auto tracks', reopening: true);
    expect(memory.take('paused, English audio', reopening: false), 'paused, English audio');
  });

  test('a reopen during one this memory never saw takes the player', () {
    final memory = SsReopenMemory<String>();
    expect(memory.take('paused', reopening: true), 'paused');
  });
}
