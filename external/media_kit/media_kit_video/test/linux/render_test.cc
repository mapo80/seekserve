// Simulate the texture registrar, EGL and libmpv. Run the package's real
// VideoOutput, disposal path and GLib loop without a window or a decoder.
#include <glib-object.h>
#include <cstdio>
#include <cstring>
#include <set>

using FlTextureRegistrar = GObject;
using FlView = GObject;
using GdkGLContext = GObject;
using GdkDisplay = GObject;
using EGLDisplay = void*;
using EGLSurface = void*;
using EGLContext = void*;
using EGLConfig = void*;
using EGLint = int;
constexpr void* EGL_NO_SURFACE = nullptr;
constexpr void* EGL_NO_CONTEXT = nullptr;
constexpr void* EGL_NO_DISPLAY = nullptr;
enum { EGL_NONE, EGL_DRAW, EGL_READ, EGL_OPENGL_ES_API, EGL_CONFIG_ID, EGL_CONTEXT_CLIENT_VERSION };
enum Fault { none, makeCurrent, registration, renderer };
static Fault fault;
static int host, gpu, contexts, renders, frames;
static EGLContext current = &host;
static EGLContext eglGetCurrentContext() { return current; }
static EGLDisplay eglGetCurrentDisplay() { return &host; }
static EGLSurface eglGetCurrentSurface(int) { return &host; }
static void eglBindAPI(int) {}
static bool eglQueryContext(EGLDisplay, EGLContext, int, int*) { return true; }
static bool eglChooseConfig(EGLDisplay, int*, EGLConfig* config, int, int* count) {
  *config = &host;
  *count = 1;
  return true;
}
static EGLContext eglCreateContext(EGLDisplay, EGLConfig, EGLContext, int*) {
  ++contexts;
  return &gpu;
}
static bool eglMakeCurrent(EGLDisplay, EGLSurface, EGLSurface, EGLContext context) {
  if (fault == makeCurrent && context == &gpu) return false;
  current = context;
  return true;
}
static void eglDestroyContext(EGLDisplay, EGLContext) { --contexts; }
static void* eglGetProcAddress(const char*) { return nullptr; }
static unsigned eglGetError() { return 0; }
static GdkDisplay* gdk_display_get_default() { return nullptr; }
static bool GDK_IS_X11_DISPLAY(GdkDisplay*) { return false; }
static bool GDK_IS_WAYLAND_DISPLAY(GdkDisplay*) { return false; }
static void* gdk_wayland_display_get_wl_display(GdkDisplay*) { return nullptr; }
static void* gdk_x11_display_get_xdisplay(GdkDisplay*) { return nullptr; }
#define gdk_threads_add_idle g_idle_add
#define gdk_threads_add_idle_full g_idle_add_full

#define MPV_RENDER_API_TYPE_SW "sw"
#define MPV_RENDER_API_TYPE_OPENGL "opengl"
enum { MPV_RENDER_PARAM_INVALID, MPV_RENDER_PARAM_API_TYPE,
       MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, MPV_RENDER_PARAM_WL_DISPLAY,
       MPV_RENDER_PARAM_X11_DISPLAY, MPV_RENDER_PARAM_SW_SIZE,
       MPV_RENDER_PARAM_SW_FORMAT, MPV_RENDER_PARAM_SW_STRIDE,
       MPV_RENDER_PARAM_SW_POINTER, MPV_FORMAT_NODE, MPV_FORMAT_NODE_MAP, MPV_FORMAT_INT64 };
struct mpv_handle;
struct mpv_node;
struct mpv_node_list { int num; char** keys; mpv_node* values; };
struct mpv_node { int format; struct { mpv_node_list* list; int64_t int64; } u; };
struct mpv_render_context { void (*callback)(void*); void* data; };
struct mpv_render_param { int type; void* data; };
struct mpv_opengl_init_params { void* (*get)(void*, const char*); void* data; };
static void mpv_set_option_string(mpv_handle*, const char*, const char*) {}
static void mpv_get_property(mpv_handle*, const char*, int, mpv_node* node) { node->format = 0; }
static void mpv_free_node_contents(mpv_node*) {}
static int mpv_render_context_create(mpv_render_context** result, mpv_handle*, mpv_render_param* params) {
  if (fault == renderer && !strcmp(static_cast<const char*>(params->data), "opengl")) return -1;
  *result = new mpv_render_context{};
  return 0;
}
static void mpv_render_context_set_update_callback(mpv_render_context* ctx, void (*cb)(void*), void* data) {
  ctx->callback = cb;
  ctx->data = data;
}
static void mpv_render_context_free(mpv_render_context* ctx) { delete ctx; }
static void mpv_render_context_render(mpv_render_context*, mpv_render_param*) { ++renders; }

#define TEXTURE_SW_H_
#define TEXTURE_GL_H_
#define FL_TEXTURE(texture) (texture)
constexpr int SW_RENDERING_PIXEL_BUFFER_SIZE = 4;
constexpr int SW_RENDERING_MAX_WIDTH = 1920;
constexpr int SW_RENDERING_MAX_HEIGHT = 1080;
using TextureSW = GObject;
using TextureGL = GObject;
static std::set<GObject*> registered;
static int textures;
static GObject* texture(gpointer) {
  auto* t = G_OBJECT(g_object_new(G_TYPE_OBJECT, nullptr));
  ++textures;
  g_object_weak_ref(t, [](gpointer, GObject*) { --textures; }, nullptr);
  return t;
}
#define texture_sw_new texture
#define texture_gl_new texture
static bool fl_texture_registrar_register_texture(FlTextureRegistrar*, GObject* t) {
  if (fault == registration && current == &gpu) return false;
  registered.insert(t);
  return true;
}
static void fl_texture_registrar_unregister_texture(FlTextureRegistrar*, GObject* t) {
  g_assert_true(registered.erase(t) == 1);
}
static void fl_texture_registrar_mark_texture_frame_available(FlTextureRegistrar*, GObject* t) {
  g_assert_true(registered.count(t));
  ++frames;
}
#include "video_output.cc"

static int failed;
static void check(const char* label, bool ok) {
  printf("%s %s\n", ok ? "PASS" : "FAIL", label);
  failed += !ok;
}
static void drain() { while (g_main_context_iteration(nullptr, FALSE)) {} }
static VideoOutput* start(bool hardware) {
  return video_output_new(nullptr, nullptr, 17, VideoOutputConfiguration(640, 360, hardware));
}
static void tick(VideoOutput* output) {
  auto* ctx = output->render_context;
  ctx->callback(ctx->data);
}
int main() {
  auto* sw = start(false);
  tick(sw);
  drain();
  check("software frame delivered", renders == 1 && frames == 1);
  for (int i = 0; i < 32; ++i) tick(sw);
  drain();
  check("one software render for 32 pending notifications", renders == 2 && frames == 2);
  const int delivered = frames;
  tick(sw);
  gpointer old = sw;
  g_object_unref(sw);
  // A raw pointer left in the queue would refer to a destroyed VideoOutput.
  GSource* stale = g_main_context_find_source_by_user_data(nullptr, old);
  check("queued frame does not borrow a destroyed output", stale == nullptr);
  if (stale) g_source_destroy(stale);
  drain();
  check("closed output renders no frame", renders == delivered && frames == delivered && textures == 0);

  auto* hw = start(true);
  tick(hw);
  g_object_unref(hw);
  check("hardware output releases its texture and context",
        frames == delivered + 1 && registered.empty() && textures == 0 && contexts == 0 && current == &host);

  for (auto error : {makeCurrent, registration, renderer}) {
    fault = error;
    const auto previous = registered.size();
    const int old_textures = textures, old_contexts = contexts;
    auto* out = start(true);
    check("software fallback active", out->texture_sw && current == &host);
    tick(out);
    drain();
    g_object_unref(out);
    check(error == makeCurrent ? "EGL activation failure releases context" :
          error == registration ? "registration failure releases texture and context" :
                                  "renderer failure unregisters texture and releases context",
          contexts == old_contexts && textures == old_textures && registered.size() == previous);
  }
  return failed ? 1 : 0;
}
