// W@tch: mpv draws the picture into a window of its own (Windows).
//
// The Windows twin of linux/video_window.cc. The window is a child of the
// top-level window, stacked above the Flutter view. mpv is given its handle
// (`--wid`) and renders and presents there itself (its own D3D11 swap
// chain), so video frames never pass through the Flutter raster. Flutter's
// controls show through rectangular cut-outs in the window's region. The
// window is disabled, so mouse input falls through to the Flutter view.
//
// All functions must be called on the platform (UI) thread.

#ifndef VIDEO_WINDOW_H_
#define VIDEO_WINDOW_H_

#include <Windows.h>

#include <cstdint>
#include <vector>

namespace media_kit_video {

// Creates a hidden window above `view`. Returns its handle, 0 on failure.
int64_t VideoWindowCreate(HWND view);

// Places the window. Coordinates are physical pixels relative to the Flutter
// view. `holes` holds rectangles (x, y, w, h each, same coordinate space)
// that are cut out of the window.
void VideoWindowUpdate(HWND view,
                       int64_t id,
                       bool visible,
                       int x,
                       int y,
                       int width,
                       int height,
                       const std::vector<int>& holes);

void VideoWindowDestroy(int64_t id);

}  // namespace media_kit_video

#endif  // VIDEO_WINDOW_H_
