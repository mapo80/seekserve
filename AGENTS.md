# Working on SeekServe

## Player UI

Read the [Last Light design guidelines](docs/design/guidelines.md) before changing any player surface, including sheets, host overlays, subtitles and gestures. Compare the [production screenshots](docs/player/) with the [research](docs/design/README.md) and [subtitle findings](docs/design/subtitles.md). The prototype records design decisions. The Flutter widgets and their tests define what ships.

- Implement playback controls once in [flutter_seekserve_ui](flutter_seekserve_ui/lib/src/player/). Both apps should use the same controls. Keep the video texture mounted during appearance changes and keep frame-rate updates away from static controls.
- Resolve the accent from the current host theme. Retest a live theme change with the sheet open. Preserve contrast, a visible selected state beyond color, accessible names and actions, and touch targets of at least 48 logical pixels.
- Exercise portrait and short landscape layouts, safe insets, enlarged text, long translations and keyboard or assistive navigation. An inactive caption, a text cue and a host-provided translation must keep their intended behavior. Changing text size must leave track choice, play state and position alone.
- Reproduce a problem in a named test before changing the implementation. Try the current contract first. Keep one supported path and migrate its consumers in the same change. Record the observed failure, the fix and the passing checks. Distinguish a proposed improvement from measured behavior.
- Keep documentation and test descriptions in English. Update the [README player section](README.md#the-flutter-player), [integration guide](docs/ADOPTION.md), screenshots and measurements whenever behavior or setup changes. Record new reusable conventions in the design guidelines.

## Verify the change

From the repository root, run the focused widget and paint tests first. Run the entire package before delivery.

```bash
(
  cd flutter_seekserve_ui
  flutter pub get
  flutter analyze
  flutter test --no-pub -j 2 test/player_overlay_test.dart test/player_paint_test.dart test/player_scene_test.dart
  flutter test --no-pub -j 2
)
python3 -B tests/test_release_guide.py -v
(cd tests/android_visible && python3 -B -m unittest discover -v)
```

Regenerate changed captures using the [production scene test](docs/benchmarks/player.md#last-light-controls-and-theme-checks). Inspect both orientations. Check any affected host app and playback package. Measure changes to gesture or rendering work with the [release Android lab](tests/android_visible/README.md) on a dedicated headless emulator. Keep failed attempts, frame timings and presentation data. Report 60 Hz as a measured result for specific runs. A widget test or a playback callback alone cannot establish display cadence.

## Native and integration tests

Use [the C++ guide](docs/OTTIMIZZAZIONI-CPP.md) and [the offline test runner](scripts/test-offline.sh). Keep tests on private fixtures and loopback. Some unfiltered integration tests can start public discovery. Keep generated builds, emulator data, personal paths and downloaded dependencies outside version control. The maintained [media fork](external/media_kit/) and [libtorrent patches](patches/libtorrent/) are source inputs.
