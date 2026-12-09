/// Reusable UI widgets for SeekServe torrent streaming.
///
/// Provides a complete set of themed, Material-free widgets for
/// torrent management, file browsing, and video playback.
library;

// Theme
export 'src/theme/ss_theme.dart';
export 'src/theme/ss_theme_data.dart';

// Atoms
export 'src/atoms/ss_badge.dart';
export 'src/atoms/ss_button.dart';
export 'src/atoms/ss_card.dart';
export 'src/atoms/ss_chip.dart';
export 'src/atoms/ss_dialog.dart';
export 'src/atoms/ss_icon_button.dart';
export 'src/atoms/ss_progress_bar.dart';
export 'src/atoms/ss_slider.dart';
export 'src/atoms/ss_text_field.dart';

// Composites
export 'src/composites/ss_add_torrent_bar.dart';
export 'src/composites/ss_add_torrent_dialog.dart';
export 'src/composites/ss_delete_confirm.dart';
export 'src/composites/ss_file_tile.dart';
export 'src/composites/ss_server_status_panel.dart';
export 'src/composites/ss_file_tree.dart';
export 'src/composites/ss_stream_mode_badge.dart';
export 'src/composites/ss_torrent_detail.dart';
export 'src/composites/ss_torrent_list.dart';
export 'src/composites/ss_torrent_tile.dart';
export 'src/composites/ss_transfer_stats.dart';

// Player
export 'src/player/ss_buffering_overlay.dart';
export 'src/player/ss_hold_button.dart';
export 'src/player/ss_app_wait.dart';
export 'src/player/ss_hold_overlay.dart';
export 'src/player/ss_player_diagnostics.dart';
export 'src/player/ss_player_life.dart';
export 'src/player/ss_player_log.dart';
export 'src/player/ss_player_probe.dart';
export 'src/player/ss_player_recovery.dart';
export 'src/player/ss_player_status_bar.dart';
export 'src/player/ss_player_unstick.dart';
export 'src/player/ss_position_reporter.dart';
export 'src/player/ss_player_timeline.dart';
export 'src/player/ss_reopen_memory.dart';
export 'src/player/ss_seek_controls.dart';
export 'src/player/ss_strings.dart';
export 'src/player/ss_subtitle_choice.dart';
export 'src/player/ss_track_selector.dart';
export 'src/player/ss_extra_subtitles.dart';
export 'src/player/ss_video_player.dart';

// Controllers
export 'src/controllers/ss_torrent_manager.dart';

// Utils
export 'src/utils/format.dart';
