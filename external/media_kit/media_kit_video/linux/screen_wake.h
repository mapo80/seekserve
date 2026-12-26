#pragma once

#include <gtk/gtk.h>

// Zero-initialized as part of the plugin's GObject. Keep a weak pointer
// so a closing application never stays alive for the player's sake.
struct ScreenWake {
  gpointer application;
  guint cookie;

  bool Set(bool enabled) {
    if (!enabled) {
      if (application != nullptr) {
        gtk_application_uninhibit(GTK_APPLICATION(application), cookie);
        g_object_remove_weak_pointer(G_OBJECT(application), &application);
        application = nullptr;
      }
      cookie = 0;
      return true;
    }
    if (application != nullptr) return true;
    auto* app = g_application_get_default();
    if (!GTK_IS_APPLICATION(app)) return false;
    cookie = gtk_application_inhibit(GTK_APPLICATION(app), nullptr,
                                     GTK_APPLICATION_INHIBIT_IDLE,
                                     "Video playback");
    if (cookie == 0) return false;
    application = app;
    g_object_add_weak_pointer(G_OBJECT(app), &application);
    return true;
  }
};
