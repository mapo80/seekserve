# flutter_seekserve_app

The example app of SeekServe: a torrent added by magnet or file, its files, and the video played while it downloads, with the widgets of `flutter_seekserve_ui` and no Material.

| Screen | File |
|---|---|
| The torrents, with their progress | `lib/screens/home_screen.dart` |
| One torrent: its data and its files | `lib/screens/torrent_detail_screen.dart` |
| The player | `lib/screens/player_screen.dart` |

The native library comes first ([flutter_seekserve](../flutter_seekserve/README.md)), then:

```bash
flutter run
```

It uses BitTorrent directly, with no proxy: the address of who runs it is seen by the other peers.
