# SQLite's parser and code generator without what offline_cache.cpp never
# asks. SQLite supports SQLITE_OMIT_* only from its full sources, where they
# go into the parser too, not on the single file it ships.
#
# To add one: the whole of OfflineCacheTest must pass, and the compiler must
# give no "has internal linkage but is not defined" (it stops the build
# below). VACUUM, ATTACH and VIRTUALTABLE cannot go: the first two leave
# functions without a body, and without the third there is no ALTER TABLE,
# which brings the databases of old versions up to date.
vcpkg_check_linkage(ONLY_STATIC_LIBRARY)

vcpkg_download_distfile(ARCHIVE
    URLS "https://sqlite.org/2026/sqlite-src-3510200.zip"
    FILENAME "sqlite-src-3510200.zip"
    SHA512 89e1c76d6cae41f2ececb85af2e8bfd5cf60e8b9e3d8a48f98f3913513762bc8846f6b5c28e76cca12505ce670cdaf6ca95ecb2267b9527e47929fb928847605
)
vcpkg_extract_source_archive(SOURCE_PATH ARCHIVE "${ARCHIVE}")

set(OMIT
    ANALYZE AUTHORIZATION AUTOINCREMENT BLOB_LITERAL COMPILEOPTION_DIAGS
    COMPLETE CTE DATETIME_FUNCS DECLTYPE DEPRECATED DESERIALIZE EXPLAIN
    FOREIGN_KEY GENERATED_COLUMNS GET_TABLE INCRBLOB INTEGRITY_CHECK JSON
    LOAD_EXTENSION LOCALTIME PROGRESS_CALLBACK REINDEX SHARED_CACHE
    TCL_VARIABLE TRACE TRIGGER UTF16 VIEW WINDOWFUNC
)
list(TRANSFORM OMIT PREPEND "-DSQLITE_OMIT_")
list(JOIN OMIT " " OMIT_FLAGS)

# Written by the build machine's compiler alone: SQLite brings its own Tcl.
# In a folder of its own each time, as its generators do not see that the
# list above changed.
set(GENERATED "${CURRENT_BUILDTREES_DIR}/generated")
file(REMOVE_RECURSE "${GENERATED}")
file(MAKE_DIRECTORY "${GENERATED}")
find_program(MAKE NAMES gmake make REQUIRED)
# The target's compiler is not for the programs that run here.
unset(ENV{CC})
unset(ENV{CFLAGS})
vcpkg_execute_required_process(
    COMMAND "${SOURCE_PATH}/configure" --disable-tcl --disable-readline
    WORKING_DIRECTORY "${GENERATED}"
    LOGNAME "configure-${TARGET_TRIPLET}")
vcpkg_execute_required_process(
    COMMAND "${MAKE}" sqlite3.c "OPTS=${OMIT_FLAGS}"
    WORKING_DIRECTORY "${GENERATED}"
    LOGNAME "generate-${TARGET_TRIPLET}")

file(COPY "${CMAKE_CURRENT_LIST_DIR}/CMakeLists.txt" DESTINATION "${GENERATED}")
vcpkg_cmake_configure(
    SOURCE_PATH "${GENERATED}"
    OPTIONS "-DSEEKSERVE_SQLITE_OMIT=${OMIT}"
)
vcpkg_cmake_install()
file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/debug/include" "${CURRENT_PACKAGES_DIR}/debug/share")

file(WRITE "${CURRENT_PACKAGES_DIR}/share/unofficial-sqlite3/unofficial-sqlite3-config.cmake" [[
# Under the name of vcpkg's own port, which this one stands in for.
get_filename_component(_root "${CMAKE_CURRENT_LIST_DIR}/../.." ABSOLUTE)
if(NOT TARGET unofficial::sqlite3::sqlite3)
    add_library(unofficial::sqlite3::sqlite3 STATIC IMPORTED)
    set_target_properties(unofficial::sqlite3::sqlite3 PROPERTIES
        IMPORTED_LOCATION "${_root}/lib/libsqlite3.a"
        INTERFACE_INCLUDE_DIRECTORIES "${_root}/include")
endif()
]])
file(WRITE "${CURRENT_PACKAGES_DIR}/share/${PORT}/copyright"
    "SQLite is in the Public Domain.\nhttps://www.sqlite.org/copyright.html\n")
