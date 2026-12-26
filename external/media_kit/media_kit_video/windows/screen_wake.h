#pragma once

#include <Windows.h>

namespace media_kit_video {

// A dedicated request leaves other plugins' thread execution flags alone.
class ScreenWake {
 public:
  ScreenWake() = default;
  ScreenWake(const ScreenWake&) = delete;
  ScreenWake& operator=(const ScreenWake&) = delete;
  ~ScreenWake() { Set(false); }

  bool Set(bool enabled) {
    if (enabled == (handle_ != INVALID_HANDLE_VALUE)) return true;
    if (!enabled) {
      ::PowerClearRequest(handle_, PowerRequestDisplayRequired);
      ::PowerClearRequest(handle_, PowerRequestSystemRequired);
      ::CloseHandle(handle_);
      handle_ = INVALID_HANDLE_VALUE;
      return true;
    }
    wchar_t text[] = L"Video playback";
    REASON_CONTEXT reason{};
    reason.Version = POWER_REQUEST_CONTEXT_VERSION;
    reason.Flags = POWER_REQUEST_CONTEXT_SIMPLE_STRING;
    reason.Reason.SimpleReasonString = text;
    HANDLE handle = ::PowerCreateRequest(&reason);
    if (handle == INVALID_HANDLE_VALUE) return false;
    if (!::PowerSetRequest(handle, PowerRequestSystemRequired)) {
      ::CloseHandle(handle);
      return false;
    }
    if (!::PowerSetRequest(handle, PowerRequestDisplayRequired)) {
      ::PowerClearRequest(handle, PowerRequestSystemRequired);
      ::CloseHandle(handle);
      return false;
    }
    handle_ = handle;
    return true;
  }

 private:
  HANDLE handle_ = INVALID_HANDLE_VALUE;
};

}  // namespace media_kit_video
