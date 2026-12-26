#pragma once

// Exit status of the private C API test reader.
enum class ResumeCheck {
    locks_held = 0,
    error,
    missing,
    all_files,
    first_file_only,
    other_files,
};
