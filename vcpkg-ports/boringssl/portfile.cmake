# The TLS of every build without WebTorrent. OpenSSL 3, with everything it lets
# out left out, weighs 1.2 MB more in the Android library.
vcpkg_check_linkage(ONLY_STATIC_LIBRARY)

vcpkg_from_github(
    OUT_SOURCE_PATH SOURCE_PATH
    REPO google/boringssl
    REF "${VERSION}"
    SHA512 e4e32e73e860e122cd7d6436cac4b15b5817d0e1cb7c253609ab7fbb32479ba53ea83eb2f4134500ec491249b32efbc0a1de9f18484374096425c9742f5d770b
)

set(FOR_SIZE "-ffunction-sections -fdata-sections -fno-unwind-tables -fno-asynchronous-unwind-tables")
# No path of the machine that built it in the library.
string(APPEND FOR_SIZE " -ffile-prefix-map=${SOURCE_PATH}=boringssl")
if(VCPKG_TARGET_IS_ANDROID)
    string(APPEND FOR_SIZE " -flto")
endif()

vcpkg_cmake_configure(
    SOURCE_PATH "${SOURCE_PATH}"
    OPTIONS
        # Smaller tables for the curves, a little slower: a tracker's
        # handshake every half an hour does not notice.
        -DOPENSSL_SMALL=1
        -DBUILD_TESTING=OFF
        # Its bssl program is not built, but iOS wants a place for it.
        -DCMAKE_MACOSX_BUNDLE=OFF
        "-DCMAKE_C_FLAGS=${FOR_SIZE}"
        "-DCMAKE_CXX_FLAGS=${FOR_SIZE} -fno-exceptions -fno-rtti"
        "-DCMAKE_C_FLAGS_RELEASE=-Oz -DNDEBUG"
        "-DCMAKE_CXX_FLAGS_RELEASE=-Oz -DNDEBUG"
)
vcpkg_cmake_build(TARGET ssl)

foreach(type IN ITEMS rel dbg)
    set(built "${CURRENT_BUILDTREES_DIR}/${TARGET_TRIPLET}-${type}")
    set(to "${CURRENT_PACKAGES_DIR}/lib")
    if(type STREQUAL "dbg")
        set(to "${CURRENT_PACKAGES_DIR}/debug/lib")
    endif()
    if(EXISTS "${built}/libssl.a")
        file(INSTALL "${built}/libssl.a" "${built}/libcrypto.a" DESTINATION "${to}")
    endif()
endforeach()
file(INSTALL "${SOURCE_PATH}/include/openssl" DESTINATION "${CURRENT_PACKAGES_DIR}/include")

vcpkg_install_copyright(FILE_LIST "${SOURCE_PATH}/LICENSE")
