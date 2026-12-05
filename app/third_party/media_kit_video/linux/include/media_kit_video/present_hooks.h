// W@tch: instrumentation + cost knobs for the Flutter Linux embedder's X11
// present path. Not part of upstream media_kit.
//
// On X11 the embedder renders with EGL while GDK presents with GLX, and the
// two cannot share a texture — so every Flutter frame is copied through the
// CPU: the raster thread reads the whole window back with glReadPixels
// (fl_compositor_opengl.cc, "then we have to copy the texture via the CPU"),
// and the GTK thread uploads it again with glTexImage2D on every paint. At
// 3840×2016 that is 31 MB each way per frame (6–8 ms each on the Mint
// test box). The far larger cost sits right behind the upload: the uploaded
// texture has alpha, so gdk_cairo_draw_from_gl first textures GDK's own
// window paint surface underneath (a full-window X pixmap + glXWaitX) and
// blends — ~75 ms per painted frame at that size, the Mint video judder.
//
// The embedder calls both functions through libepoxy's public dispatch
// pointers (epoxy_glReadPixels / epoxy_glTexImage2D), so this file swaps
// those two pointers for wrappers that
//   - time the readback (split into "wait for the GPU" and "copy") and the
//     upload, for the playback-stats card;
//   - WATCHIT_PRESENT_DOWNSCALE=N (2..4): shrink the frame N× on the GPU
//     before reading it back, upload the small copy and stretch it back to
//     frame size on the GPU for GDK to draw. Cuts both copies by N²;
//   - upload the frame without an alpha channel (GL_RGB, desktop GL only),
//     which makes GDK skip compositing its own window surface underneath.
//     ON by default — Flutter's frame is opaque, the picture is identical;
//     WATCHIT_PRESENT_OPAQUE=0 restores the embedder's RGBA upload.
//   - FRAME PACING (WATCHIT_PRESENT_HOLD_TICKS=N, default 3, 0 = off): with
//     mpv's render thread a video frame is published on a display tick,
//     but Flutter draws it on a 60 Hz timer of its own, so the finished
//     Flutter frame reached GTK one OR two ticks later depending on how
//     the two clocks happened to sit — frames stayed up 1, 2 or 3
//     refreshes. With pacing, readbacks go into four slots of this
//     file's own and the upload shows a Flutter frame no earlier than N
//     ticks after its video frame was published; a paint that comes
//     sooner shows the previous slot again and the tick callback asks for
//     the paint that is due. Every frame is then shown on the same tick
//     relative to its publish, whatever the phase of Flutter's timer.
//     Costs N refreshes of delay on everything drawn while a video plays,
//     and up to four CPU copies of the frame in memory.
//     While a finished frame waits for its tick and none is due, the tick
//     reports PRESENT_TICK_HOLD and the caller keeps the window from
//     repainting (gdk_window_freeze_updates): the embedder queues a draw
//     at every Flutter frame end, and that paint would only show the
//     frame already on screen again. WATCHIT_PRESENT_SKIP_REPEATS=0 lets
//     those paints through.
// WATCHIT_PRESENT_HOOKS=0 leaves the embedder untouched.

#ifndef PRESENT_HOOKS_H_
#define PRESENT_HOOKS_H_

#include <glib.h>

G_BEGIN_DECLS

typedef struct _PresentHookStats {
  gboolean installed;       /* wrappers are in place */
  gint downscale;           /* WATCHIT_PRESENT_DOWNSCALE, 1 = off */
  gboolean opaque;          /* opaque upload on (default) */
  gint64 readback_count;    /* compositor readbacks seen */
  gint64 wait_us_total;     /* glFinish before the readback (GPU render) */
  gint64 copy_us_total;     /* the glReadPixels itself */
  gint64 upload_count;      /* frame uploads on the GTK thread */
  gint64 upload_us_total;   /* glTexImage2D of the frame */
  gint64 scaled_count;      /* readbacks that were downscaled */
  gint64 opaque_count;      /* uploads that went up without alpha */
  gint pace_ticks;          /* WATCHIT_PRESENT_HOLD_TICKS, 0 = off */
  gboolean pace_active;     /* pacing on and an output publishes on ticks */
  gint64 pace_hold[4];      /* refreshes the previous video frame stayed up */
  gint64 pace_gaps;         /* intervals over 1 s */
  gint64 pace_hold_max_us;
  gint64 pace_shown;        /* new video frames put on screen */
  gint64 pace_held_back;    /* paints that repeated a slot, newer waiting */
  gint64 pace_late;         /* frames first shown after their tick */
  gint64 pace_skipped;      /* video frames never shown */
  gint64 pace_ready_early;  /* Flutter frame done 1+ paints before due */
  gint64 pace_ready_just;   /* ... done for exactly the due paint */
  gint64 pace_ready_late;   /* ... done after the due paint */
  gint64 pace_double_due;   /* frames dropped: two were due at one paint */
  gint64 pace_overwritten;  /* frames dropped: buffer reused while waiting */
  gint64 pace_held_ticks;   /* ticks the window was kept from repainting */
  gboolean pace_skip_repeats;
  gint64 pace_deferred;     /* two due at one paint: older shown first */
  gint64 pace_not_drawn;    /* video frames no Flutter frame carried */
  gint64 pace_ui_only;      /* Flutter frames that redrew only the UI */
  gboolean pace_older_first;
  gint frame_width;         /* last frame as Flutter rendered it */
  gint frame_height;
  gint copy_width;          /* last frame as it crossed the CPU */
  gint copy_height;
} PresentHookStats;

/* Installs the wrappers once per process (X11 only, idempotent). */
void present_hooks_install(void);

void present_hooks_get_stats(PresentHookStats* out);

/* Frame pacing. */
gboolean present_hooks_pacing(void);              /* hooks in, N > 0 */
void present_hooks_pace_output(gboolean added);   /* an output with a render
                                                     thread came or went */
gint64 present_hooks_tick_seq(void);
gboolean present_hooks_trace(void);            /* WATCHIT_PRESENT_TRACE=1 */
/* Raster thread, from the texture populate: the video frame handed to the
 * Flutter frame being drawn and the tick it was published on. */
void present_hooks_note_video(gint64 serial, gint64 publish_tick);
/* GTK thread, once per frame-clock tick, before the render thread hears
 * of it. DRAW = a waiting frame is due, queue a draw. HOLD = a frame
 * waits and none is due, a paint now would repeat what is on screen. */
#define PRESENT_TICK_NONE 0
#define PRESENT_TICK_DRAW 1
#define PRESENT_TICK_HOLD 2
gint present_hooks_tick(gint64 frame_time, gint64 refresh_us);

G_END_DECLS

#endif  // PRESENT_HOOKS_H_
