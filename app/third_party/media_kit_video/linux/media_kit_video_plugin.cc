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

#include <vector>

#include "include/media_kit_video/present_hooks.h"
#include "include/media_kit_video/utils.h"
#include "include/media_kit_video/video_output_manager.h"
#include "include/media_kit_video/video_window.h"

#define MEDIA_KIT_VIDEO_PLUGIN(obj)                                     \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), media_kit_video_plugin_get_type(), \
                              MediaKitVideoPlugin))

struct _MediaKitVideoPlugin {
  GObject parent_instance;
  FlMethodChannel* channel;
  FlView* view;
  VideoOutputManager* video_output_manager;
};

G_DEFINE_TYPE(MediaKitVideoPlugin, media_kit_video_plugin, g_object_get_type())

static void media_kit_video_plugin_handle_method_call(
    MediaKitVideoPlugin* self,
    FlMethodCall* method_call) {
  g_autoptr(FlMethodResponse) response = NULL;
  const gchar* method = fl_method_call_get_name(method_call);
  if (g_strcmp0(method, "VideoOutputManager.Create") == 0) {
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

    typedef struct _VideoOutputTextureUpdateCallbackData {
      FlMethodChannel* channel;
      gint64 handle;
    } VideoOutputTextureUpdateCallbackData;
    // TODO(@alexmercerind): Fix memory leak.
    VideoOutputTextureUpdateCallbackData* data =
        g_new0(VideoOutputTextureUpdateCallbackData, 1);
    data->channel = self->channel;
    data->handle = handle_value;
    video_output_manager_create(
        self->video_output_manager, handle_value, configuration_value,
        [](gint64 id, gint64 width, gint64 height, gpointer context) {
          auto data = (VideoOutputTextureUpdateCallbackData*)context;
          FlMethodChannel* channel = data->channel;
          gint64 handle = data->handle;
          FlValue* rect = fl_value_new_map();
          fl_value_set_string_take(rect, "left", fl_value_new_int(0));
          fl_value_set_string_take(rect, "top", fl_value_new_int(0));
          fl_value_set_string_take(rect, "width", fl_value_new_int(width));
          fl_value_set_string_take(rect, "height", fl_value_new_int(height));
          FlValue* result = fl_value_new_map();
          fl_value_set_string_take(result, "handle", fl_value_new_int(handle));
          fl_value_set_string_take(result, "id", fl_value_new_int(id));
          fl_value_set_string_take(result, "rect", rect);
          
          typedef struct {
            FlMethodChannel* channel;
            FlValue* result;
          } IdleCallbackData;
          
          IdleCallbackData* idle_data = g_new0(IdleCallbackData, 1);
          idle_data->channel = channel;
          idle_data->result = result;

          // `fl_method_channel_invoke_method` should be called from PlatformThread.
          g_idle_add([](gpointer user_data) -> gboolean {
            IdleCallbackData* idle_data = (IdleCallbackData*)user_data;
            fl_method_channel_invoke_method(idle_data->channel, "VideoOutput.Resize", 
                                          idle_data->result, NULL, NULL, NULL);
            g_free(idle_data);
            return G_SOURCE_REMOVE;
          }, idle_data);
        },
        data);
    FlValue* result = fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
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
    FlValue* result = fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(method, "VideoOutputManager.Dispose") == 0) {
    FlValue* arguments = fl_method_call_get_args(method_call);
    FlValue* handle = fl_value_lookup_string(arguments, "handle");
    gint64 handle_value =
        g_ascii_strtoll(fl_value_get_string(handle), NULL, 10);
    video_output_manager_dispose(self->video_output_manager, handle_value);
    FlValue* result = fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));

  } else if (g_strcmp0(method, "VideoOutputManager.GetRenderInfo") == 0) {
    // W@tch: H/W-vs-S/W render path for the playback-stats report.
    FlValue* arguments = fl_method_call_get_args(method_call);
    FlValue* handle = fl_value_lookup_string(arguments, "handle");
    gint64 handle_value =
        g_ascii_strtoll(fl_value_get_string(handle), NULL, 10);
    gboolean hardware = FALSE;
    VideoOutputRenderStats st = {};
    FlValue* result = fl_value_new_map();
    if (video_output_manager_get_render_info(self->video_output_manager,
                                             handle_value, &hardware, &st)) {
      fl_value_set_string_take(result, "hardware", fl_value_new_bool(hardware));
      // Monotonic counters + host facts; the Dart side turns two snapshots
      // into rates for the playback-stats report.
      fl_value_set_string_take(result, "update_count",
                               fl_value_new_int(st.update_count));
      fl_value_set_string_take(result, "populate_count",
                               fl_value_new_int(st.populate_count));
      fl_value_set_string_take(result, "render_us_total",
                               fl_value_new_int(st.render_us_total));
      fl_value_set_string_take(result, "render_us_max",
                               fl_value_new_int(st.render_us_max));
      fl_value_set_string_take(result, "populate_us_total",
                               fl_value_new_int(st.populate_us_total));
      fl_value_set_string_take(result, "populate_us_max",
                               fl_value_new_int(st.populate_us_max));
      fl_value_set_string_take(result, "gtk_tick_count",
                               fl_value_new_int(st.gtk_tick_count));
      fl_value_set_string_take(result, "gtk_draw_count",
                               fl_value_new_int(st.gtk_draw_count));
      fl_value_set_string_take(result, "gtk_paint_count",
                               fl_value_new_int(st.gtk_paint_count));
      fl_value_set_string_take(result, "gtk_paint_us_total",
                               fl_value_new_int(st.gtk_paint_us_total));
      fl_value_set_string_take(result, "gtk_paint_us_max",
                               fl_value_new_int(st.gtk_paint_us_max));
      fl_value_set_string_take(result, "gtk_pre_us_total",
                               fl_value_new_int(st.gtk_pre_us_total));
      fl_value_set_string_take(result, "gtk_draw_us_total",
                               fl_value_new_int(st.gtk_draw_us_total));
      fl_value_set_string_take(result, "gtk_post_us_total",
                               fl_value_new_int(st.gtk_post_us_total));
      fl_value_set_string_take(result, "hold_1", fl_value_new_int(st.hold[0]));
      fl_value_set_string_take(result, "hold_2", fl_value_new_int(st.hold[1]));
      fl_value_set_string_take(result, "hold_3", fl_value_new_int(st.hold[2]));
      fl_value_set_string_take(result, "hold_4plus",
                               fl_value_new_int(st.hold[3]));
      fl_value_set_string_take(result, "hold_gaps",
                               fl_value_new_int(st.hold_gaps));
      fl_value_set_string_take(result, "hold_max_us",
                               fl_value_new_int(st.hold_max_us));
      fl_value_set_string_take(result, "hold_slow_paint",
                               fl_value_new_int(st.hold_slow_paint));
      fl_value_set_string_take(result, "lat_count",
                               fl_value_new_int(st.lat_count));
      fl_value_set_string_take(result, "lat_us_total",
                               fl_value_new_int(st.lat_us_total));
      fl_value_set_string_take(result, "lat_us_max",
                               fl_value_new_int(st.lat_us_max));
      fl_value_set_string_take(result, "lat_over4",
                               fl_value_new_int(st.lat_over4));
      fl_value_set_string_take(result, "frame_end_count",
                               fl_value_new_int(st.frame_end_count));
      fl_value_set_string_take(result, "frame_upload_count",
                               fl_value_new_int(st.frame_upload_count));
      fl_value_set_string_take(result, "pace_ticks",
                               fl_value_new_int(st.pace_ticks));
      fl_value_set_string_take(result, "pace_active",
                               fl_value_new_bool(st.pace_active));
      fl_value_set_string_take(result, "pace_shown",
                               fl_value_new_int(st.pace_shown));
      fl_value_set_string_take(result, "pace_held_back",
                               fl_value_new_int(st.pace_held_back));
      fl_value_set_string_take(result, "pace_late",
                               fl_value_new_int(st.pace_late));
      fl_value_set_string_take(result, "pace_skipped",
                               fl_value_new_int(st.pace_skipped));
      fl_value_set_string_take(result, "pace_ready_early",
                               fl_value_new_int(st.pace_ready_early));
      fl_value_set_string_take(result, "pace_ready_just",
                               fl_value_new_int(st.pace_ready_just));
      fl_value_set_string_take(result, "pace_ready_late",
                               fl_value_new_int(st.pace_ready_late));
      fl_value_set_string_take(result, "pace_double_due",
                               fl_value_new_int(st.pace_double_due));
      fl_value_set_string_take(result, "pace_overwritten",
                               fl_value_new_int(st.pace_overwritten));
      fl_value_set_string_take(result, "pace_held_ticks",
                               fl_value_new_int(st.pace_held_ticks));
      fl_value_set_string_take(result, "pace_skip_repeats",
                               fl_value_new_bool(st.pace_skip_repeats));
      fl_value_set_string_take(result, "pace_deferred",
                               fl_value_new_int(st.pace_deferred));
      fl_value_set_string_take(result, "pace_not_drawn",
                               fl_value_new_int(st.pace_not_drawn));
      fl_value_set_string_take(result, "pace_ui_only",
                               fl_value_new_int(st.pace_ui_only));
      fl_value_set_string_take(result, "pace_older_first",
                               fl_value_new_bool(st.pace_older_first));
      fl_value_set_string_take(result, "bypass_compositor",
                               fl_value_new_int(st.bypass_compositor));
      fl_value_set_string_take(result, "frame_sync_auto",
                               fl_value_new_int(st.frame_sync_auto));
      // The embedder's X11 present copies (see present_hooks.h).
      PresentHookStats ph = {};
      present_hooks_get_stats(&ph);
      fl_value_set_string_take(result, "present_hooks",
                               fl_value_new_bool(ph.installed));
      fl_value_set_string_take(result, "present_downscale",
                               fl_value_new_int(ph.downscale));
      fl_value_set_string_take(result, "present_opaque",
                               fl_value_new_bool(ph.opaque));
      fl_value_set_string_take(result, "present_readback_count",
                               fl_value_new_int(ph.readback_count));
      fl_value_set_string_take(result, "present_wait_us_total",
                               fl_value_new_int(ph.wait_us_total));
      fl_value_set_string_take(result, "present_copy_us_total",
                               fl_value_new_int(ph.copy_us_total));
      fl_value_set_string_take(result, "present_upload_count",
                               fl_value_new_int(ph.upload_count));
      fl_value_set_string_take(result, "present_upload_us_total",
                               fl_value_new_int(ph.upload_us_total));
      fl_value_set_string_take(result, "present_scaled_count",
                               fl_value_new_int(ph.scaled_count));
      fl_value_set_string_take(result, "present_opaque_count",
                               fl_value_new_int(ph.opaque_count));
      fl_value_set_string_take(result, "present_frame_width",
                               fl_value_new_int(ph.frame_width));
      fl_value_set_string_take(result, "present_frame_height",
                               fl_value_new_int(ph.frame_height));
      fl_value_set_string_take(result, "present_copy_width",
                               fl_value_new_int(ph.copy_width));
      fl_value_set_string_take(result, "present_copy_height",
                               fl_value_new_int(ph.copy_height));
      fl_value_set_string_take(result, "gdk_refresh_us",
                               fl_value_new_int(st.gdk_refresh_us));
      fl_value_set_string_take(result, "composited",
                               fl_value_new_bool(st.composited));
      fl_value_set_string_take(result, "scale_factor",
                               fl_value_new_int(st.scale_factor));
      fl_value_set_string_take(result, "backend",
                               fl_value_new_string(st.backend ? st.backend : ""));
      fl_value_set_string_take(
          result, "gl_vendor",
          fl_value_new_string(st.gl_vendor ? st.gl_vendor : ""));
      fl_value_set_string_take(
          result, "gl_renderer",
          fl_value_new_string(st.gl_renderer ? st.gl_renderer : ""));
      fl_value_set_string_take(
          result, "gl_version",
          fl_value_new_string(st.gl_version ? st.gl_version : ""));
      fl_value_set_string_take(
          result, "egl_vendor",
          fl_value_new_string(st.egl_vendor ? st.egl_vendor : ""));
      fl_value_set_string_take(
          result, "egl_version",
          fl_value_new_string(st.egl_version ? st.egl_version : ""));
      fl_value_set_string_take(result, "update_via_main",
                               fl_value_new_bool(st.update_via_main));
      fl_value_set_string_take(result, "sw_forced",
                               fl_value_new_bool(st.sw_forced));
      fl_value_set_string_take(result, "render_thread",
                               fl_value_new_bool(st.render_thread));
      fl_value_set_string_take(result, "rt_renders",
                               fl_value_new_int(st.rt.renders));
      fl_value_set_string_take(result, "rt_new_frames",
                               fl_value_new_int(st.rt.new_frames));
      fl_value_set_string_take(result, "rt_repeats",
                               fl_value_new_int(st.rt.repeats));
      fl_value_set_string_take(result, "rt_swaps",
                               fl_value_new_int(st.rt.swaps));
      fl_value_set_string_take(result, "rt_overruns",
                               fl_value_new_int(st.rt.overruns));
      fl_value_set_string_take(result, "rt_no_tick",
                               fl_value_new_int(st.rt.no_tick));
      fl_value_set_string_take(result, "rt_tick_wait_us_total",
                               fl_value_new_int(st.rt.tick_wait_us_total));
      fl_value_set_string_take(result, "rt_every_refresh",
                               fl_value_new_bool(st.rt.every_refresh));
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(method, "VideoWindow.Supported") == 0) {
    // W@tch: mpv's own X11 window (see video_window.h).
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(
        fl_value_new_bool(video_window_supported(self->view))));
  } else if (g_strcmp0(method, "VideoWindow.Create") == 0) {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(
        fl_value_new_int(video_window_create(self->view))));
  } else if (g_strcmp0(method, "VideoWindow.Update") == 0) {
    FlValue* arguments = fl_method_call_get_args(method_call);
    auto get = [&](const gchar* key) -> gint {
      FlValue* v = fl_value_lookup_string(arguments, key);
      return v != NULL && fl_value_get_type(v) == FL_VALUE_TYPE_INT
                 ? (gint)fl_value_get_int(v)
                 : 0;
    };
    FlValue* xid = fl_value_lookup_string(arguments, "xid");
    FlValue* visible = fl_value_lookup_string(arguments, "visible");
    FlValue* holes = fl_value_lookup_string(arguments, "holes");
    std::vector<gint> hole_values;
    if (holes != NULL && fl_value_get_type(holes) == FL_VALUE_TYPE_LIST) {
      const size_t n = fl_value_get_length(holes);
      for (size_t i = 0; i < n; i++) {
        hole_values.push_back(
            (gint)fl_value_get_int(fl_value_get_list_value(holes, i)));
      }
    }
    if (xid != NULL && fl_value_get_type(xid) == FL_VALUE_TYPE_INT) {
      video_window_update(
          self->view, fl_value_get_int(xid),
          visible != NULL && fl_value_get_bool(visible), get("x"), get("y"),
          get("width"), get("height"), hole_values.data(),
          (gint)(hole_values.size() / 4));
    }
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_null()));
  } else if (g_strcmp0(method, "VideoWindow.Destroy") == 0) {
    FlValue* arguments = fl_method_call_get_args(method_call);
    FlValue* xid = fl_value_lookup_string(arguments, "xid");
    if (xid != NULL && fl_value_get_type(xid) == FL_VALUE_TYPE_INT) {
      video_window_destroy(self->view, fl_value_get_int(xid));
    }
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_null()));
  } else if (g_strcmp0(method, "Utils.EnterNativeFullscreen") == 0) {
    utils_enter_native_fullscreen(
        gtk_widget_get_toplevel(GTK_WIDGET(self->view)));
    FlValue* result = fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(method, "Utils.ExitNativeFullscreen") == 0) {
    utils_exit_native_fullscreen(
        gtk_widget_get_toplevel(GTK_WIDGET(self->view)));
    FlValue* result = fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, nullptr);
}

static void media_kit_video_plugin_dispose(GObject* object) {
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
  // W@tch: time (and optionally shrink) the embedder's X11 frame copies.
  present_hooks_install();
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
