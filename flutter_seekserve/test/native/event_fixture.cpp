// A small C ABI fixture for the real Dart FFI client. Every event gets a
// separate new[] buffer, matching seekserve-capi/src/seekserve_c.cpp.
#include "../../native_header/seekserve_c.h"

#include <algorithm>
#include <cstring>
#include <thread>

struct SeekServeEngine {
    ss_event_callback_t callback = nullptr;
    void* data = nullptr;
};

namespace {
int allocated = 0;
int released = 0;
int engines = 0;
int attached_at_destroy = 0;
bool fail_registration = false;

char* copy(const char* text) {
    auto* out = new char[std::strlen(text) + 1];
    ++allocated;
    return std::strcpy(out, text);
}
} // namespace

extern "C" int fixture_allocated() { return allocated; }
extern "C" int fixture_released() { return released; }
extern "C" int fixture_engines() { return engines; }
extern "C" int fixture_attached_at_destroy() { return attached_at_destroy; }
extern "C" void fixture_fail_registration() { fail_registration = true; }

SeekServeEngine* ss_engine_create(const char*) {
    ++engines;
    return new SeekServeEngine;
}

void ss_engine_destroy(SeekServeEngine* engine) {
    if (engine->callback) ++attached_at_destroy;
    --engines;
    delete engine;
}

ss_error_t ss_set_event_callback(SeekServeEngine* engine, ss_event_callback_t cb, void* data) {
    if (cb && fail_registration) {
        fail_registration = false;
        return SS_ERR_IO;
    }
    engine->callback = cb;
    engine->data = data;
    return SS_OK;
}

void ss_free_string(char* value) {
    if (value) ++released;
    delete[] value;
}

ss_error_t ss_add_torrent(SeekServeEngine*, const char* id, char* out, int32_t size) {
    if (!out || size <= 0) return SS_ERR_INVALID_ARG;
    auto length = std::min<std::size_t>(std::strlen(id), size - 1);
    std::memcpy(out, id, length);
    out[length] = 0;
    return SS_OK;
}

// Called with a test payload instead of an ID. Join the worker before
// returning so the event is already queued but Dart cannot have handled it.
ss_error_t ss_pause_torrent(SeekServeEngine* engine, const char* text) {
    std::thread([=] {
        auto* payload = copy(std::strcmp(text, "bad-utf8") == 0 ? "\xff" : text);
        engine->callback(payload, engine->data);
    }).join();
    return SS_OK;
}

ss_error_t ss_list_torrents(SeekServeEngine*, char** out) {
    *out = copy("{");
    return SS_OK;
}
