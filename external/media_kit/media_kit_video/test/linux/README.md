# Linux renderer lifetime checks

Run `./test/linux/run.sh` from the video package with a C++17 compiler,
`pkg-config`, GLib and GIO development files, and a Flutter checkout that
includes `engine/src`. Set `FLUTTER_ROOT` when Flutter is outside `PATH`.

The host run passed **27 checks** on macOS with Flutter 3.38.9 and GLib
2.90.2. The tests use real GLib queues and reference counts.

- [Output ownership](output_test.cc) compiles the plugin and its manager with
  the SDK’s `FlValue` and method responses. It simulates the texture and
  messenger. Each of 100 cycles creates the same handle twice, resizes it,
  drains notifications and closes it twice. Live callback allocations fell
  from 200 to zero and live Flutter values fell from 2,000 to zero. Reusing
  a handle before idle dispatch now delivers only the replacement resize.
  The tests also cancel a pending source and release an engine mid-playback.
- [Renderer lifetime](render_test.cc) compiles the package’s `VideoOutput`
  with simulated texture registration, libmpv, GDK and EGL. The three
  failures cover context activation, registration and renderer creation.
  Each now returns texture and context counts to the starting values after
  fallback. Closing software output removes a pending frame. A burst of
  32 updates before the event loop runs schedules one render.

A [weak reference](https://docs.gtk.org/gobject/struct.WeakRef.html) ties
each resize to its output. [GLib source cleanup](https://docs.gtk.org/glib/func.idle_add_full.html)
releases the queued payload on completion or cancellation. These results
cover the counted objects and callbacks. They do not measure Linux process
memory, driver allocations, visible frames, playback latency or frame rate.
