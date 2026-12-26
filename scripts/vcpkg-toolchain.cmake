# CMake preset schema 3 cannot express a fallback for an unset environment variable.
if("$ENV{VCPKG_ROOT}" STREQUAL "")
    include("$ENV{HOME}/vcpkg/scripts/buildsystems/vcpkg.cmake")
else()
    include("$ENV{VCPKG_ROOT}/scripts/buildsystems/vcpkg.cmake")
endif()
