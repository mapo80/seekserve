# SEEKSERVE_SLIM: the smallest library that does what the engine does.
#
# What the engine never uses stays out of libtorrent
# (patches/libtorrent/0004-*, whose switches are all on without this file),
# and the compiler and the linker work for size. The dependencies are cut in
# vcpkg-ports/ and triplets/slim/. scripts/build-android.sh turns it on.

if(SEEKSERVE_ENABLE_WEBTORRENT)
    message(FATAL_ERROR "SEEKSERVE_SLIM leaves out what WebTorrent needs: "
                        "set SEEKSERVE_ENABLE_WEBTORRENT=OFF")
endif()

# --- libtorrent: what is left out ---
set(SEEKSERVE_UNUSED_LIBTORRENT
    i2p                # no I2P router
    mutable-torrents   # BEP 38, 39, 46
    super-seeding
    share-mode
    predictive-pieces
    http-proxy         # the only proxy is SOCKS5
    portmap            # UPnP, NAT-PMP, PCP: off in session_manager.cpp
    lsd                # local peer discovery: off in session_manager.cpp
    ssl-peers          # torrents with a certificate; HTTPS trackers stay
    pread-disk-io      # the engine takes mmap_disk_io, or posix on 32 bits
    alert-msg          # the text of the alerts, which nobody reads
    all-alerts         # the alerts engine.cpp has no handler for
)
foreach(part IN LISTS SEEKSERVE_UNUSED_LIBTORRENT)
    set(${part} OFF CACHE BOOL "" FORCE)
endforeach()
# One test counts the cancels a peer gets in libtorrent's own log.
set(logging ${SEEKSERVE_BUILD_TESTS} CACHE BOOL "" FORCE)
if(NOT SEEKSERVE_BUILD_TESTS)
    # Only the log prints to a stream, and one stream brings in all of the
    # C++ locales, down to the names of the currencies.
    add_compile_definitions(TORRENT_USE_IOSTREAM=0)
endif()

# --- the compiler ---
set(CMAKE_CXX_FLAGS_MINSIZEREL "-Oz -DNDEBUG")
add_compile_options(
    -ffunction-sections -fdata-sections
    -fvisibility=hidden -fvisibility-inlines-hidden
    # Nothing here asks an object for its type.
    -fno-rtti
    # The same bytes from any folder.
    "-ffile-prefix-map=${CMAKE_SOURCE_DIR}=."
    "-ffile-prefix-map=${CMAKE_BINARY_DIR}=build")
if(NOT CMAKE_BUILD_TYPE STREQUAL "Debug")
    add_compile_options(-flto)
    add_link_options(-flto)
endif()

# --- the linker ---
if(ANDROID)
    add_link_options(-Wl,--gc-sections -Wl,--icf=safe -Wl,-O2)
    if(NOT CMAKE_BUILD_TYPE STREQUAL "Debug")
        # With the pinned NDK, merge equivalent IR functions during LTO,
        # then extract repeated instructions. Each outlined function adds
        # unwind metadata. Four reruns matched six, with less linker work.
        # See docs/OTTIMIZZAZIONI-CPP.md for sizes, including compressed.
        add_link_options(
            -Wl,-mllvm,-enable-merge-functions
            -Wl,-mllvm,-machine-outliner-reruns=4
            -Wl,-mllvm,-outliner-benefit-threshold=48)
    endif()
    if(ANDROID_NATIVE_API_LEVEL GREATER_EQUAL 28 OR ANDROID_PLATFORM_LEVEL GREATER_EQUAL 28)
        # Relocations as a bitmap, which Android reads since API 28: 10 KB
        # instead of 900.
        add_link_options(-Wl,--pack-dyn-relocs=android+relr -Wl,--use-android-relr-tags)
    endif()
endif()
