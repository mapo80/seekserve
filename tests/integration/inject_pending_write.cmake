# A private copy of the exact disk backend used by this build. Stop if
# upstream moves the write site, instead of silently running a no-op test.
file(READ "${INPUT}" source)
set(site "int const ret = j->storage->write(m_settings, b")
string(FIND "${source}" "${site}" first)
string(FIND "${source}" "${site}" last REVERSE)
if(first LESS 0 OR NOT first EQUAL last)
    message(FATAL_ERROR "Expected one mmap write site in ${INPUT}")
endif()
string(REPLACE "${site}"
    "seekserve::test::PendingWrite::before_write(static_cast<int>(a.piece), a.offset);\n\t\t${site}"
    source "${source}")
file(WRITE "${OUTPUT}" "#include \"pending_write.hpp\"\n${source}")
