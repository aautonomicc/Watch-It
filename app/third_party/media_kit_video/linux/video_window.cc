// W@tch: see include/media_kit_video/video_window.h.

#include "include/media_kit_video/video_window.h"

#include <gdk/gdkx.h>
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/extensions/shape.h>

#include <set>
#include <vector>

namespace {

// Windows that exist, and those with a visible area.
//
// A window is mapped once, when it is created, and is hidden by giving it an
// empty shape. It must not be mapped later: mpv listens for structure events
// on the window it is embedded in, takes a MapNotify for that window as the
// one for its own child window, and then never maps the child (mpv 0.37,
// x11_common.c).
std::set<Window> g_windows;
std::set<Window> g_mapped;
guint g_bypass_timer = 0;
gboolean g_bypass_set = FALSE;

GdkWindow* toplevel_window(FlView* view) {
  GtkWidget* toplevel = gtk_widget_get_toplevel(GTK_WIDGET(view));
  if (toplevel == NULL) return NULL;
  return gtk_widget_get_window(toplevel);
}

gboolean bypass_wanted() {
  const gchar* v = g_getenv("WATCHIT_BYPASS_COMPOSITOR");
  return !(v != NULL && g_strcmp0(v, "0") == 0);
}

// Asks the window manager to skip compositing while a video window is shown
// on a fullscreen toplevel (what plain mpv does for its own window).
void sync_bypass(FlView* view) {
  GdkWindow* top = toplevel_window(view);
  if (top == NULL || !GDK_IS_X11_WINDOW(top)) return;
  const gboolean fullscreen =
      (gdk_window_get_state(top) & GDK_WINDOW_STATE_FULLSCREEN) != 0;
  const gboolean want = bypass_wanted() && fullscreen && !g_mapped.empty();
  if (want == g_bypass_set) return;
  GdkDisplay* display = gdk_window_get_display(top);
  Display* dpy = GDK_DISPLAY_XDISPLAY(display);
  const Atom atom = XInternAtom(dpy, "_NET_WM_BYPASS_COMPOSITOR", False);
  gdk_x11_display_error_trap_push(display);
  if (want) {
    const unsigned long value = 1;
    XChangeProperty(dpy, GDK_WINDOW_XID(top), atom, XA_CARDINAL, 32,
                    PropModeReplace, (const unsigned char*)&value, 1);
  } else {
    XDeleteProperty(dpy, GDK_WINDOW_XID(top), atom);
  }
  gdk_x11_display_error_trap_pop_ignored(display);
  g_bypass_set = want;
}

gboolean bypass_timer_cb(gpointer user_data) {
  if (g_windows.empty()) {
    g_bypass_timer = 0;
    return G_SOURCE_REMOVE;
  }
  FlView* view = FL_VIEW(user_data);
  // Safety net for the mpv quirk described above: map any child window
  // that was left unmapped.
  GdkWindow* top = toplevel_window(view);
  if (top != NULL) {
    GdkDisplay* display = gdk_window_get_display(top);
    Display* dpy = GDK_DISPLAY_XDISPLAY(display);
    gdk_x11_display_error_trap_push(display);
    for (Window win : g_windows) XMapSubwindows(dpy, win);
    XFlush(dpy);
    gdk_x11_display_error_trap_pop_ignored(display);
  }
  sync_bypass(view);
  return G_SOURCE_CONTINUE;
}

}  // namespace

gboolean video_window_supported(FlView* view) {
  GdkWindow* top = toplevel_window(view);
  if (top == NULL || !GDK_IS_X11_WINDOW(top)) return FALSE;
  Display* dpy = GDK_DISPLAY_XDISPLAY(gdk_window_get_display(top));
  int event_base = 0, error_base = 0;
  return XShapeQueryExtension(dpy, &event_base, &error_base) ? TRUE : FALSE;
}

gint64 video_window_create(FlView* view) {
  if (!video_window_supported(view)) return 0;
  GdkWindow* top = toplevel_window(view);
  GdkDisplay* display = gdk_window_get_display(top);
  Display* dpy = GDK_DISPLAY_XDISPLAY(display);
  gdk_x11_display_error_trap_push(display);
  const Window win =
      XCreateSimpleWindow(dpy, GDK_WINDOW_XID(top), 0, 0, 16, 16, 0,
                          BlackPixel(dpy, DefaultScreen(dpy)),
                          BlackPixel(dpy, DefaultScreen(dpy)));
  // No pointer input: the subtree is skipped when the server looks for the
  // window under the pointer, so Flutter keeps receiving every mouse event.
  XShapeCombineRectangles(dpy, win, ShapeInput, 0, 0, NULL, 0, ShapeSet,
                          Unsorted);
  // Nothing visible yet.
  XShapeCombineRectangles(dpy, win, ShapeBounding, 0, 0, NULL, 0, ShapeSet,
                          Unsorted);
  XMapRaised(dpy, win);
  XSync(dpy, False);
  if (gdk_x11_display_error_trap_pop(display) != 0) return 0;
  g_windows.insert(win);
  if (g_bypass_timer == 0) {
    g_bypass_timer = g_timeout_add(250, bypass_timer_cb, view);
  }
  g_message("watchit: video window 0x%lx created", (unsigned long)win);
  return (gint64)win;
}

void video_window_update(FlView* view,
                         gint64 xid,
                         gboolean visible,
                         gint x,
                         gint y,
                         gint width,
                         gint height,
                         const gint* holes,
                         gint hole_count) {
  const Window win = (Window)xid;
  if (g_windows.count(win) == 0) return;
  GdkWindow* top = toplevel_window(view);
  if (top == NULL) return;
  GdkDisplay* display = gdk_window_get_display(top);
  Display* dpy = GDK_DISPLAY_XDISPLAY(display);

  // The Flutter view's origin inside the toplevel, in physical pixels.
  gint ox = 0, oy = 0;
  GtkWidget* toplevel = gtk_widget_get_toplevel(GTK_WIDGET(view));
  gtk_widget_translate_coordinates(GTK_WIDGET(view), toplevel, 0, 0, &ox, &oy);
  const gint scale = gtk_widget_get_scale_factor(GTK_WIDGET(view));
  ox *= scale;
  oy *= scale;

  // The window's visible area: its rectangle minus the holes.
  cairo_region_t* region = NULL;
  if (visible && width > 0 && height > 0) {
    cairo_rectangle_int_t full = {0, 0, width, height};
    region = cairo_region_create_rectangle(&full);
    for (gint i = 0; i < hole_count; i++) {
      cairo_rectangle_int_t hole = {holes[i * 4] - x, holes[i * 4 + 1] - y,
                                    holes[i * 4 + 2], holes[i * 4 + 3]};
      cairo_region_subtract_rectangle(region, &hole);
    }
  }
  const gboolean show = region != NULL && !cairo_region_is_empty(region);

  gdk_x11_display_error_trap_push(display);
  if (show) {
    std::vector<XRectangle> rects;
    const int n = cairo_region_num_rectangles(region);
    for (int i = 0; i < n; i++) {
      cairo_rectangle_int_t r;
      cairo_region_get_rectangle(region, i, &r);
      rects.push_back({(short)r.x, (short)r.y, (unsigned short)r.width,
                       (unsigned short)r.height});
    }
    XMoveResizeWindow(dpy, win, ox + x, oy + y, width, height);
    XShapeCombineRectangles(dpy, win, ShapeBounding, 0, 0, rects.data(),
                            (int)rects.size(), ShapeSet, Unsorted);
    if (g_mapped.insert(win).second) XRaiseWindow(dpy, win);
  } else if (g_mapped.erase(win) > 0) {
    XShapeCombineRectangles(dpy, win, ShapeBounding, 0, 0, NULL, 0, ShapeSet,
                            Unsorted);
  }
  XFlush(dpy);
  gdk_x11_display_error_trap_pop_ignored(display);
  if (region != NULL) cairo_region_destroy(region);
  sync_bypass(view);
}

void video_window_destroy(FlView* view, gint64 xid) {
  const Window win = (Window)xid;
  if (g_windows.erase(win) == 0) return;
  g_mapped.erase(win);
  GdkWindow* top = toplevel_window(view);
  if (top == NULL) return;
  GdkDisplay* display = gdk_window_get_display(top);
  Display* dpy = GDK_DISPLAY_XDISPLAY(display);
  gdk_x11_display_error_trap_push(display);
  XDestroyWindow(dpy, win);
  XFlush(dpy);
  gdk_x11_display_error_trap_pop_ignored(display);
  sync_bypass(view);
  g_message("watchit: video window 0x%lx destroyed", (unsigned long)win);
}
