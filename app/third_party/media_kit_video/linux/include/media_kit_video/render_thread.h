// W@tch (2026-12-04): a render thread of its own for mpv.
//
// Before this, mpv rendered each video frame inside Flutter's texture
// populate, on Flutter's raster thread, timed by the audio clock. Three
// clocks handed a frame along (audio, Flutter's 60 Hz timer, the GTK frame
// clock) and a 30 fps video on a 60 Hz display showed frames for 1, 2 or 3
// refreshes instead of always 2.
//
// Here mpv renders on its own thread, in its isolated EGL context, into one
// of three textures. The thread tells mpv about every display refresh
// (mpv_render_context_report_swap on each GTK frame-clock tick), so mpv can
// run `video-sync=display-resample`: it lays video frames out on display
// refreshes itself and resamples the audio to match. A finished texture is
// published to Flutter on a tick; Flutter's populate only picks up the
// published texture and never waits for mpv.

#ifndef RENDER_THREAD_H_
#define RENDER_THREAD_H_

#include <glib.h>

typedef struct _VideoOutput VideoOutput;
typedef struct _RenderThread RenderThread;

typedef struct _RenderThreadStats {
  gint64 renders;      /* frames rendered into a texture */
  gint64 new_frames;   /* ... that carried a new video frame */
  gint64 repeats;      /* refreshes on which mpv repeated the frame */
  gint64 swaps;        /* refreshes reported to mpv */
  gint64 overruns;     /* renders that ran past a tick */
  gint64 no_tick;      /* refreshes reported with no frame-clock tick */
  gint64 tick_wait_us_total; /* wait from end of render to the tick */
  gboolean every_refresh;
} RenderThreadStats;

/* Starts the thread and waits until it owns the output's EGL context.
 * NULL when that failed (the caller keeps rendering in populate). */
RenderThread* render_thread_new(VideoOutput* output);

/* Stops and joins the thread; it frees mpv's textures and releases the EGL
 * context first. Platform thread. */
void render_thread_free(RenderThread* self);

/* mpv thread: a frame is waiting. */
void render_thread_signal_update(RenderThread* self);

/* GTK thread: one frame-clock tick (one display refresh). */
void render_thread_tick(RenderThread* self, gint64 refresh_us);

/* Raster thread, Flutter's context current. Gives the texture to show.
 * FALSE while nothing has been published yet. |resized| is set when the
 * texture size changed since the last call. */
gboolean render_thread_populate(RenderThread* self,
                                guint32* name,
                                guint32* width,
                                guint32* height,
                                gboolean* resized);

void render_thread_get_stats(RenderThread* self, RenderThreadStats* out);

#endif  // RENDER_THREAD_H_
