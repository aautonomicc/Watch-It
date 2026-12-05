// W@tch: see include/media_kit_video/present_hooks.h.

#include "include/media_kit_video/present_hooks.h"
#include "include/media_kit_video/video_output.h"

#include <epoxy/gl.h>
#include <gdk/gdk.h>
#include <gdk/gdkx.h>

#include <cstdlib>

namespace {

typedef void (*ReadPixelsFn)(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum,
                             void*);
typedef void (*TexImage2DFn)(GLenum, GLint, GLint, GLsizei, GLsizei, GLint,
                             GLenum, GLenum, const void*);

// What epoxy's pointers held when the wrappers went in: either its lazy
// resolver thunk or the already-resolved driver function.
ReadPixelsFn g_orig_read = nullptr;
TexImage2DFn g_orig_tex = nullptr;
// The driver functions, known after the first call through each wrapper.
ReadPixelsFn g_real_read = nullptr;
TexImage2DFn g_real_tex = nullptr;
GMutex g_resolve_mutex;

gboolean g_installed = FALSE;
gint g_downscale = 1;
gboolean g_opaque = TRUE;

// The compositor's CPU copy of the current frame. Written by the raster
// thread's readback, read by the GTK thread's upload; the embedder holds
// its frame mutex around both, |g_frame_mutex| only guards these fields.
GMutex g_frame_mutex;
const void* g_frame_ptr = nullptr;
gint g_frame_w = 0, g_frame_h = 0;  // as Flutter rendered it
gint g_copy_w = 0, g_copy_h = 0;    // as stored in |g_frame_ptr|

// Scratch target for the GPU downscale, owned by the raster thread's
// context (recreated if the size changes).
GLuint g_scratch_fbo = 0, g_scratch_rb = 0;
gint g_scratch_w = 0, g_scratch_h = 0;
gboolean g_scale_broken = FALSE;

// --- Frame pacing (see present_hooks.h) ---------------------------------
// Flutter frames are read back into these slots instead of the embedder's
// own buffer, and the GTK-side upload picks which slot goes on screen.
// Pixel data is guarded by the embedder's frame mutex (held around both
// the readback and the upload); the fields by |g_frame_mutex|.
#define PACE_SLOTS 4
struct PaceSlot {
  guint8* data;
  gsize capacity;
  gboolean valid;
  gint fw, fh;      // frame size as Flutter rendered it
  gint cw, ch;      // size stored
  gint64 seq;       // readback order
  gint64 serial;    // video frame in this Flutter frame, 0 = none
  gint64 due_tick;  // first display tick it may be shown on
};
PaceSlot g_slot[PACE_SLOTS];
gboolean g_trace = FALSE;       // WATCHIT_PRESENT_TRACE=1: log every event
gint g_pace_ticks = 3;          // WATCHIT_PRESENT_HOLD_TICKS, 0 = off
// WATCHIT_PRESENT_SKIP_REPEATS=0: let GTK repaint while a frame waits.
gboolean g_skip_repeats = TRUE;
// WATCHIT_PRESENT_OLDER_FIRST=0: with two video frames due at one paint,
// show the newer and drop the older (the behaviour before test10).
gboolean g_older_first = TRUE;
gint64 g_read_serial = 0;       // newest video frame a readback carried
gint g_pace_outputs = 0;        // live outputs that publish on ticks
gboolean g_last_in_slot = FALSE;  // the newest readback went into a slot
gint64 g_slot_seq = 0;
gint64 g_shown_seq = 0;         // seq of the slot last uploaded
gint64 g_shown_serial = 0;      // video frame last put on screen
gint64 g_shown_frame_time = 0;  // frame time of the paint that showed it
// What the populate of the Flutter frame being rastered handed over.
gint64 g_note_serial = 0, g_note_pub_tick = 0;
// Display ticks (GTK thread writes).
gint64 g_tick_seq = 0, g_tick_wall_us = 0, g_tick_frame_time = 0;
gint64 g_tick_refresh_us = 16667;
// Counters since the last reset.
gint64 g_pace_hold[4], g_pace_gaps, g_pace_hold_max_us;
gint64 g_pace_shown, g_pace_held_back, g_pace_late, g_pace_skipped;
gint64 g_pace_ready_early, g_pace_ready_just, g_pace_ready_late;
gint64 g_pace_double_due, g_pace_overwritten, g_pace_held_ticks;
gint64 g_pace_deferred, g_pace_not_drawn, g_pace_ui_only;

gint64 g_readback_count, g_wait_us, g_copy_us;
gint64 g_upload_count, g_upload_us;
gint64 g_scaled_count, g_opaque_count;

inline void add(gint64* slot, gint64 v) {
  __atomic_fetch_add(slot, v, __ATOMIC_RELAXED);
}
inline gint64 get(gint64* slot) {
  return __atomic_load_n(slot, __ATOMIC_RELAXED);
}

void hook_read_pixels(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void*);
void hook_tex_image_2d(GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum,
                       GLenum, const void*);

// epoxy's resolver thunk only resolves while the dispatch pointer still
// points at the thunk itself, and then calls *through the pointer* — so the
// thunk cannot be called with a wrapper installed (it would call the
// wrapper back). The first call therefore runs with epoxy's own value put
// back: the thunk resolves, rewrites the pointer to the driver function and
// makes the call; that function is kept and the wrapper goes back in.
void real_read_pixels(GLint x, GLint y, GLsizei w, GLsizei h, GLenum format,
                      GLenum type, void* pixels) {
  ReadPixelsFn real = __atomic_load_n(&g_real_read, __ATOMIC_ACQUIRE);
  if (real != nullptr) {
    real(x, y, w, h, format, type, pixels);
    return;
  }
  g_mutex_lock(&g_resolve_mutex);
  if (g_real_read == nullptr) {
    epoxy_glReadPixels = g_orig_read;
    epoxy_glReadPixels(x, y, w, h, format, type, pixels);
    ReadPixelsFn resolved = epoxy_glReadPixels;
    epoxy_glReadPixels = hook_read_pixels;
    if (resolved != hook_read_pixels) {
      __atomic_store_n(&g_real_read, resolved, __ATOMIC_RELEASE);
    }
    g_mutex_unlock(&g_resolve_mutex);
    return;
  }
  real = g_real_read;
  g_mutex_unlock(&g_resolve_mutex);
  real(x, y, w, h, format, type, pixels);
}

void real_tex_image_2d(GLenum target, GLint level, GLint internalformat,
                       GLsizei w, GLsizei h, GLint border, GLenum format,
                       GLenum type, const void* pixels) {
  TexImage2DFn real = __atomic_load_n(&g_real_tex, __ATOMIC_ACQUIRE);
  if (real != nullptr) {
    real(target, level, internalformat, w, h, border, format, type, pixels);
    return;
  }
  g_mutex_lock(&g_resolve_mutex);
  if (g_real_tex == nullptr) {
    epoxy_glTexImage2D = g_orig_tex;
    epoxy_glTexImage2D(target, level, internalformat, w, h, border, format,
                       type, pixels);
    TexImage2DFn resolved = epoxy_glTexImage2D;
    epoxy_glTexImage2D = hook_tex_image_2d;
    if (resolved != hook_tex_image_2d) {
      __atomic_store_n(&g_real_tex, resolved, __ATOMIC_RELEASE);
    }
    g_mutex_unlock(&g_resolve_mutex);
    return;
  }
  real = g_real_tex;
  g_mutex_unlock(&g_resolve_mutex);
  real(target, level, internalformat, w, h, border, format, type, pixels);
}

gboolean on_gtk_thread() {
  return g_main_context_is_owner(g_main_context_default());
}

// Blits the bound read framebuffer (the frame, |w|×|h|) into a |sw|×|sh|
// scratch buffer with linear filtering and reads that back instead. All
// touched GL state is restored. FALSE = nothing was read, do a plain read.
gboolean read_downscaled(GLsizei w, GLsizei h, gint sw, gint sh, void* pixels) {
  if (g_scale_broken) {
    return FALSE;
  }
  static gboolean blit_checked = FALSE;
  if (!blit_checked) {
    blit_checked = TRUE;
    if (!(epoxy_gl_version() >= 30 ||
          epoxy_has_gl_extension("GL_NV_framebuffer_blit") ||
          epoxy_has_gl_extension("GL_EXT_framebuffer_blit"))) {
      g_scale_broken = TRUE;
      g_printerr("watchit: present downscale off (no framebuffer blit)\n");
      return FALSE;
    }
  }
  GLint prev_read = 0, prev_draw = 0, prev_rb = 0;
  glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &prev_read);
  glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &prev_draw);
  glGetIntegerv(GL_RENDERBUFFER_BINDING, &prev_rb);
  GLboolean scissor = glIsEnabled(GL_SCISSOR_TEST);

  if (g_scratch_fbo == 0 || !glIsFramebuffer(g_scratch_fbo) ||
      g_scratch_w != sw || g_scratch_h != sh) {
    if (g_scratch_fbo == 0 || !glIsFramebuffer(g_scratch_fbo)) {
      // First use, or the context the scratch lived in is gone.
      glGenFramebuffers(1, &g_scratch_fbo);
      glGenRenderbuffers(1, &g_scratch_rb);
    }
    glBindRenderbuffer(GL_RENDERBUFFER, g_scratch_rb);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, sw, sh);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, g_scratch_fbo);
    glFramebufferRenderbuffer(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                              GL_RENDERBUFFER, g_scratch_rb);
    g_scratch_w = sw;
    g_scratch_h = sh;
    if (glCheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) !=
        GL_FRAMEBUFFER_COMPLETE) {
      g_scale_broken = TRUE;
      g_printerr("watchit: present downscale off (scratch incomplete)\n");
      glBindFramebuffer(GL_DRAW_FRAMEBUFFER, prev_draw);
      glBindRenderbuffer(GL_RENDERBUFFER, prev_rb);
      return FALSE;
    }
  } else {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, g_scratch_fbo);
  }

  if (scissor) {
    glDisable(GL_SCISSOR_TEST);
  }
  glBlitFramebuffer(0, 0, w, h, 0, 0, sw, sh, GL_COLOR_BUFFER_BIT, GL_LINEAR);
  glBindFramebuffer(GL_READ_FRAMEBUFFER, g_scratch_fbo);
  real_read_pixels(0, 0, sw, sh, GL_RGBA, GL_UNSIGNED_BYTE, pixels);

  if (scissor) {
    glEnable(GL_SCISSOR_TEST);
  }
  glBindFramebuffer(GL_READ_FRAMEBUFFER, prev_read);
  glBindFramebuffer(GL_DRAW_FRAMEBUFFER, prev_draw);
  glBindRenderbuffer(GL_RENDERBUFFER, prev_rb);
  return TRUE;
}

// GTK-thread half of the downscale: the bound texture is the one GDK is
// about to draw, and GDK addresses it in frame pixels (a smaller texture
// would tile), so it is allocated at the full |w|×|h| without data, the
// |cw|×|ch| copy goes into a scratch texture and is stretched across on
// the GPU. Pixel-doubling (GL_NEAREST) keeps integer factors crisp.
// FALSE = nothing usable was produced.
GLuint g_up_tex = 0, g_up_read_fbo = 0, g_up_draw_fbo = 0;
gint g_up_w = 0, g_up_h = 0;

gboolean upload_upscaled(GLint ifmt, GLsizei w, GLsizei h, gint cw, gint ch,
                         const void* pixels) {
  GLint bound_tex = 0, prev_read = 0, prev_draw = 0;
  glGetIntegerv(GL_TEXTURE_BINDING_2D, &bound_tex);
  glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &prev_read);
  glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &prev_draw);
  GLboolean scissor = glIsEnabled(GL_SCISSOR_TEST);

  real_tex_image_2d(GL_TEXTURE_2D, 0, ifmt, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE,
                    nullptr);

  if (g_up_tex == 0 || !glIsTexture(g_up_tex)) {
    glGenTextures(1, &g_up_tex);
    glGenFramebuffers(1, &g_up_read_fbo);
    glGenFramebuffers(1, &g_up_draw_fbo);
    g_up_w = g_up_h = 0;
  }
  glBindTexture(GL_TEXTURE_2D, g_up_tex);
  if (g_up_w != cw || g_up_h != ch) {
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    real_tex_image_2d(GL_TEXTURE_2D, 0, GL_RGBA, cw, ch, 0, GL_RGBA,
                      GL_UNSIGNED_BYTE, pixels);
    g_up_w = cw;
    g_up_h = ch;
  } else {
    glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, cw, ch, GL_RGBA, GL_UNSIGNED_BYTE,
                    pixels);
  }

  glBindFramebuffer(GL_READ_FRAMEBUFFER, g_up_read_fbo);
  glFramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                         GL_TEXTURE_2D, g_up_tex, 0);
  glBindFramebuffer(GL_DRAW_FRAMEBUFFER, g_up_draw_fbo);
  glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                         GL_TEXTURE_2D, bound_tex, 0);
  gboolean ok =
      glCheckFramebufferStatus(GL_READ_FRAMEBUFFER) ==
          GL_FRAMEBUFFER_COMPLETE &&
      glCheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
  if (ok) {
    if (scissor) {
      glDisable(GL_SCISSOR_TEST);
    }
    glBlitFramebuffer(0, 0, cw, ch, 0, 0, w, h, GL_COLOR_BUFFER_BIT,
                      GL_NEAREST);
    if (scissor) {
      glEnable(GL_SCISSOR_TEST);
    }
  }
  // The embedder deletes its texture after the draw; do not keep it attached.
  glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                         GL_TEXTURE_2D, 0, 0);
  glBindFramebuffer(GL_READ_FRAMEBUFFER, prev_read);
  glBindFramebuffer(GL_DRAW_FRAMEBUFFER, prev_draw);
  glBindTexture(GL_TEXTURE_2D, bound_tex);
  return ok;
}

void hook_read_pixels(GLint x, GLint y, GLsizei w, GLsizei h, GLenum format,
                      GLenum type, void* pixels) {
  // The compositor's whole-frame readback: off the GTK thread, from the
  // origin, RGBA bytes. (Impeller/Skia resolve GL themselves and never come
  // through epoxy; GDK's own software fallback reads on the GTK thread.)
  if (x != 0 || y != 0 || format != GL_RGBA || type != GL_UNSIGNED_BYTE ||
      pixels == nullptr || w < 16 || h < 16 || on_gtk_thread()) {
    real_read_pixels(x, y, w, h, format, type, pixels);
    return;
  }

  // glReadPixels waits for the frame's rendering before it can copy;
  // finishing first splits that wait from the copy in the stats.
  gint64 t0 = g_get_monotonic_time();
  glFinish();
  gint64 t1 = g_get_monotonic_time();

  // Pacing: read into a slot of our own. Never the slot on screen, nor
  // the newest one still waiting for its tick.
  void* embedder_pixels = pixels;
  PaceSlot* slot = nullptr;
  g_mutex_lock(&g_frame_mutex);
  if (g_pace_ticks > 0 && g_pace_outputs > 0) {
    // A slot nothing waits in; failing that the oldest one still waiting
    // (its video frame is then never shown).
    PaceSlot* victim = nullptr;
    for (gint i = 0; i < PACE_SLOTS; i++) {
      PaceSlot* c = &g_slot[i];
      if (c->valid && c->seq == g_shown_seq) {
        continue;
      }
      if (!c->valid || c->seq < g_shown_seq) {
        slot = c;
        break;
      }
      if (victim == nullptr || c->seq < victim->seq) {
        victim = c;
      }
    }
    if (slot == nullptr && victim != nullptr) {
      slot = victim;
      if (victim->serial != 0 && victim->serial != g_shown_serial) {
        add(&g_pace_overwritten, 1);
      }
    }
    if (slot != nullptr) {
      slot->valid = FALSE;
      gsize need = (gsize)w * (gsize)h * 4;
      if (slot->capacity < need) {
        g_free(slot->data);
        slot->data = (guint8*)g_try_malloc(need);
        slot->capacity = slot->data != nullptr ? need : 0;
      }
      if (slot->data == nullptr) {
        slot = nullptr;
      }
    }
  }
  g_mutex_unlock(&g_frame_mutex);
  if (slot != nullptr) {
    pixels = slot->data;
  }

  gint cw = w, ch = h;
  gboolean scaled = FALSE;
  if (g_downscale > 1) {
    gint sw = MAX(w / g_downscale, 1), sh = MAX(h / g_downscale, 1);
    if (read_downscaled(w, h, sw, sh, pixels)) {
      cw = sw;
      ch = sh;
      scaled = TRUE;
    }
  }
  if (!scaled) {
    real_read_pixels(x, y, w, h, format, type, pixels);
  }
  gint64 t2 = g_get_monotonic_time();

  g_mutex_lock(&g_frame_mutex);
  g_frame_ptr = embedder_pixels;
  g_frame_w = w;
  g_frame_h = h;
  g_copy_w = cw;
  g_copy_h = ch;
  // The video frame this Flutter frame carries, if its texture was drawn.
  gint64 serial = g_note_serial, pub_tick = g_note_pub_tick;
  g_note_serial = 0;
  g_note_pub_tick = 0;
  g_last_in_slot = slot != nullptr;
  // A Flutter frame that redrew only the UI (the video texture was not
  // asked for) still shows the picture of the Flutter frame before it.
  // Give it that frame's identity and due tick: with due tick 0 it went up
  // at once, ahead of the video frames still waiting, which were then
  // never shown.
  gboolean ui_only = FALSE;
  gint64 carried_due = 0;
  if (slot != nullptr && serial == 0) {
    PaceSlot* prev = nullptr;
    for (gint i = 0; i < PACE_SLOTS; i++) {
      PaceSlot* c = &g_slot[i];
      if (c->valid && c != slot && (prev == nullptr || c->seq > prev->seq)) {
        prev = c;
      }
    }
    if (prev != nullptr && prev->serial != 0 && prev->fw == w &&
        prev->fh == h) {
      serial = prev->serial;
      carried_due = prev->due_tick;
      ui_only = TRUE;
      add(&g_pace_ui_only, 1);
    }
  }
  if (slot != nullptr) {
    slot->valid = TRUE;
    slot->fw = w;
    slot->fh = h;
    slot->cw = cw;
    slot->ch = ch;
    slot->seq = ++g_slot_seq;
    slot->serial = serial;
    slot->due_tick =
        ui_only ? carried_due : serial != 0 ? pub_tick + g_pace_ticks : 0;
    if (g_trace) {
      g_printerr("pace end   t=%" G_GINT64_FORMAT " seq=%" G_GINT64_FORMAT
                 " video=%" G_GINT64_FORMAT " pub=%" G_GINT64_FORMAT
                 " due=%" G_GINT64_FORMAT " tick=%" G_GINT64_FORMAT
                 " +%" G_GINT64_FORMAT "us%s\n",
                 t2 / 1000, slot->seq, serial, pub_tick, slot->due_tick,
                 g_tick_seq, t2 - g_tick_wall_us, ui_only ? " (ui only)" : "");
    }
    if (serial != 0 && !ui_only) {
      // Video frames no Flutter frame ever carried.
      if (g_read_serial != 0 && serial > g_read_serial + 1) {
        add(&g_pace_not_drawn, serial - g_read_serial - 1);
      }
      g_read_serial = MAX(g_read_serial, serial);
    }
    if (serial != 0 && !ui_only && serial != g_shown_serial) {
      // How much room the frame had: the next paint is tick + 1.
      gint64 margin = slot->due_tick - (g_tick_seq + 1);
      add(margin > 0 ? &g_pace_ready_early
                     : margin == 0 ? &g_pace_ready_just : &g_pace_ready_late,
          1);
    }
  }
  g_mutex_unlock(&g_frame_mutex);

  add(&g_readback_count, 1);
  add(&g_wait_us, t1 - t0);
  add(&g_copy_us, t2 - t1);
  if (scaled) {
    add(&g_scaled_count, 1);
  }
}

void hook_tex_image_2d(GLenum target, GLint level, GLint internalformat,
                       GLsizei w, GLsizei h, GLint border, GLenum format,
                       GLenum type, const void* pixels) {
  if (target == GL_TEXTURE_2D && level == 0 && pixels != nullptr &&
      format == GL_RGBA && type == GL_UNSIGNED_BYTE) {
    g_mutex_lock(&g_frame_mutex);
    gboolean is_frame = pixels == g_frame_ptr && w == g_frame_w &&
                        h == g_frame_h;
    gint cw = g_copy_w, ch = g_copy_h;
    if (is_frame && g_last_in_slot) {
      // Pacing: the newest slot whose tick has come; until then the one
      // already on screen.
      gboolean clock_live =
          g_tick_wall_us != 0 &&
          g_get_monotonic_time() - g_tick_wall_us < 100000;
      PaceSlot* pick = nullptr;
      PaceSlot* shown = nullptr;
      PaceSlot* oldest = nullptr;
      gboolean waiting = FALSE;
      for (gint i = 0; i < PACE_SLOTS; i++) {
        PaceSlot* c = &g_slot[i];
        if (!c->valid || c->fw != w || c->fh != h) {
          continue;
        }
        if (c->seq == g_shown_seq) {
          shown = c;
        }
        if (oldest == nullptr || c->seq < oldest->seq) {
          oldest = c;
        }
        if (clock_live && c->due_tick > g_tick_seq) {
          waiting = waiting || c->seq > g_shown_seq;
          continue;
        }
        if (pick == nullptr || c->seq > pick->seq) {
          pick = c;
        }
      }
      if (pick == nullptr || (shown != nullptr && pick->seq < shown->seq)) {
        pick = shown != nullptr ? shown : oldest;
      }
      // Two video frames due at this one paint (the last paint ran long):
      // show the older now; the newer stays due and goes up on the next
      // tick. Anything older than those two is dropped as before.
      if (g_older_first && clock_live && pick != nullptr &&
          pick->seq > g_shown_seq && pick->serial != 0) {
        PaceSlot* older = nullptr;
        for (gint i = 0; i < PACE_SLOTS; i++) {
          PaceSlot* c = &g_slot[i];
          if (!c->valid || c->fw != w || c->fh != h || c == pick ||
              c->due_tick > g_tick_seq || c->seq <= g_shown_seq ||
              c->seq >= pick->seq || c->serial == 0 ||
              c->serial <= g_shown_serial || c->serial >= pick->serial) {
            continue;
          }
          if (older == nullptr || c->seq > older->seq) {
            older = c;
          }
        }
        if (older != nullptr) {
          pick = older;
          add(&g_pace_deferred, 1);
        }
      }
      if (g_trace && pick != nullptr) {
        g_printerr("pace paint t=%" G_GINT64_FORMAT " tick=%" G_GINT64_FORMAT
                   " seq=%" G_GINT64_FORMAT " video=%" G_GINT64_FORMAT
                   " was=%" G_GINT64_FORMAT "%s\n",
                   g_get_monotonic_time() / 1000, g_tick_seq, pick->seq,
                   pick->serial, g_shown_seq, waiting ? " (newer waits)" : "");
      }
      if (pick != nullptr) {
        pixels = pick->data;
        cw = pick->cw;
        ch = pick->ch;
        if (waiting && pick == shown) {
          add(&g_pace_held_back, 1);
        }
        // Two video frames due at this one paint: the older is dropped.
        for (gint i = 0; i < PACE_SLOTS; i++) {
          PaceSlot* c = &g_slot[i];
          if (c->valid && c != pick && c->seq > g_shown_seq &&
              c->seq < pick->seq && c->serial != 0 &&
              c->serial != pick->serial && c->serial != g_shown_serial) {
            add(&g_pace_double_due, 1);
          }
        }
        g_shown_seq = pick->seq;
        if (pick->serial != 0 && pick->serial != g_shown_serial) {
          gint64 refresh = g_tick_refresh_us > 0 ? g_tick_refresh_us : 16667;
          add(&g_pace_shown, 1);
          if (clock_live && g_tick_seq > pick->due_tick) {
            add(&g_pace_late, 1);
          }
          if (g_shown_serial != 0 && pick->serial > g_shown_serial + 1) {
            add(&g_pace_skipped, pick->serial - g_shown_serial - 1);
          }
          gint64 held = g_tick_frame_time - g_shown_frame_time;
          if (g_shown_frame_time != 0 && held > 0) {
            if (held > G_USEC_PER_SEC) {
              add(&g_pace_gaps, 1);
            } else {
              gint64 n = (held + refresh / 2) / refresh;
              n = CLAMP(n, 1, 4);
              add(&g_pace_hold[n - 1], 1);
              if (held > get(&g_pace_hold_max_us)) {
                __atomic_store_n(&g_pace_hold_max_us, held, __ATOMIC_RELAXED);
              }
            }
          }
          g_shown_serial = pick->serial;
          g_shown_frame_time = g_tick_frame_time;
        }
      }
    }
    g_mutex_unlock(&g_frame_mutex);
    if (is_frame) {
      // The embedder uploading the frame for GDK to draw. The buffer holds
      // |cw|×|ch| pixels (smaller than the frame under the downscale knob).
      GLint ifmt = internalformat;
      gboolean opaque = FALSE;
      if (g_opaque && epoxy_is_desktop_gl()) {
        // No alpha bits → GDK takes its "non-alpha texture" branch and
        // neither uploads its own window surface underneath nor blends.
        ifmt = GL_RGB;
        opaque = TRUE;
      }
      gint64 t0 = g_get_monotonic_time();
      if (cw == w && ch == h) {
        real_tex_image_2d(target, level, ifmt, w, h, border, format, type,
                          pixels);
      } else if (!upload_upscaled(ifmt, w, h, cw, ch, pixels)) {
        // Cannot stretch on this driver: stop shrinking readbacks. This one
        // frame goes up as it is (small, so GDK tiles it).
        g_scale_broken = TRUE;
        g_printerr("watchit: present downscale off (upscale incomplete)\n");
        real_tex_image_2d(target, level, ifmt, cw, ch, border, format, type,
                          pixels);
      }
      gint64 t1 = g_get_monotonic_time();
      add(&g_upload_count, 1);
      add(&g_upload_us, t1 - t0);
      if (opaque) {
        add(&g_opaque_count, 1);
      }
      return;
    }
  }
  real_tex_image_2d(target, level, internalformat, w, h, border, format, type,
                    pixels);
}

gboolean env_off(const gchar* name) {
  const gchar* v = g_getenv(name);
  return v != nullptr && (g_strcmp0(v, "0") == 0 ||
                          g_ascii_strcasecmp(v, "false") == 0 ||
                          g_ascii_strcasecmp(v, "off") == 0);
}

}  // namespace

void present_hooks_install(void) {
  static gsize once = 0;
  if (!g_once_init_enter(&once)) {
    return;
  }
  GdkDisplay* display = gdk_display_get_default();
  if (display == nullptr || !GDK_IS_X11_DISPLAY(display)) {
    // Only X11 takes the CPU round trip this instruments.
    g_once_init_leave(&once, 1);
    return;
  }
  if (env_off("WATCHIT_PRESENT_HOOKS")) {
    g_printerr("watchit: present hooks off (WATCHIT_PRESENT_HOOKS)\n");
    g_once_init_leave(&once, 1);
    return;
  }
  const gchar* scale = g_getenv("WATCHIT_PRESENT_DOWNSCALE");
  if (scale != nullptr) {
    g_downscale = CLAMP(atoi(scale), 1, 4);
  }
  // On by default: measured on the Mint box at 3840×2016 it is the whole
  // judder (GTK thread ~80 ms per painted frame with GDK's alpha branch,
  // ~9 ms without), and the picture is identical.
  g_opaque = !env_off("WATCHIT_PRESENT_OPAQUE");
  g_trace = g_strcmp0(g_getenv("WATCHIT_PRESENT_TRACE"), "1") == 0;
  const gchar* hold = g_getenv("WATCHIT_PRESENT_HOLD_TICKS");
  if (hold != nullptr && *hold != '\0') {
    g_pace_ticks = CLAMP(atoi(hold), 0, 4);
  }
  g_skip_repeats = !env_off("WATCHIT_PRESENT_SKIP_REPEATS");
  g_older_first = !env_off("WATCHIT_PRESENT_OLDER_FIRST");

  g_mutex_lock(&g_resolve_mutex);
  g_orig_read = epoxy_glReadPixels;
  g_orig_tex = epoxy_glTexImage2D;
  epoxy_glReadPixels = hook_read_pixels;
  epoxy_glTexImage2D = hook_tex_image_2d;
  g_installed = TRUE;
  g_mutex_unlock(&g_resolve_mutex);
  g_printerr(
      "watchit: present hooks on · downscale %d · opaque %d · hold ticks %d"
      " · skip repeats %d · older first %d\n",
      g_downscale, g_opaque ? 1 : 0, g_pace_ticks, g_skip_repeats ? 1 : 0,
      g_older_first ? 1 : 0);
  g_once_init_leave(&once, 1);
}

void present_hooks_get_stats(PresentHookStats* out) {
  out->installed = g_installed;
  out->downscale = g_downscale;
  out->opaque = g_opaque;
  out->readback_count = get(&g_readback_count);
  out->wait_us_total = get(&g_wait_us);
  out->copy_us_total = get(&g_copy_us);
  out->upload_count = get(&g_upload_count);
  out->upload_us_total = get(&g_upload_us);
  out->scaled_count = get(&g_scaled_count);
  out->opaque_count = get(&g_opaque_count);
  g_mutex_lock(&g_frame_mutex);
  out->pace_ticks = g_installed ? g_pace_ticks : 0;
  out->pace_active = g_installed && g_pace_ticks > 0 && g_pace_outputs > 0;
  for (gint i = 0; i < 4; i++) {
    out->pace_hold[i] = get(&g_pace_hold[i]);
  }
  out->pace_gaps = get(&g_pace_gaps);
  out->pace_hold_max_us = get(&g_pace_hold_max_us);
  out->pace_shown = get(&g_pace_shown);
  out->pace_held_back = get(&g_pace_held_back);
  out->pace_late = get(&g_pace_late);
  out->pace_skipped = get(&g_pace_skipped);
  out->pace_ready_early = get(&g_pace_ready_early);
  out->pace_ready_just = get(&g_pace_ready_just);
  out->pace_ready_late = get(&g_pace_ready_late);
  out->pace_double_due = get(&g_pace_double_due);
  out->pace_overwritten = get(&g_pace_overwritten);
  out->pace_held_ticks = get(&g_pace_held_ticks);
  out->pace_skip_repeats = g_skip_repeats;
  out->pace_deferred = get(&g_pace_deferred);
  out->pace_not_drawn = get(&g_pace_not_drawn);
  out->pace_ui_only = get(&g_pace_ui_only);
  out->pace_older_first = g_older_first;
  out->frame_width = g_frame_w;
  out->frame_height = g_frame_h;
  out->copy_width = g_copy_w;
  out->copy_height = g_copy_h;
  g_mutex_unlock(&g_frame_mutex);
}

gboolean present_hooks_pacing(void) {
  return g_installed && g_pace_ticks > 0;
}

void present_hooks_pace_output(gboolean added) {
  g_mutex_lock(&g_frame_mutex);
  g_pace_outputs = MAX(g_pace_outputs + (added ? 1 : -1), 0);
  if (added) {
    gint64* all[] = {&g_pace_hold[0],     &g_pace_hold[1],    &g_pace_hold[2],
                     &g_pace_hold[3],     &g_pace_gaps,       &g_pace_hold_max_us,
                     &g_pace_shown,       &g_pace_held_back,  &g_pace_late,
                     &g_pace_skipped,     &g_pace_ready_early,
                     &g_pace_ready_just,  &g_pace_ready_late,
                     &g_pace_double_due,  &g_pace_overwritten,
                     &g_pace_held_ticks,  &g_pace_deferred,
                     &g_pace_not_drawn,   &g_pace_ui_only};
    for (gint64* slot : all) {
      __atomic_store_n(slot, 0, __ATOMIC_RELAXED);
    }
    g_shown_serial = 0;
    g_shown_frame_time = 0;
    g_read_serial = 0;
  }
  g_mutex_unlock(&g_frame_mutex);
}

gboolean present_hooks_trace(void) {
  return g_trace;
}

gint64 present_hooks_tick_seq(void) {
  return get(&g_tick_seq);
}

void present_hooks_note_video(gint64 serial, gint64 publish_tick) {
  g_mutex_lock(&g_frame_mutex);
  g_note_serial = serial;
  g_note_pub_tick = publish_tick;
  g_mutex_unlock(&g_frame_mutex);
}

gint present_hooks_tick(gint64 frame_time, gint64 refresh_us) {
  gint result = PRESENT_TICK_NONE;
  g_mutex_lock(&g_frame_mutex);
  gboolean new_tick = frame_time != g_tick_frame_time;
  if (new_tick) {
    // (Every output has a tick callback; count the tick once.)
    add(&g_tick_seq, 1);
  }
  g_tick_wall_us = g_get_monotonic_time();
  g_tick_frame_time = frame_time;
  if (refresh_us > 0) {
    g_tick_refresh_us = refresh_us;
  }
  if (g_installed && g_pace_ticks > 0 && g_pace_outputs > 0 &&
      g_last_in_slot) {
    gboolean due = FALSE, waiting = FALSE;
    for (gint i = 0; i < PACE_SLOTS; i++) {
      if (g_slot[i].valid && g_slot[i].seq > g_shown_seq) {
        if (g_slot[i].due_tick <= g_tick_seq) {
          due = TRUE;
        } else {
          waiting = TRUE;
        }
      }
    }
    if (due) {
      result = PRESENT_TICK_DRAW;
    } else if (waiting && g_skip_repeats) {
      result = PRESENT_TICK_HOLD;
      if (new_tick) {
        add(&g_pace_held_ticks, 1);
      }
    }
  }
  g_mutex_unlock(&g_frame_mutex);
  return result;
}
