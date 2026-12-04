// W@tch: mpv's own render thread. See render_thread.h.

#include "include/media_kit_video/render_thread.h"
#include "include/media_kit_video/present_hooks.h"
#include "include/media_kit_video/video_output.h"

#include <epoxy/egl.h>
#include <epoxy/gl.h>

#define RT_BUFFERS 3

struct _RenderThread {
  VideoOutput* output;
  GThread* thread;
  GMutex mutex;
  GCond cond;
  /* Guarded by |mutex|. */
  gboolean started;       /* the thread tried to take the EGL context */
  gboolean context_ok;
  gboolean quit;
  gboolean update_pending;
  gint64 tick_seq;        /* frame-clock ticks seen */
  gint64 last_tick_us;
  gint64 refresh_us;
  gint64 last_swap_us;
  gint generation;        /* bumped when the textures are (re)created */
  gint width;
  gint height;
  EGLImageKHR image[RT_BUFFERS];
  gint front;             /* published texture, -1 = none */
  gint held;              /* texture last given to Flutter, -1 = none */
  gint64 serial;          /* counts published NEW video frames */
  gint64 publish_us;      /* when the frame |serial| was published */
  gint64 publish_tick;    /* ... and the display tick (present hooks) */
  /* Render thread only (mpv's context). */
  guint32 fbo[RT_BUFFERS];
  guint32 texture[RT_BUFFERS];
  /* Raster thread only (Flutter's context). */
  gint fl_generation;
  guint32 fl_texture[RT_BUFFERS];
  gint fl_width;
  gint fl_height;
  gint fl_index;
  gint64 fl_serial;
  gboolean every_refresh; /* WATCHIT_RENDER_EVERY_REFRESH=1 */
  RenderThreadStats stats; /* atomics */
};

static inline void rt_add(gint64* slot, gint64 v) {
  __atomic_fetch_add(slot, v, __ATOMIC_RELAXED);
}

// Flutter-side textures can only be deleted on the raster thread, and an
// output is disposed on the platform thread. They are parked here and
// deleted by the next populate of any output.
static GMutex g_graveyard_mutex;
static GArray* g_graveyard = NULL;

static void rt_bury(const guint32* names, gint n) {
  g_mutex_lock(&g_graveyard_mutex);
  if (g_graveyard == NULL) {
    g_graveyard = g_array_new(FALSE, FALSE, sizeof(guint32));
  }
  for (gint i = 0; i < n; i++) {
    if (names[i] != 0) {
      g_array_append_val(g_graveyard, names[i]);
    }
  }
  g_mutex_unlock(&g_graveyard_mutex);
}

static void rt_drain_graveyard(void) {
  g_mutex_lock(&g_graveyard_mutex);
  if (g_graveyard != NULL && g_graveyard->len > 0) {
    glDeleteTextures(g_graveyard->len, (const GLuint*)g_graveyard->data);
    g_array_set_size(g_graveyard, 0);
  }
  g_mutex_unlock(&g_graveyard_mutex);
}

// Render thread: (re)create mpv's three textures at |w| x |h|.
static void rt_create_buffers(RenderThread* self, gint w, gint h) {
  EGLDisplay display = video_output_get_egl_display(self->output);
  EGLContext context = video_output_get_egl_context(self->output);
  guint32 fbo[RT_BUFFERS];
  guint32 texture[RT_BUFFERS];
  EGLImageKHR image[RT_BUFFERS];
  glGenFramebuffers(RT_BUFFERS, fbo);
  glGenTextures(RT_BUFFERS, texture);
  for (gint i = 0; i < RT_BUFFERS; i++) {
    glBindTexture(GL_TEXTURE_2D, texture[i]);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, NULL);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo[i]);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                           GL_TEXTURE_2D, texture[i], 0);
    EGLint attribs[] = {EGL_NONE};
    image[i] = eglCreateImageKHR(display, context, EGL_GL_TEXTURE_2D_KHR,
                                 (EGLClientBuffer)(guintptr)texture[i],
                                 attribs);
  }
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  glBindTexture(GL_TEXTURE_2D, 0);
  glFinish();

  g_mutex_lock(&self->mutex);
  EGLImageKHR old_image[RT_BUFFERS];
  for (gint i = 0; i < RT_BUFFERS; i++) {
    old_image[i] = self->image[i];
    self->image[i] = image[i];
  }
  self->width = w;
  self->height = h;
  self->front = -1;
  self->held = -1;
  self->generation++;
  g_mutex_unlock(&self->mutex);

  // Flutter's textures made from the old images keep their storage alive
  // until populate replaces them, so the old set can go now.
  for (gint i = 0; i < RT_BUFFERS; i++) {
    if (old_image[i] != EGL_NO_IMAGE_KHR) {
      eglDestroyImageKHR(display, old_image[i]);
    }
  }
  if (self->texture[0] != 0) {
    glDeleteFramebuffers(RT_BUFFERS, self->fbo);
    glDeleteTextures(RT_BUFFERS, self->texture);
  }
  for (gint i = 0; i < RT_BUFFERS; i++) {
    self->fbo[i] = fbo[i];
    self->texture[i] = texture[i];
  }
}

// Render thread: wait for the next display refresh. Like a buffer swap
// with vsync, it always waits for a tick AFTER the render finished.
static void rt_wait_refresh(RenderThread* self, gint64 tick_at_start) {
  gint64 t0 = g_get_monotonic_time();
  g_mutex_lock(&self->mutex);
  if (self->tick_seq > tick_at_start) {
    rt_add(&self->stats.overruns, 1);
  }
  gint64 refresh = self->refresh_us > 0 ? self->refresh_us : 16667;
  gint64 target = self->tick_seq + 1;
  gboolean ticking =
      self->last_tick_us != 0 && t0 - self->last_tick_us < 100000;
  // No frame clock (window hidden or not mapped): keep a steady refresh
  // going by the clock on the wall, or mpv would stall.
  gint64 deadline = ticking ? t0 + 2 * refresh
                            : MAX(t0, self->last_swap_us + refresh);
  while (!self->quit && self->tick_seq < target) {
    if (!g_cond_wait_until(&self->cond, &self->mutex, deadline)) {
      rt_add(&self->stats.no_tick, 1);
      break;
    }
  }
  gint64 now = g_get_monotonic_time();
  self->last_swap_us = now;
  g_mutex_unlock(&self->mutex);
  rt_add(&self->stats.tick_wait_us_total, now - t0);
}

static gpointer rt_main(gpointer data) {
  RenderThread* self = (RenderThread*)data;
  VideoOutput* output = self->output;
  EGLDisplay display = video_output_get_egl_display(output);
  EGLContext context = video_output_get_egl_context(output);
  mpv_render_context* rc = video_output_get_render_context(output);

  eglBindAPI(EGL_OPENGL_ES_API);
  gboolean ok =
      eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context);
  g_mutex_lock(&self->mutex);
  self->started = TRUE;
  self->context_ok = ok;
  g_cond_broadcast(&self->cond);
  g_mutex_unlock(&self->mutex);
  if (!ok) {
    g_printerr("media_kit: RenderThread: could not take the EGL context "
               "(0x%x).\n", eglGetError());
    eglReleaseThread();
    return NULL;
  }

  gint64 swapped_at_tick = -1;
  for (;;) {
    g_mutex_lock(&self->mutex);
    while (!self->quit && !self->update_pending) {
      g_cond_wait(&self->cond, &self->mutex);
    }
    self->update_pending = FALSE;
    gboolean quit = self->quit;
    gint64 tick_at_start = self->tick_seq;
    g_mutex_unlock(&self->mutex);
    if (quit) {
      break;
    }
    if ((mpv_render_context_update(rc) & MPV_RENDER_UPDATE_FRAME) == 0) {
      continue;
    }

    mpv_render_frame_info info = {};
    mpv_render_param info_param = {MPV_RENDER_PARAM_NEXT_FRAME_INFO, &info};
    mpv_render_context_get_info(rc, info_param);
    gboolean present = (info.flags & MPV_RENDER_FRAME_INFO_PRESENT) != 0;
    gboolean redraw = (info.flags & MPV_RENDER_FRAME_INFO_REDRAW) != 0;
    gboolean repeat = (info.flags & MPV_RENDER_FRAME_INFO_REPEAT) != 0;

    gint w = self->width;
    gint h = self->height;
    if (!repeat || w <= 0 || h <= 0) {
      w = (gint)video_output_get_width(output);
      h = (gint)video_output_get_height(output);
    }
    gboolean have_size = w > 0 && h > 0;
    if (have_size && (w != self->width || h != self->height)) {
      rt_create_buffers(self, w, h);
    }

    g_mutex_lock(&self->mutex);
    gint front = self->front;
    gint held = self->held;
    g_mutex_unlock(&self->mutex);
    // A repeated frame is already in the published texture; mpv only needs
    // to hear about the refresh. (WATCHIT_RENDER_EVERY_REFRESH=1 renders
    // and hands over every refresh instead.)
    gboolean skip =
        !have_size || (repeat && front >= 0 && !self->every_refresh);
    gint target = -1;
    if (!skip) {
      for (gint i = 0; i < RT_BUFFERS; i++) {
        if (i != front && i != held) {
          target = i;
          break;
        }
      }
    }

    gint64 t0 = g_get_monotonic_time();
    int flip_y = 0;
    int no_block = 0;
    int skip_rendering = 1;
    if (target >= 0) {
      glBindFramebuffer(GL_FRAMEBUFFER, self->fbo[target]);
      mpv_opengl_fbo fbo{(gint32)self->fbo[target], w, h, 0};
      mpv_render_param params[] = {
          {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
          {MPV_RENDER_PARAM_FLIP_Y, &flip_y},
          {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &no_block},
          {MPV_RENDER_PARAM_INVALID, NULL},
      };
      mpv_render_context_render(rc, params);
      gint64 t1 = g_get_monotonic_time();
      glBindFramebuffer(GL_FRAMEBUFFER, 0);
      // The texture is read from another context: the drawing has to be
      // complete, not merely queued, before it is published.
      glFinish();
      video_output_note_populate(output, t1 - t0,
                                 g_get_monotonic_time() - t0);
      rt_add(&self->stats.renders, 1);
    } else {
      mpv_render_param params[] = {
          {MPV_RENDER_PARAM_SKIP_RENDERING, &skip_rendering},
          {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &no_block},
          {MPV_RENDER_PARAM_INVALID, NULL},
      };
      mpv_render_context_render(rc, params);
    }
    if (repeat) {
      rt_add(&self->stats.repeats, 1);
    }

    // Timed frames go out on a display refresh; a redraw (seek while
    // paused, a changed setting) goes out at once.
    if (present && !redraw) {
      rt_wait_refresh(self, swapped_at_tick == tick_at_start ? tick_at_start
                                                              : G_MAXINT64);
    }
    gboolean new_frame = target >= 0 && !repeat;
    g_mutex_lock(&self->mutex);
    swapped_at_tick = self->tick_seq;
    if (target >= 0) {
      self->front = target;
      if (new_frame) {
        self->serial++;
        self->publish_us = g_get_monotonic_time();
        self->publish_tick = present_hooks_tick_seq();
      }
    }
    quit = self->quit;
    g_mutex_unlock(&self->mutex);
    if (present) {
      mpv_render_context_report_swap(rc);
      rt_add(&self->stats.swaps, 1);
    }
    if (new_frame) {
      rt_add(&self->stats.new_frames, 1);
    }
    if (target >= 0 && !quit) {
      video_output_mark_frame_available(output);
    }
  }

  // Free mpv's side. Flutter's textures keep the storage until they are
  // deleted on the raster thread.
  for (gint i = 0; i < RT_BUFFERS; i++) {
    if (self->image[i] != EGL_NO_IMAGE_KHR) {
      eglDestroyImageKHR(display, self->image[i]);
      self->image[i] = EGL_NO_IMAGE_KHR;
    }
  }
  if (self->texture[0] != 0) {
    glDeleteFramebuffers(RT_BUFFERS, self->fbo);
    glDeleteTextures(RT_BUFFERS, self->texture);
  }
  eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  eglReleaseThread();
  return NULL;
}

RenderThread* render_thread_new(VideoOutput* output) {
  RenderThread* self = g_new0(RenderThread, 1);
  self->output = output;
  g_mutex_init(&self->mutex);
  g_cond_init(&self->cond);
  self->front = -1;
  self->held = -1;
  self->fl_index = -1;
  for (gint i = 0; i < RT_BUFFERS; i++) {
    self->image[i] = EGL_NO_IMAGE_KHR;
  }
  const gchar* every = g_getenv("WATCHIT_RENDER_EVERY_REFRESH");
  self->every_refresh = every && g_strcmp0(every, "1") == 0;
  self->stats.every_refresh = self->every_refresh;
  self->thread = g_thread_new("watchit-mpv-render", rt_main, self);
  g_mutex_lock(&self->mutex);
  while (!self->started) {
    g_cond_wait(&self->cond, &self->mutex);
  }
  gboolean ok = self->context_ok;
  g_mutex_unlock(&self->mutex);
  if (!ok) {
    g_thread_join(self->thread);
    g_mutex_clear(&self->mutex);
    g_cond_clear(&self->cond);
    g_free(self);
    return NULL;
  }
  present_hooks_pace_output(TRUE);
  return self;
}

void render_thread_free(RenderThread* self) {
  present_hooks_pace_output(FALSE);
  g_mutex_lock(&self->mutex);
  self->quit = TRUE;
  g_cond_broadcast(&self->cond);
  g_mutex_unlock(&self->mutex);
  g_thread_join(self->thread);
  rt_bury(self->fl_texture, RT_BUFFERS);
  g_mutex_clear(&self->mutex);
  g_cond_clear(&self->cond);
  g_free(self);
}

void render_thread_signal_update(RenderThread* self) {
  g_mutex_lock(&self->mutex);
  self->update_pending = TRUE;
  g_cond_broadcast(&self->cond);
  g_mutex_unlock(&self->mutex);
}

void render_thread_tick(RenderThread* self, gint64 refresh_us) {
  g_mutex_lock(&self->mutex);
  self->tick_seq++;
  self->last_tick_us = g_get_monotonic_time();
  if (refresh_us > 0) {
    self->refresh_us = refresh_us;
  }
  g_cond_broadcast(&self->cond);
  g_mutex_unlock(&self->mutex);
}

gboolean render_thread_populate(RenderThread* self,
                                guint32* name,
                                guint32* width,
                                guint32* height,
                                gboolean* resized) {
  *resized = FALSE;
  rt_drain_graveyard();
  gint64 new_stamp = 0;
  g_mutex_lock(&self->mutex);
  if (self->front >= 0 && self->fl_generation != self->generation) {
    if (self->fl_texture[0] != 0) {
      glDeleteTextures(RT_BUFFERS, self->fl_texture);
    }
    glGenTextures(RT_BUFFERS, self->fl_texture);
    for (gint i = 0; i < RT_BUFFERS; i++) {
      glBindTexture(GL_TEXTURE_2D, self->fl_texture[i]);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
      glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, self->image[i]);
    }
    glBindTexture(GL_TEXTURE_2D, 0);
    self->fl_generation = self->generation;
    self->fl_width = self->width;
    self->fl_height = self->height;
    *resized = TRUE;
  }
  if (self->fl_generation == self->generation && self->front >= 0) {
    self->fl_index = self->front;
    self->held = self->front;
    if (self->fl_serial != self->serial) {
      self->fl_serial = self->serial;
      new_stamp = self->publish_us;
    }
  }
  gint index = self->fl_index;
  gint64 note_serial = self->fl_serial;
  gint64 note_tick = self->publish_tick;
  g_mutex_unlock(&self->mutex);
  if (index < 0) {
    return FALSE;
  }
  if (note_serial != 0) {
    present_hooks_note_video(note_serial, note_tick);
  }
  if (new_stamp != 0) {
    video_output_note_new_frame_at(self->output, new_stamp);
  }
  *name = self->fl_texture[index];
  *width = (guint32)self->fl_width;
  *height = (guint32)self->fl_height;
  return TRUE;
}

void render_thread_get_stats(RenderThread* self, RenderThreadStats* out) {
  out->renders = __atomic_load_n(&self->stats.renders, __ATOMIC_RELAXED);
  out->new_frames = __atomic_load_n(&self->stats.new_frames, __ATOMIC_RELAXED);
  out->repeats = __atomic_load_n(&self->stats.repeats, __ATOMIC_RELAXED);
  out->swaps = __atomic_load_n(&self->stats.swaps, __ATOMIC_RELAXED);
  out->overruns = __atomic_load_n(&self->stats.overruns, __ATOMIC_RELAXED);
  out->no_tick = __atomic_load_n(&self->stats.no_tick, __ATOMIC_RELAXED);
  out->tick_wait_us_total =
      __atomic_load_n(&self->stats.tick_wait_us_total, __ATOMIC_RELAXED);
  out->every_refresh = self->every_refresh;
}
