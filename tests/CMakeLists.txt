find_package(GTest CONFIG REQUIRED)

include(GoogleTest)

# --- Unit tests ---
add_executable(seekserve-unit-tests
    unit/test_byte_range_mapper.cpp
    unit/test_piece_availability.cpp
    unit/test_metadata_catalog.cpp
    unit/test_byte_source.cpp
    unit/test_file_source.cpp
    unit/test_mkv_subtitle_layout.cpp
    unit/test_mkv_subtitle_source.cpp
    unit/test_mp4_structure.cpp
    unit/test_mp4_mkv_file.cpp
    unit/test_streaming_scheduler.cpp
    unit/test_startup_focus.cpp
    unit/test_ends_ahead.cpp
    unit/test_piece_cache.cpp
    unit/test_piece_reader.cpp
    unit/test_wait_piece.cpp
    unit/test_tracker_list.cpp
    unit/test_tracker_turn.cpp
    unit/test_wait_focus.cpp
    unit/test_listener_need.cpp
    unit/test_peer_share.cpp
    unit/test_upload_tap.cpp
    unit/test_range_parser.cpp
    unit/test_url_path.cpp
    unit/test_logger.cpp
    unit/test_offline_cache.cpp
    unit/test_resume_data.cpp
    unit/test_libtorrent_part_file.cpp
    unit/test_libtorrent_priorities.cpp
    unit/test_libtorrent_removal.cpp
    unit/test_libtorrent_hashes.cpp
    unit/test_measured_settings.cpp
    unit/test_libtorrent_piece_picker.cpp
)

target_link_libraries(seekserve-unit-tests
    PRIVATE
        seekserve-core
        seekserve-serve
        GTest::gtest
        GTest::gtest_main
        GTest::gmock
)

target_compile_definitions(seekserve-unit-tests PRIVATE
    SEEKSERVE_FIXTURE_DIR="${CMAKE_SOURCE_DIR}/fixtures"
)

gtest_discover_tests(seekserve-unit-tests DISCOVERY_TIMEOUT 60)

# --- Integration tests ---
add_executable(seekserve-integration-tests
    integration/test_session_lifecycle.cpp
    integration/test_http_range_server.cpp
    integration/test_http_range_server_wait.cpp
    integration/test_http_range_server_passenger.cpp
    integration/test_http_range_server_prepare.cpp
    integration/test_http_range_server_limits.cpp
    integration/test_engine_streaming.cpp
    integration/test_end_to_end_stream.cpp
    integration/test_stress.cpp
    integration/test_tracker_cas.cpp
    integration/test_hybrid_torrent.cpp
    integration/test_engine_resume_data.cpp
    integration/test_private_magnet.cpp
    integration/test_multi_file_torrent.cpp
    integration/test_passenger_leads.cpp
    integration/test_loopback_socks5.cpp
    integration/test_stuck_blocks.cpp
    integration/test_reannounce.cpp
    integration/test_upload_tap.cpp
)

target_link_libraries(seekserve-integration-tests
    PRIVATE
        seekserve-core
        seekserve-serve
        GTest::gtest
        GTest::gtest_main
        GTest::gmock
)

target_compile_definitions(seekserve-integration-tests PRIVATE
    SEEKSERVE_FIXTURE_DIR="${CMAKE_SOURCE_DIR}/fixtures"
)

gtest_discover_tests(seekserve-integration-tests DISCOVERY_TIMEOUT 60)

# Opt-in storage race tests. Replace the archive's mmap_disk_io object
# in this executable only. No fault injection is linked into the SDK.
if(UNIX AND CMAKE_SIZEOF_VOID_P EQUAL 8)
    set(mapped_source "${CMAKE_SOURCE_DIR}/extern/libtorrent/src/mmap_disk_io.cpp")
    set(delayed_source "${CMAKE_CURRENT_BINARY_DIR}/pending_write_disk.cpp")
    add_custom_command(
        OUTPUT "${delayed_source}"
        COMMAND "${CMAKE_COMMAND}" "-DINPUT=${mapped_source}" "-DOUTPUT=${delayed_source}"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/integration/inject_pending_write.cmake"
        DEPENDS "${mapped_source}" integration/inject_pending_write.cmake
        VERBATIM
    )
    add_executable(seekserve-pending-write-tests EXCLUDE_FROM_ALL
        integration/test_multi_file_torrent.cpp
        "${delayed_source}"
    )
    set_source_files_properties("${delayed_source}" PROPERTIES
        COMPILE_DEFINITIONS "$<TARGET_PROPERTY:torrent-rasterbar,COMPILE_DEFINITIONS>"
    )
    target_include_directories(seekserve-pending-write-tests PRIVATE
        integration "${CMAKE_SOURCE_DIR}/extern/libtorrent/src"
    )
    target_compile_definitions(seekserve-pending-write-tests PRIVATE SEEKSERVE_PENDING_WRITE_TEST)
    target_link_libraries(seekserve-pending-write-tests PRIVATE
        seekserve-core seekserve-serve GTest::gtest_main
    )
endif()

# --- C API tests ---
# Keep SQLite out of the C API test process. The shared SDK already
# contains a private copy and POSIX file locks are process-wide.
add_executable(seekserve-capi-resume-reader unit/capi_resume_reader.cpp)
target_link_libraries(seekserve-capi-resume-reader PRIVATE unofficial::sqlite3::sqlite3 torrent-rasterbar)

add_executable(seekserve-capi-tests
    unit/test_capi.cpp
)

target_link_libraries(seekserve-capi-tests
    PRIVATE
        seekserve-capi
        nlohmann_json::nlohmann_json
        GTest::gtest
        GTest::gtest_main
)

add_dependencies(seekserve-capi-tests seekserve-capi-resume-reader)
target_compile_definitions(seekserve-capi-tests PRIVATE
    SEEKSERVE_RESUME_READER="$<TARGET_FILE:seekserve-capi-resume-reader>"
    SEEKSERVE_FIXTURE_DIR="${CMAKE_SOURCE_DIR}/fixtures"
)

gtest_discover_tests(seekserve-capi-tests DISCOVERY_TIMEOUT 60)
