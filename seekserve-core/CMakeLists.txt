add_library(seekserve-core STATIC
    src/error.cpp
    src/session_manager.cpp
    src/alert_dispatcher.cpp
    src/metadata_catalog.cpp
    src/byte_range_mapper.cpp
    src/piece_availability.cpp
    src/streaming_scheduler.cpp
    src/startup_focus.cpp
    src/ends_ahead.cpp
    src/piece_reader.cpp
    src/wait_piece.cpp
    src/tracker_list.cpp
    src/tracker_turn.cpp
    src/wait_focus.cpp
    src/listener_need.cpp
    src/peer_share.cpp
    src/peer_share_plugin.cpp
    src/measured_settings.cpp
    src/upload_tap.cpp
    src/piece_cache.cpp
    src/byte_source.cpp
    src/file_source.cpp
    src/ebml.cpp
    src/subtitle_track.cpp
    src/mkv_structure.cpp
    src/mkv_subtitle_layout.cpp
    src/mkv_subtitle_source.cpp
    src/mp4_structure.cpp
    src/mp4_sample_cursor.cpp
    src/mp4_mkv_plan.cpp
    src/mp4_mkv_file.cpp
    src/offline_cache.cpp
    src/resume_data.cpp
)

target_include_directories(seekserve-core
    PUBLIC
        $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
        $<INSTALL_INTERFACE:include>
)

target_link_libraries(seekserve-core
    PUBLIC
        torrent-rasterbar
        Boost::system
        spdlog::spdlog
        unofficial::sqlite3::sqlite3
)

# What the build asked for, so that session_manager.cpp can check what
# libtorrent was really built with
target_compile_definitions(seekserve-core
    PUBLIC
        SEEKSERVE_WEBTORRENT=$<BOOL:${SEEKSERVE_ENABLE_WEBTORRENT}>
)
