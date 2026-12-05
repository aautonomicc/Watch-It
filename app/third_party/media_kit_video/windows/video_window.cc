// W@tch: see video_window.h.

#include "video_window.h"

#include <set>

namespace media_kit_video {

namespace {

const wchar_t kClassName[] = L"WatchItVideoWindow";

std::set<HWND> g_windows;

LRESULT CALLBACK VideoWindowProc(HWND hwnd,
                                 UINT message,
                                 WPARAM wparam,
                                 LPARAM lparam) {
  switch (message) {
    case WM_NCHITTEST:
      // Belt and braces with WS_DISABLED: never the target of the mouse.
      return HTTRANSPARENT;
    case WM_ERASEBKGND: {
      RECT rect;
      ::GetClientRect(hwnd, &rect);
      ::FillRect(reinterpret_cast<HDC>(wparam), &rect,
                 static_cast<HBRUSH>(::GetStockObject(BLACK_BRUSH)));
      return 1;
    }
    default:
      return ::DefWindowProc(hwnd, message, wparam, lparam);
  }
}

void RegisterWindowClass() {
  static bool registered = false;
  if (registered) return;
  WNDCLASSW wc = {};
  wc.lpfnWndProc = VideoWindowProc;
  wc.hInstance = ::GetModuleHandle(nullptr);
  wc.lpszClassName = kClassName;
  wc.hbrBackground = static_cast<HBRUSH>(::GetStockObject(BLACK_BRUSH));
  ::RegisterClassW(&wc);
  registered = true;
}

// mpv creates its own window inside ours, on a thread of its own. Keep it
// disabled too, so it can never take the mouse or the keyboard focus.
BOOL CALLBACK DisableChild(HWND child, LPARAM) {
  if (::IsWindowEnabled(child)) ::EnableWindow(child, FALSE);
  return TRUE;
}

}  // namespace

int64_t VideoWindowCreate(HWND view) {
  if (view == nullptr) return 0;
  HWND top = ::GetAncestor(view, GA_ROOT);
  if (top == nullptr || top == view) return 0;
  RegisterWindowClass();
  // The Flutter view must not paint over its sibling above it.
  const LONG_PTR view_style = ::GetWindowLongPtr(view, GWL_STYLE);
  if ((view_style & WS_CLIPSIBLINGS) == 0) {
    ::SetWindowLongPtr(view, GWL_STYLE, view_style | WS_CLIPSIBLINGS);
  }
  HWND hwnd = ::CreateWindowExW(
      WS_EX_NOACTIVATE | WS_EX_NOPARENTNOTIFY, kClassName, L"",
      WS_CHILD | WS_DISABLED | WS_CLIPCHILDREN | WS_CLIPSIBLINGS, 0, 0, 16, 16,
      top, nullptr, ::GetModuleHandle(nullptr), nullptr);
  if (hwnd == nullptr) return 0;
  g_windows.insert(hwnd);
  return static_cast<int64_t>(reinterpret_cast<intptr_t>(hwnd));
}

void VideoWindowUpdate(HWND view,
                       int64_t id,
                       bool visible,
                       int x,
                       int y,
                       int width,
                       int height,
                       const std::vector<int>& holes) {
  HWND hwnd = reinterpret_cast<HWND>(static_cast<intptr_t>(id));
  if (g_windows.count(hwnd) == 0 || view == nullptr) return;
  HWND top = ::GetAncestor(view, GA_ROOT);
  if (top == nullptr) return;

  HRGN region = nullptr;
  bool show = false;
  if (visible && width > 0 && height > 0) {
    region = ::CreateRectRgn(0, 0, width, height);
    for (size_t i = 0; i + 3 < holes.size(); i += 4) {
      const int hx = holes[i] - x;
      const int hy = holes[i + 1] - y;
      HRGN hole = ::CreateRectRgn(hx, hy, hx + holes[i + 2], hy + holes[i + 3]);
      ::CombineRgn(region, region, hole, RGN_DIFF);
      ::DeleteObject(hole);
    }
    RECT box;
    show = ::GetRgnBox(region, &box) != NULLREGION;
  }

  if (show) {
    // The Flutter view's origin inside the top-level window's client area.
    POINT origin = {0, 0};
    ::MapWindowPoints(view, top, &origin, 1);
    // The system owns the region after this call.
    ::SetWindowRgn(hwnd, region, TRUE);
    region = nullptr;
    ::SetWindowPos(hwnd, HWND_TOP, origin.x + x, origin.y + y, width, height,
                   SWP_NOACTIVATE | SWP_SHOWWINDOW);
    ::EnumChildWindows(hwnd, DisableChild, 0);
  } else {
    ::ShowWindow(hwnd, SW_HIDE);
  }
  if (region != nullptr) ::DeleteObject(region);
}

void VideoWindowDestroy(int64_t id) {
  HWND hwnd = reinterpret_cast<HWND>(static_cast<intptr_t>(id));
  if (g_windows.erase(hwnd) == 0) return;
  ::DestroyWindow(hwnd);
}

}  // namespace media_kit_video
