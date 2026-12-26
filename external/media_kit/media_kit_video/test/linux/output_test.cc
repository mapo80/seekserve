// Use the SDK's real FlValue and method responses. Count their allocations
// separately from plugin callback contexts. GLib itself remains unmodified.
#include <gio/gio.h>
#include <cstdio>
#include <set>
#include <vector>

static std::set<void*> values, contexts;
static void* track(std::set<void*>& active, gsize n) {
  void* p = g_malloc0(n);
  active.insert(p);
  return p;
}
static void release(void* p) {
  values.erase(p);
  contexts.erase(p);
  g_free(p);
}

#define g_malloc0(n) track(values, (n))
#define g_free release
#include "flutter/shell/platform/linux/fl_value.cc"
#include "flutter/shell/platform/linux/fl_method_response.cc"
#undef g_malloc0

// Stand-ins for the host, embedder and texture. The real plugin, manager,
// GObject reference counts and GLib idle queue run on this process.
using FlTextureRegistrar = GObject;
using FlMethodChannel = GObject;
using FlMethodCodec = GObject;
G_DEFINE_AUTOPTR_CLEANUP_FUNC(FlMethodCodec, g_object_unref)
using FlPluginRegistrar = GObject;
using FlView = GObject;
using GtkWidget = GObject;
using GdkGLContext = GObject;
using EGLDisplay = void*;
using EGLSurface = void*;
using EGLContext = void*;
struct mpv_render_context;
struct FlMethodCall { const char* name; FlValue* args; };
#define GTK_IS_APPLICATION G_IS_APPLICATION
#define GTK_APPLICATION G_APPLICATION
#define GTK_APPLICATION_INHIBIT_IDLE 1
#define GTK_WIDGET(x) (x)
#define FL_METHOD_CODEC(x) (x)
static guint gtk_application_inhibit(GApplication*, void*, int, const char*) { return 1; }
static void gtk_application_uninhibit(GApplication*, guint) {}
static GtkWidget* gtk_widget_get_toplevel(GtkWidget* view) { return view; }
void utils_enter_native_fullscreen(GtkWidget*) {}
void utils_exit_native_fullscreen(GtkWidget*) {}
static GObject* object() { return G_OBJECT(g_object_new(G_TYPE_OBJECT, nullptr)); }
static GObject* fl_standard_method_codec_new() { return object(); }
static FlMethodChannel* fl_method_channel_new(void*, const char*, FlMethodCodec*) { return object(); }
static GObject* fl_plugin_registrar_get_messenger(FlPluginRegistrar* r) { return r; }
static GObject* fl_plugin_registrar_get_texture_registrar(FlPluginRegistrar* r) { return r; }
static GObject* fl_plugin_registrar_get_view(FlPluginRegistrar* r) { return r; }
static void fl_method_channel_set_method_call_handler(FlMethodChannel*, void (*)(FlMethodChannel*, FlMethodCall*, gpointer), gpointer, GDestroyNotify) {}
static const char* fl_method_call_get_name(FlMethodCall* call) { return call->name; }
static FlValue* fl_method_call_get_args(FlMethodCall* call) { return call->args; }
static void fl_method_call_respond(FlMethodCall*, FlMethodResponse* r, void*) {
  g_assert_true(FL_IS_METHOD_SUCCESS_RESPONSE(r));
}
static std::vector<gint64> notifications;
static void fl_method_channel_invoke_method(FlMethodChannel* channel, const char* name,
                                           FlValue* args, void*, void*, void*) {
  g_assert_true(G_IS_OBJECT(channel));
  g_assert_cmpstr(name, ==, "VideoOutput.Resize");
  g_assert_cmpint(fl_value_get_int(fl_value_lookup_string(args, "handle")), ==, 17);
  FlValue* rect = fl_value_lookup_string(args, "rect");
  g_assert_cmpint(fl_value_get_int(fl_value_lookup_string(rect, "width")), ==, 640);
  notifications.push_back(fl_value_get_int(fl_value_lookup_string(args, "id")));
}

#undef g_new0
#define g_new0(T, n) static_cast<T*>(track(contexts, sizeof(T) * (n)))
#include "video_output_manager.cc"
#include "media_kit_video_plugin.cc"
#undef g_new0
#undef g_free

struct _VideoOutput { GObject parent; };
G_DEFINE_TYPE(VideoOutput, video_output, G_TYPE_OBJECT)
static int created, destroyed;
static void video_output_init(VideoOutput*) { ++created; }
static void video_output_class_init(VideoOutputClass*) {}
VideoOutput* video_output_new(FlTextureRegistrar*, FlView*, gint64, VideoOutputConfiguration) {
  auto* output = VIDEO_OUTPUT(g_object_new(video_output_get_type(), nullptr));
  g_object_weak_ref(G_OBJECT(output), [](gpointer, GObject*) { ++destroyed; }, nullptr);
  return output;
}
void video_output_set_texture_update_callback(VideoOutput*, TextureUpdateCallback cb, gpointer ctx) {
  cb(created, 640, 360, ctx);
}
void video_output_set_size(VideoOutput*, gint64, gint64) {}

static void send(MediaKitVideoPlugin* plugin, const char* name) {
  g_autoptr(FlValue) args = fl_value_new_map();
  auto* config = fl_value_new_map();
  fl_value_set_string_take(config, "width", fl_value_new_string("640"));
  fl_value_set_string_take(config, "height", fl_value_new_string("360"));
  fl_value_set_string_take(config, "enableHardwareAcceleration", fl_value_new_bool(false));
  fl_value_set_string_take(args, "configuration", config);
  fl_value_set_string_take(args, "handle", fl_value_new_string("17"));
  fl_value_set_string_take(args, "width", fl_value_new_string("640"));
  fl_value_set_string_take(args, "height", fl_value_new_string("360"));
  FlMethodCall call{name, args};
  media_kit_video_plugin_handle_method_call(plugin, &call);
}
static void drain() { while (g_main_context_iteration(nullptr, FALSE)) {} }
static int failed;
static void check(const char* label, size_t actual, size_t expected) {
  printf("%s %s (%zu, expected %zu)\n", actual == expected ? "PASS" : "FAIL", label, actual, expected);
  failed += actual != expected;
}
int main() {
  auto* p = media_kit_video_plugin_new(nullptr);
  constexpr int cycles = 100;
  for (int i = 0; i < cycles; ++i) {
    send(p, "VideoOutputManager.Create");
    send(p, "VideoOutputManager.Create");
    send(p, "VideoOutputManager.SetSize");
    drain();
    send(p, "VideoOutputManager.Dispose");
    send(p, "VideoOutputManager.Dispose");
  }
  check("one texture per concurrent handle", created, cycles);
  check("one resize per active texture", notifications.size(), cycles);
  check("each texture closes once", destroyed, cycles);
  check("callback contexts left after close", contexts.size(), 0);
  check("Flutter values left after close", values.size(), 0);

  notifications.clear();
  send(p, "VideoOutputManager.Create");
  send(p, "VideoOutputManager.Dispose");
  send(p, "VideoOutputManager.Create");
  drain();
  check("stale resize after handle reuse", notifications.size(), 1);
  check("replacement texture is visible", notifications.empty() ? 0 : notifications.back(), created);
  send(p, "VideoOutputManager.Dispose");

  notifications.clear();
  send(p, "VideoOutputManager.Create");
  GSource* source = nullptr;
  for (void* data : contexts) {
    source = g_main_context_find_source_by_user_data(nullptr, data);
    if (source) break;
  }
  g_assert_nonnull(source);
  g_source_destroy(source);
  send(p, "VideoOutputManager.Dispose");
  drain();
  check("cancelled idle sends no resize", notifications.size(), 0);
  check("callback contexts left after cancellation", contexts.size(), 0);
  check("Flutter values left after cancellation", values.size(), 0);

  send(p, "VideoOutputManager.Create");
  GObject* channel = G_OBJECT(p->channel);
  GObject* manager = G_OBJECT(p->video_output_manager);
  g_object_add_weak_pointer(channel, reinterpret_cast<gpointer*>(&channel));
  g_object_add_weak_pointer(manager, reinterpret_cast<gpointer*>(&manager));
  g_object_unref(p);
  drain();
  check("engine detach releases the output", destroyed, created);
  check("no resize after engine detach", notifications.size(), 0);
  check("retained channel", channel != nullptr, 0);
  check("retained output manager", manager != nullptr, 0);
  check("callback contexts left after detach", contexts.size(), 0);
  check("Flutter values left after detach", values.size(), 0);
  return failed ? 1 : 0;
}
