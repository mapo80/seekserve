# Subtitle size across films

Both Flutter apps keep the same text size when a player route closes and another film opens. The [standalone app](../../flutter_seekserve_app/lib/main.dart) also remembers the size across launches. The [plugin example](../../flutter_seekserve/example/lib/providers/seekserve_provider.dart) demonstrates an in-memory preference that ends with the session.

## Integration

| Owner | Scope | Responsibility |
|---|---|---|
| [Shared player](../../flutter_seekserve_ui/lib/src/player/ss_video_player.dart) | One playback surface | Display text and adjust size using the optional `subtitleScale` notifier. The host owns the notifier. |
| [Example provider](../../flutter_seekserve/example/lib/providers/seekserve_provider.dart) | One application session | Create a `ValueNotifier<double>(1.0)`, pass the same object to each film and dispose it with the provider. |
| [App preference](../../flutter_seekserve_app/lib/subtitle_preference.dart) | One app installation | Read the saved percentage on first use, combine slider updates and persist the last selection. |

The factor ranges from 0.75 to 2.00 in 0.05 steps. A factor of 1.35 means 135% of the player's normal subtitle size before platform text scaling. Only the standalone app stores a preference. It reuses the documents directory already obtained at engine startup and keeps `seekserve-subtitle-size` next to the download directory. The file contains just an integer percentage such as `135`. The engine database and player packages have no preference storage requirements.

### When storage is accessed

- Opening a film, entering fullscreen and polling transfer statistics require no preference reads or writes. The first nonempty text cue or subtitle size control listens to the notifier. This starts one asynchronous read per app session. Text can briefly use the default while that read finishes.
- The app reads up to four bytes to reject oversized values. Missing or corrupt data leaves the 100% default in memory. An explicit choice, including reset, takes precedence over an outstanding read.
- Each change updates the player immediately. After 200 ms without another edit, the app writes the last value to an adjacent temporary file, flushes it and renames it over the preference. One writer runs at a time. While it runs, only the latest pending choice is retained.
- Leaving the foreground and disposing the owner request an immediate flush. The previous saved value survives a failed write. A subsequent flush can retry. If the OS terminates the process before saving completes, the last edit can be lost.

## Regression checks

All 16 standalone app tests and 12 example tests passed on macOS with Flutter 3.50.4 and Dart 3.14.4 on December 26, 2026. Route tests use the shared player with controlled HTTP responses. The storage tests use both real temporary files and a controlled file implementation. Timer tests advance the Flutter test clock. These checks cover state, ordering and I/O counts. For player timing, see the [playback report](player.md).

| Check | Reproduced behavior or controlled condition | Verified outcome |
|---|---|---|
| [App routes](../../flutter_seekserve_app/test/player_screen_test.dart) and [example routes](../../flutter_seekserve/example/test/player_screen_test.dart) | Neither route supplied a shared preference. | 135% survived opening a second film with a different stream URL. A size change kept the same player and HTTP session. |
| `a fresh app session restores subtitle size from disk` | A session-only notifier returned to 100% after recreation. | A new owner read 135% from the real preference file. |
| `no preference I/O until a subtitle or its controls listen` | Restoring on the first player frame read once even without captions. | Zero reads through the initial HTTP request and fullscreen change. The first listener restored 145% with a single read. Another listener caused no additional read. |
| `a drag saves once after idle and lifecycle changes drain edits` | 26 size changes at 8 ms intervals on a controlled clock. | Zero writes during the drag, one after the idle interval. Pausing and disposal flushed subsequent changes. |
| `a stalled write cannot finish after a newer selection` | The 125% write stalled while 135%, 150% and 180% were selected. | The writer committed 125% and then 180%. No intervening writes ran. |
| `one late restore cannot overwrite a quick edit or notify after disposal` | The saved 185% arrived after the user chose 135%. | The new 135% choice won. A separate late read after disposal produced no notification. |
| `an immediate reset wins even before the saved size arrives` | Reset matched the provisional 100% and was ignored. The late 185% value then replaced it. | Reset prevailed and saved 100%. |
| `failed staging preserves the prior file and a later flush retries` | A directory blocked the temporary file path. | The previous 125% remained readable. After the obstruction cleared, the app saved 150%. |

The separate [restart probe](../../flutter_seekserve_app/test/subtitle_process.dart) uses two Flutter test processes with a shared temporary directory. The first selects 115% and then 135%, simulates the app pausing and waits for the save to finish. The second attaches a listener and verifies the restored 135% value. Both check that the final file contains `135` and that no staged file remains. The probe tests the app's preference owner on the host. A device process kill during a write is outside the test.

### Reproduce

From the repository root, run the two consumer suites. The [preference tests](../../flutter_seekserve_app/test/subtitle_preference_test.dart) run within the first suite.

```bash
set -e
for app in flutter_seekserve_app flutter_seekserve/example; do
  (
    cd "$app"
    flutter pub get
    flutter test --no-pub -j 1 -r expanded
  )
done
```

After the app dependencies are resolved, run the two-process check from the repository root. Both invocations should print a different process ID and the same value of `1.35`.

```bash
set -eu
cd flutter_seekserve_app
export SEEKSERVE_SUBTITLE_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/subtitle test.XXXXXX")"
for stage in write read; do
  SEEKSERVE_SUBTITLE_TEST_STAGE="$stage" flutter test --no-pub test/subtitle_process.dart -r expanded
done
rm "$SEEKSERVE_SUBTITLE_TEST_DIR/size"
rmdir "$SEEKSERVE_SUBTITLE_TEST_DIR"
```
