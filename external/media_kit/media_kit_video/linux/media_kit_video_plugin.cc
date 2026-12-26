// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "include/media_kit_video/media_kit_video_plugin.h"

#ifndef MEDIA_KIT_LIBS_NOT_FOUND

#include <gtk/gtk.h>

#include "screen_wake.h"

#include "include/media_kit_video/utils.h"
#include "include/media_kit_video/video_output_manager.h"

#define MEDIA_KIT_VIDEO_PLUGIN(obj)                                     \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), media_kit_video_plugin_get_type(), \
                              MediaKitVideoPlugin))

struct _MediaKitVideoPlugin {
  GObject parent_instance;
  ScreenWake screen_wake;
  FlMethodChannel* channel;
  FlView* view;
  VideoOutputManager* video_output_manager;
};

G_DEFINE_TYPE(MediaKitVideoPlugin, media_kit_video_plugin, g_object_get_type())

namespace {
constexpr char kResizeTarget[] = "media-kit-resize-target";

struct ResizeTarget {
  GWeakRef plugin;
  gint64 handle;
};

struct PendingResize {
  GWeakRef output;
  gint64 id, width, height;
};

// The raster thread queues dimensions only. Build Flutter values on the
// platform thread, provided this exact output and its plugin still exist.
gboolean send_resize(gpointer data) {
  auto* pending = static_cast<PendingResize*>(data);
  g_autoptr(GObject) output = G_OBJECT(g_weak_ref_get(&pending->output));
  if (!output) return G_SOURCE_REMOVE;
  auto* target = static_cast<ResizeTarget*>(
      g_object_get_data(output, kResizeTarget));
  g_autoptr(GObject) owner = G_OBJECT(g_weak_ref_get(&target->plugin));
  if (!owner) return G_SOURCE_REMOVE;

  FlValue* rect = fl_value_new_map();
  fl_value_set_string_take(rect, "left", fl_value_new_int(0));
  fl_value_set_string_take(rect, "top", fl_value_new_int(0));
  fl_value_set_string_take(rect, "width", fl_value_new_int(pending->width));
  fl_value_set_string_take(rect, "height", fl_value_new_int(pending->height));
  g_autoptr(FlValue) result = fl_value_new_map();
  fl_value_set_string_take(result, "handle", fl_value_new_int(target->handle));
  fl_value_set_string_take(result, "id", fl_value_new_int(pending->id));
  fl_value_set_string_take(result, "rect", rect);
  fl_method_channel_invoke_method(MEDIA_KIT_VIDEO_PLUGIN(owner)->channel,
                                  "VideoOutput.Resize", result, nullptr,
                                  nullptr, nullptr);
  return G_SOURCE_REMOVE;
}

void queue_resize(gint64 id, gint64 width, gint64 height, gpointer output) {
  auto* pending = g_new0(PendingResize, 1);
  g_weak_ref_init(&pending->output, output);
  pending->id = id;
  pending->width = width;
  pending->height = height;
  g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, send_resize, pending, [](gpointer p) {
    auto* pending = static_cast<PendingResize*>(p);
    g_weak_ref_clear(&pending->output);
    g_free(pending);
  });
}
}  // namespace

static void media_kit_video_plugin_handle_method_call(
    MediaKitVideoPlugin* self,
    FlMethodCall* method_call) {
  g_autoptr(FlMethodResponse) response = NULL;
  const gchar* method = fl_method_call_get_name(method_call);
  if (g_strcmp0(method, "VideoOutputManager.SetKeepScreenOn") == 0) {
    FlValue* value = fl_method_call_get_args(method_call);
    if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "invalid-arguments", "Expected a boolean", nullptr));
    } else if (!self->screen_wake.Set(fl_value_get_bool(value))) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "no-display", "Idle inhibition unavailable", nullptr));
    } else {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else if (g_strcmp0(method, "VideoOutputManager.Create") == 0) {
    FlValue* arguments = fl_method_call_get_args(method_call);
    FlValue* handle = fl_value_lookup_string(arguments, "handle");
    FlValue* configuration = fl_value_lookup_string(arguments, "configuration");

    gint64 handle_value =
        g_ascii_strtoll(fl_value_get_string(handle), NULL, 10);
    VideoOutputConfiguration configuration_value = {};

    const gchar* configuration_width =
        fl_value_get_string(fl_value_lookup_string(configuration, "width"));
    const gchar* configuration_height =
        fl_value_get_string(fl_value_lookup_string(configuration, "height"));
    const bool configuration_enable_hardware_acceleration = fl_value_get_bool(
        fl_value_lookup_string(configuration, "enableHardwareAcceleration"));

    if (g_strcmp0(configuration_width, "null") != 0) {
      configuration_value.width =
          g_ascii_strtoll(configuration_width, NULL, 10);
    }
    if (g_strcmp0(configuration_height, "null") != 0) {
      configuration_value.height =
          g_ascii_strtoll(configuration_height, NULL, 10);
    }
    configuration_value.enable_hardware_acceleration =
        configuration_enable_hardware_acceleration;

    if (auto* output = video_output_manager_create(
            self->video_output_manager, handle_value, configuration_value)) {
      auto* target = g_new0(ResizeTarget, 1);
      target->handle = handle_value;
      g_weak_ref_init(&target->plugin, self);
      g_object_set_data_full(G_OBJECT(output), kResizeTarget, target,
                             [](gpointer p) {
                               auto* target = static_cast<ResizeTarget*>(p);
                               g_weak_ref_clear(&target->plugin);
                               g_free(target);
                             });
      video_output_set_texture_update_callback(output, queue_resize, output);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "VideoOutputManager.SetSize") == 0) {
    FlValue* arguments = fl_method_call_get_args(method_call);
    FlValue* handle = fl_value_lookup_string(arguments, "handle");
    FlValue* width = fl_value_lookup_string(arguments, "width");
    FlValue* height = fl_value_lookup_string(arguments, "height");
    gint64 handle_value =
        g_ascii_strtoll(fl_value_get_string(handle), NULL, 10);
    gint64 width_value = 0;
    gint64 height_value = 0;
    if (g_strcmp0(fl_value_get_string(width), "null") != 0) {
      width_value = g_ascii_strtoll(fl_value_get_string(width), NULL, 10);
    }
    if (g_strcmp0(fl_value_get_string(height), "null") != 0) {
      height_value = g_ascii_strtoll(fl_value_get_string(height), NULL, 10);
    }
    video_output_manager_set_size(self->video_output_manager, handle_value,
                                  width_value, height_value);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "VideoOutputManager.Dispose") == 0) {
    FlValue* arguments = fl_method_call_get_args(method_call);
    FlValue* handle = fl_value_lookup_string(arguments, "handle");
    gint64 handle_value =
        g_ascii_strtoll(fl_value_get_string(handle), NULL, 10);
    video_output_manager_dispose(self->video_output_manager, handle_value);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));

  } else if (g_strcmp0(method, "Utils.EnterNativeFullscreen") == 0) {
    utils_enter_native_fullscreen(
        gtk_widget_get_toplevel(GTK_WIDGET(self->view)));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "Utils.ExitNativeFullscreen") == 0) {
    utils_exit_native_fullscreen(
        gtk_widget_get_toplevel(GTK_WIDGET(self->view)));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, nullptr);
}

static void media_kit_video_plugin_dispose(GObject* object) {
  auto* self = MEDIA_KIT_VIDEO_PLUGIN(object);
  self->screen_wake.Set(false);
  g_clear_object(&self->video_output_manager);
  g_clear_object(&self->channel);
  G_OBJECT_CLASS(media_kit_video_plugin_parent_class)->dispose(object);
}

static void media_kit_video_plugin_class_init(MediaKitVideoPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = media_kit_video_plugin_dispose;
}

static void media_kit_video_plugin_init(MediaKitVideoPlugin* self) {
  self->channel = NULL;
  self->video_output_manager = NULL;
}

static void method_call_cb(FlMethodChannel* channel,
                           FlMethodCall* method_call,
                           gpointer user_data) {
  MediaKitVideoPlugin* plugin = MEDIA_KIT_VIDEO_PLUGIN(user_data);
  media_kit_video_plugin_handle_method_call(plugin, method_call);
}

static MediaKitVideoPlugin* media_kit_video_plugin_new(
    FlPluginRegistrar* registrar) {
  MediaKitVideoPlugin* self = MEDIA_KIT_VIDEO_PLUGIN(
      g_object_new(media_kit_video_plugin_get_type(), nullptr));
  g_autoptr(FlMethodCodec) codec =
      FL_METHOD_CODEC(fl_standard_method_codec_new());
  self->channel =
      fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar),
                            "com.alexmercerind/media_kit_video", codec);
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb, self,
                                            g_object_unref);
  FlTextureRegistrar* texture_registrar =
      fl_plugin_registrar_get_texture_registrar(registrar);
  FlView* view = fl_plugin_registrar_get_view(registrar);
  self->view = view;
  self->video_output_manager =
      video_output_manager_new(texture_registrar, view);
  return self;
}

void media_kit_video_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  media_kit_video_plugin_new(registrar);
}

#else

#include <iostream>

void media_kit_video_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  std::cout << "media_kit: WARNING: package:media_kit_libs_*** not found."
            << std::endl;
}

#endif
