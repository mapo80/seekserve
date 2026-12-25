cmake_minimum_required(VERSION 3.21)
project(seekserve-sqlite C)

add_library(sqlite3 STATIC sqlite3.c)
target_compile_definitions(sqlite3 PRIVATE
    SQLITE_THREADSAFE=1
    SQLITE_DQS=0
    SQLITE_DEFAULT_MEMSTATUS=0
    SQLITE_MAX_EXPR_DEPTH=0
    SQLITE_USE_ALLOCA
    SQLITE_LIKE_DOESNT_MATCH_BLOBS
    SQLITE_TEMP_STORE=3)
# With the same exclusions the parser was generated with.
target_compile_options(sqlite3 PRIVATE
    ${SEEKSERVE_SQLITE_OMIT}
    -Oz -fPIC -fvisibility=hidden -ffunction-sections -fdata-sections
    -fno-unwind-tables -fno-asynchronous-unwind-tables
    "-ffile-prefix-map=${CMAKE_SOURCE_DIR}=sqlite"
    # An exclusion that leaves a function without its body.
    -Werror=undefined-internal)
if(ANDROID)
    target_compile_options(sqlite3 PRIVATE -flto)
endif()

install(TARGETS sqlite3 ARCHIVE DESTINATION lib)
install(FILES sqlite3.h DESTINATION include)
