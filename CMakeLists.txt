cmake_minimum_required(VERSION 3.21)

# --- Options ---
option(SEEKSERVE_ENABLE_WEBTORRENT "Build libtorrent with WebTorrent (WebRTC), on OpenSSL" OFF)
option(SEEKSERVE_BUILD_TESTS "Build tests" ON)
option(SEEKSERVE_BUILD_DEMO "Build demo CLI" ON)
option(SEEKSERVE_BUILD_CAPI "Build C API library" ON)
option(SEEKSERVE_SLIM "Leave out what the engine does not use, build for size (cmake/slim.cmake)" OFF)
option(SEEKSERVE_CAPI_STATIC "Build C API as static library (for iOS XCFramework)" OFF)

# --- What vcpkg brings, for these options (the features of vcpkg.json) ---
# Before project(), where vcpkg reads them.
set(VCPKG_MANIFEST_NO_DEFAULT_FEATURES ON)
if(SEEKSERVE_ENABLE_WEBTORRENT)
    # libdatachannel is written for OpenSSL.
    set(VCPKG_MANIFEST_FEATURES webtorrent)
else()
    set(VCPKG_MANIFEST_FEATURES tls)
endif()
if(SEEKSERVE_SLIM)
    list(APPEND VCPKG_MANIFEST_FEATURES small-sqlite)
else()
    list(APPEND VCPKG_MANIFEST_FEATURES sqlite)
endif()
if(SEEKSERVE_BUILD_TESTS)
    list(APPEND VCPKG_MANIFEST_FEATURES tests)
endif()

project(SeekServe VERSION 0.6.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# --- libtorrent (submodule) ---
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(deprecated-functions OFF CACHE BOOL "" FORCE)
if(SEEKSERVE_ENABLE_WEBTORRENT)
    set(webtorrent ON CACHE BOOL "" FORCE)
else()
    # libtorrent's own default is ON since 2.1, and WebRTC does not go through
    # the SOCKS proxy (session_manager.cpp stops the build if they disagree)
    set(webtorrent OFF CACHE BOOL "" FORCE)
endif()
# seekserve's patches to libtorrent (patches/libtorrent, app BUG-202), applied
# to the submodule's sources before they are built, once: a patch already there
# is left as it is, and one that applies neither way stops the configure.
find_package(Git REQUIRED)
file(GLOB SEEKSERVE_LIBTORRENT_PATCHES "${CMAKE_CURRENT_SOURCE_DIR}/patches/libtorrent/*.patch")
list(SORT SEEKSERVE_LIBTORRENT_PATCHES)
foreach(patch IN LISTS SEEKSERVE_LIBTORRENT_PATCHES)
    execute_process(
        COMMAND ${GIT_EXECUTABLE} apply --reverse --check ${patch}
        WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/extern/libtorrent
        RESULT_VARIABLE patch_there OUTPUT_QUIET ERROR_QUIET)
    if(NOT patch_there EQUAL 0)
        execute_process(
            COMMAND ${GIT_EXECUTABLE} apply ${patch}
            WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/extern/libtorrent
            RESULT_VARIABLE patch_applied)
        if(NOT patch_applied EQUAL 0)
            message(FATAL_ERROR "seekserve: ${patch} does not apply to extern/libtorrent")
        endif()
        message(STATUS "seekserve: applied ${patch}")
    endif()
endforeach()

if(SEEKSERVE_SLIM)
    include(cmake/slim.cmake)
endif()

add_subdirectory(extern/libtorrent EXCLUDE_FROM_ALL)

# --- vcpkg-managed dependencies ---
find_package(Boost REQUIRED COMPONENTS system)
find_package(nlohmann_json CONFIG REQUIRED)
find_package(unofficial-sqlite3 CONFIG REQUIRED)

# --- Subdirectories ---
add_subdirectory(seekserve-core)
add_subdirectory(seekserve-serve)

if(SEEKSERVE_BUILD_CAPI)
    add_subdirectory(seekserve-capi)
endif()

if(SEEKSERVE_BUILD_DEMO)
    add_subdirectory(seekserve-demo)
endif()

if(SEEKSERVE_BUILD_TESTS)
    enable_testing()
    add_subdirectory(tests)
endif()

# Optional on-device chart driver. No test code or seeder in libseekserve.so.
if(ANDROID AND SEEKSERVE_BUILD_CAPI AND NOT SEEKSERVE_CAPI_STATIC)
    add_executable(seekserve-chart EXCLUDE_FROM_ALL tests/android_visible/serve.cpp)
    target_link_libraries(seekserve-chart PRIVATE seekserve-capi seekserve-core nlohmann_json::nlohmann_json)
endif()
