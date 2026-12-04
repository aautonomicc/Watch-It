// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "include/media_kit_video/texture_gl.h"

#include <epoxy/gl.h>
#include <epoxy/egl.h>

// EGLImage extension function pointers
typedef EGLImageKHR (*PFNEGLCREATEIMAGEKHRPROC)(EGLDisplay dpy, EGLContext ctx, EGLenum target, EGLClientBuffer buffer, const EGLint *attrib_list);
typedef EGLBoolean (*PFNEGLDESTROYIMAGEKHRPROC)(EGLDisplay dpy, EGLImageKHR image);
typedef void (*PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)(GLenum target, GLeglImageOES image);

// Define the extension functions
#ifndef eglCreateImageKHR
static PFNEGLCREATEIMAGEKHRPROC eglCreateImageKHR = NULL;
#endif
#ifndef eglDestroyImageKHR
static PFNEGLDESTROYIMAGEKHRPROC eglDestroyImageKHR = NULL;
#endif
#ifndef glEGLImageTargetTexture2DOES
static PFNGLEGLIMAGETARGETTEXTURE2DOESPROC glEGLImageTargetTexture2DOES = NULL;
#endif

static void init_egl_image_extensions() {
  static gboolean initialized = FALSE;
  if (!initialized) {
    eglCreateImageKHR = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    eglDestroyImageKHR = (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
    glEGLImageTargetTexture2DOES = (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    initialized = TRUE;
  }
}

struct _TextureGL {
  FlTextureGL parent_instance;
  guint32 name;              // Flutter's texture name
  guint32 fbo;               // mpv's FBO
  guint32 mpv_texture;       // mpv's texture
  EGLImageKHR egl_image;     // EGLImage for sharing between contexts
  guint32 current_width;
  guint32 current_height;
  VideoOutput* video_output;
};

G_DEFINE_TYPE(TextureGL, texture_gl, fl_texture_gl_get_type())

static void texture_gl_init(TextureGL* self) {
  self->name = 0;
  self->fbo = 0;
  self->mpv_texture = 0;
  self->egl_image = EGL_NO_IMAGE_KHR;
  self->current_width = 1;
  self->current_height = 1;
  self->video_output = NULL;
}

static void texture_gl_dispose(GObject* object) {
  TextureGL* self = TEXTURE_GL(object);
  VideoOutput* video_output = self->video_output;
  
  // Save current context
  EGLDisplay current_display = eglGetCurrentDisplay();
  EGLContext current_context = eglGetCurrentContext();
  EGLSurface current_draw = eglGetCurrentSurface(EGL_DRAW);
  EGLSurface current_read = eglGetCurrentSurface(EGL_READ);
  
  // Clean up Flutter's texture (in Flutter's context)
  if (self->name != 0) {
    glDeleteTextures(1, &self->name);
    self->name = 0;
  }
  
  // Clean up EGLImage
  if (self->egl_image != EGL_NO_IMAGE_KHR && video_output != NULL) {
    EGLDisplay egl_display = video_output_get_egl_display(video_output);
    eglDestroyImageKHR(egl_display, self->egl_image);
    self->egl_image = EGL_NO_IMAGE_KHR;
  }
  
  // Clean up mpv's OpenGL resources (in mpv's isolated context)
  if (video_output != NULL) {
    EGLDisplay egl_display = video_output_get_egl_display(video_output);
    EGLContext egl_context = video_output_get_egl_context(video_output);
    
    if (egl_context != EGL_NO_CONTEXT) {
      eglMakeCurrent(egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, egl_context);
      
      if (self->mpv_texture != 0) {
        glDeleteTextures(1, &self->mpv_texture);
        self->mpv_texture = 0;
      }
      if (self->fbo != 0) {
        glDeleteFramebuffers(1, &self->fbo);
        self->fbo = 0;
      }
      
      // Restore previous context
      eglMakeCurrent(current_display, current_draw, current_read, current_context);
    }
  }
  
  self->current_width = 1;
  self->current_height = 1;
  self->video_output = NULL;
  G_OBJECT_CLASS(texture_gl_parent_class)->dispose(object);
}

static void texture_gl_class_init(TextureGLClass* klass) {
  FL_TEXTURE_GL_CLASS(klass)->populate = texture_gl_populate_texture;
  G_OBJECT_CLASS(klass)->dispose = texture_gl_dispose;
}

TextureGL* texture_gl_new(VideoOutput* video_output) {
  init_egl_image_extensions();
  TextureGL* self = TEXTURE_GL(g_object_new(texture_gl_get_type(), NULL));
  self->video_output = video_output;
  return self;
}

gboolean texture_gl_populate_texture(FlTextureGL* texture,
                                     guint32* target,
                                     guint32* name,
                                     guint32* width,
                                     guint32* height,
                                     GError** error) {
  TextureGL* self = TEXTURE_GL(texture);
  VideoOutput* video_output = self->video_output;

  gint32 required_width = (guint32)video_output_get_width(video_output);
  gint32 required_height = (guint32)video_output_get_height(video_output);
  
  if (required_width > 0 && required_height > 0) {
    gboolean first_frame = self->name == 0 || self->fbo == 0 || self->mpv_texture == 0;
    gboolean resize = self->current_width != required_width ||
                      self->current_height != required_height;
    
    if (first_frame || resize) {
      // Save Flutter's current EGL context
      EGLDisplay flutter_display = eglGetCurrentDisplay();
      EGLContext flutter_context = eglGetCurrentContext();
      EGLSurface flutter_draw = eglGetCurrentSurface(EGL_DRAW);
      EGLSurface flutter_read = eglGetCurrentSurface(EGL_READ);
      
      EGLDisplay egl_display = video_output_get_egl_display(video_output);
      EGLContext egl_context = video_output_get_egl_context(video_output);
      
      // Switch to mpv's isolated context to create/resize mpv's texture and FBO
      eglMakeCurrent(egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, egl_context);
      
      // Free previous resources in mpv's context
      if (!first_frame) {
        glDeleteTextures(1, &self->mpv_texture);
        glDeleteFramebuffers(1, &self->fbo);
        if (self->egl_image != EGL_NO_IMAGE_KHR) {
          eglDestroyImageKHR(egl_display, self->egl_image);
        }
      }
      
      // Create mpv's FBO and texture
      glGenFramebuffers(1, &self->fbo);
      glBindFramebuffer(GL_FRAMEBUFFER, self->fbo);
      
      glGenTextures(1, &self->mpv_texture);
      glBindTexture(GL_TEXTURE_2D, self->mpv_texture);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
      glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, required_width, required_height,
                   0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
      
      // Attach mpv's texture to FBO
      glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                             GL_TEXTURE_2D, self->mpv_texture, 0);
      
      // Create EGLImage from mpv's texture
      EGLint egl_image_attribs[] = { EGL_NONE };
      self->egl_image = eglCreateImageKHR(
          egl_display,
          egl_context,
          EGL_GL_TEXTURE_2D_KHR,
          (EGLClientBuffer)(guintptr)self->mpv_texture,
          egl_image_attribs);
      
      glBindFramebuffer(GL_FRAMEBUFFER, 0);
      glBindTexture(GL_TEXTURE_2D, 0);
      
      // Flush to ensure mpv's texture is ready
      glFlush();
      
      // Switch back to Flutter's context to create/update Flutter's texture
      eglMakeCurrent(flutter_display, flutter_draw, flutter_read, flutter_context);
      
      // Free previous Flutter texture
      if (!first_frame && self->name != 0) {
        glDeleteTextures(1, &self->name);
      }
      
      // Create Flutter's texture from EGLImage
      glGenTextures(1, &self->name);
      glBindTexture(GL_TEXTURE_2D, self->name);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
      glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, self->egl_image);
      glBindTexture(GL_TEXTURE_2D, 0);
      
      self->current_width = required_width;
      self->current_height = required_height;
      
      // Notify Flutter about dimension change
      video_output_notify_texture_update(video_output);
      
      // Flutter's context is already current, so we're ready to render
    }
    
    // W@tch display lock: take a video frame only when the frame clock
    // released one (see video_output.cc). A Flutter frame drawn for the UI
    // alone leaves the texture as it is.
    gboolean display_lock = video_output_get_display_lock(video_output);
    gint64 release_seq =
        display_lock ? video_output_lock_take(video_output) : -1;
    gboolean forced = first_frame || resize;
    gboolean locked_new_frame = FALSE;
    gboolean do_render = TRUE;
    if (display_lock) {
      if (release_seq == 0 && !forced) {
        do_render = FALSE;
      } else {
        locked_new_frame =
            (mpv_render_context_update(
                 video_output_get_render_context(video_output)) &
             MPV_RENDER_UPDATE_FRAME) != 0;
        if (!locked_new_frame && !forced) {
          do_render = FALSE;  // nothing new from mpv after all
        }
      }
    }
    if (do_render) {
    // Save Flutter's current context
    gint64 populate_t0 = g_get_monotonic_time();
    EGLDisplay flutter_display = eglGetCurrentDisplay();
    EGLContext flutter_context = eglGetCurrentContext();
    EGLSurface flutter_draw = eglGetCurrentSurface(EGL_DRAW);
    EGLSurface flutter_read = eglGetCurrentSurface(EGL_READ);
    
    EGLDisplay egl_display = video_output_get_egl_display(video_output);
    EGLContext egl_context = video_output_get_egl_context(video_output);
    mpv_render_context* render_context = video_output_get_render_context(video_output);
    
    // Switch to mpv's isolated context for rendering
    eglMakeCurrent(egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, egl_context);
    
    // Bind mpv's FBO
    glBindFramebuffer(GL_FRAMEBUFFER, self->fbo);
    
    // Render mpv frame to mpv's texture.
    //
    // This runs on Flutter's RASTER thread (FlTextureGL populate). By default
    // mpv_render_context_render() renders ahead and then BLOCKS until the
    // frame's display time — up to `video-timing-offset` (50 ms stock) —
    // which was designed for embedders that swap right after rendering.
    // Inside Flutter it parked the raster thread for most of every frame
    // interval, so UI frames and the video's own present slipped past vsyncs
    // (jerky playback on real desktops, 2026-11-08). BLOCK_FOR_TARGET_TIME=0
    // returns immediately; the frame is composited at Flutter's next vsync.
    // video_output.cc shrinks `video-timing-offset` to match that pipeline
    // so A/V sync stays centred on the target instead of running early.
    mpv_opengl_fbo fbo{(gint32)self->fbo, required_width, required_height, 0};
    int flip_y = 0;
    int block_for_target_time =
        video_output_get_block_for_target_time(video_output);
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
        {MPV_RENDER_PARAM_FLIP_Y, &flip_y},
        {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block_for_target_time},
        {MPV_RENDER_PARAM_INVALID, NULL},
    };
    // W@tch: populate also runs for Flutter frames that only redraw the UI;
    // ask mpv whether this render will take a new video frame, for the
    // frame-hold counters.
    gboolean new_frame =
        display_lock
            ? locked_new_frame
            : (mpv_render_context_update(render_context) &
               MPV_RENDER_UPDATE_FRAME) != 0;
    gint64 render_t0 = g_get_monotonic_time();
    mpv_render_context_render(render_context, params);
    gint64 render_t1 = g_get_monotonic_time();
    
    // Unbind FBO
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    
    // Flush to ensure rendering is complete
    glFlush();
    
    // Restore Flutter's context
    eglMakeCurrent(flutter_display, flutter_draw, flutter_read, flutter_context);
    // W@tch: feed the playback-stats counters (render time vs the whole
    // populate incl. both context switches and the flush).
    video_output_note_populate(video_output, render_t1 - render_t0,
                               g_get_monotonic_time() - populate_t0);
    gint64 frame_stamp = video_output_update_stamp(video_output);
    // W@tch display lock: the frame is in the texture and mpv is free to
    // prepare the next one; now hold Flutter's frame back so that it ends
    // at the aim point. (Sleeping BEFORE the render kept mpv waiting for
    // it: with a two-refresh aim each frame took three refreshes and a
    // 30 fps video played at 20, 2026-12-04.)
    if (locked_new_frame) {
      video_output_lock_before_render(video_output, release_seq);
    }
    // Note the new frame for the hold counters only AFTER the lock's sleep:
    // noted before it, the GTK paint of the PREVIOUS frame (which happens
    // during the sleep) took this frame's stamp, and the Hold row then
    // counted frames wrongly whenever the lock was on (the test3 card:
    // 1083 frames counted of 1328 released, a third of them at 4x+).
    if (new_frame) {
      video_output_note_new_frame_at(video_output, frame_stamp);
    }
    }  // do_render
  }
  
  *target = GL_TEXTURE_2D;
  *name = self->name;
  *width = self->current_width;
  *height = self->current_height;
  
  if (self->name == 0) {
    // First frame not yet available - create dummy texture in Flutter's context
    glGenTextures(1, &self->name);
    glBindTexture(GL_TEXTURE_2D, self->name);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glBindTexture(GL_TEXTURE_2D, 0);
    *name = self->name;
    *width = 1;
    *height = 1;
  }
  
  return TRUE;
}