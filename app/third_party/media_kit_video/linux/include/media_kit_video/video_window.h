// W@tch: mpv draws the picture into an X11 window of its own.
//
// The window is a child of the Flutter toplevel, stacked above the Flutter
// view. mpv is given its id (`--wid`) and renders and swaps there itself, so
// video frames never pass through the Flutter raster or the GTK paint.
// Flutter's controls show through rectangular cut-outs in the window's shape
// (X Shape extension). The window takes no pointer input, so every mouse
// event goes to Flutter as before.
//
// All functions must be called on the GTK main thread.

#ifndef VIDEO_WINDOW_H_
#define VIDEO_WINDOW_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Whether a video window can be created (X11 display).
gboolean video_window_supported(FlView* view);

// Creates a window with nothing visible. Returns its X id, 0 on failure.
gint64 video_window_create(FlView* view);

// Places the window. Coordinates are physical pixels relative to the Flutter
// view. `holes` holds `hole_count` rectangles (x, y, w, h each, same
// coordinate space) that are cut out of the window. A window with no visible
// area left shows nothing.
void video_window_update(FlView* view,
                         gint64 xid,
                         gboolean visible,
                         gint x,
                         gint y,
                         gint width,
                         gint height,
                         const gint* holes,
                         gint hole_count);

void video_window_destroy(FlView* view, gint64 xid);

#endif  // VIDEO_WINDOW_H_
