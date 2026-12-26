# A private copy of the exact disk backend used by this build. Stop if
# upstream moves either site, instead of silently running a no-op test.
file(READ "${INPUT}" source)
function(replace_site site replacement)
    string(FIND "${source}" "${site}" first)
    string(FIND "${source}" "${site}" last REVERSE)
    if(first LESS 0 OR NOT first EQUAL last)
        message(FATAL_ERROR "Expected one site in ${INPUT} for ${site}")
    endif()
    string(REPLACE "${site}" "${replacement}" source "${source}")
    set(source "${source}" PARENT_SCOPE)
endfunction()

replace_site("int const ret = j->storage->write(m_settings, b" [=[int ret = -1;
        if (seekserve::test::PendingWrite::before_write(static_cast<int>(a.piece), a.offset)) {
            j->error.ec = boost::system::errc::make_error_code(boost::system::errc::no_space_on_device);
            j->error.operation = operation_t::file_write;
        } else ret = j->storage->write(m_settings, b]=])
set(release [=[m_job_pool.allocate_job<aux::job::release_files>(
			{}, m_torrents.find(storage), std::move(handler));

		add_fence_job(j);]=])
replace_site("${release}" "${release}\n\t\tseekserve::test::PendingWrite::flush_queued();")
file(WRITE "${OUTPUT}" "#include \"pending_write.hpp\"\n${source}")
