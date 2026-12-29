#include "window_placement.h"

#include <algorithm>

namespace {

#ifndef SPRIG_PLACEMENT_KEY
#define SPRIG_PLACEMENT_KEY L"Software\\Embedded Inc\\Sprig"
#endif

constexpr const wchar_t kKey[] = SPRIG_PLACEMENT_KEY;
constexpr const wchar_t kValue[] = L"WindowPlacement";

// Height of the strip at the top of the window that has to be on a monitor for
// the window to be dragged, and how much of its width.
constexpr LONG kGrabHeight = 32;
constexpr LONG kGrabWidth = 100;

// Stored as is in the registry. Physical pixels in screen coordinates, which
// are negative on monitors left of or above the primary one.
struct Placement {
  LONG left;
  LONG top;
  LONG right;
  LONG bottom;
  LONG maximized;
};

MONITORINFO InfoOf(HMONITOR monitor) {
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  GetMonitorInfo(monitor, &info);
  return info;
}

// Whether enough of the title bar of a window at |rect| is on a monitor.
bool CanBeGrabbed(const RECT& rect) {
  const RECT strip = {rect.left, rect.top, rect.right, rect.top + kGrabHeight};
  HMONITOR monitor = MonitorFromRect(&strip, MONITOR_DEFAULTTONULL);
  if (!monitor) {
    return false;
  }
  const RECT work = InfoOf(monitor).rcWork;
  RECT seen;
  return IntersectRect(&seen, &strip, &work) &&
         seen.right - seen.left >= kGrabWidth &&
         seen.bottom - seen.top >= kGrabHeight / 2;
}

// Moves |rect| into the work area of the nearest monitor, shrinking it if it
// doesn't fit.
RECT MovedOntoMonitor(const RECT& rect) {
  const RECT work =
      InfoOf(MonitorFromRect(&rect, MONITOR_DEFAULTTONEAREST)).rcWork;
  const LONG width = std::min(rect.right - rect.left, work.right - work.left);
  const LONG height = std::min(rect.bottom - rect.top, work.bottom - work.top);
  const LONG left = std::clamp(rect.left, work.left, work.right - width);
  const LONG top = std::clamp(rect.top, work.top, work.bottom - height);
  return {left, top, left + width, top + height};
}

}  // namespace

void SaveWindowPlacement(HWND window) {
  WINDOWPLACEMENT now{};
  now.length = sizeof(now);
  if (!GetWindowPlacement(window, &now)) {
    return;
  }
  const bool minimized = IsIconic(window);
  const bool maximized =
      minimized ? (now.flags & WPF_RESTORETOMAXIMIZED) != 0 : IsZoomed(window);

  RECT rect;
  if (!minimized && !maximized) {
    // Unlike the placement, this is right for a window snapped to a side.
    GetWindowRect(window, &rect);
  } else {
    // The size to go back to, relative to the work area of its monitor.
    rect = now.rcNormalPosition;
    HMONITOR monitor = MonitorFromRect(&rect, MONITOR_DEFAULTTONEAREST);
    const MONITORINFO info = InfoOf(monitor);
    OffsetRect(&rect, info.rcWork.left - info.rcMonitor.left,
               info.rcWork.top - info.rcMonitor.top);
    // A window dragged to the top of another monitor is maximized there, but
    // still goes back to the first one. Remember the one it is seen on.
    HMONITOR seen_on = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
    if (!minimized && seen_on != monitor) {
      const RECT to = InfoOf(seen_on).rcWork;
      OffsetRect(&rect, to.left - info.rcWork.left, to.top - info.rcWork.top);
      rect = MovedOntoMonitor(rect);
    }
  }

  const Placement saved = {rect.left, rect.top, rect.right, rect.bottom,
                           maximized ? 1 : 0};
  RegSetKeyValue(HKEY_CURRENT_USER, kKey, kValue, REG_BINARY, &saved,
                 sizeof(saved));
}

bool RestoreWindowPlacement(HWND window) {
  Placement saved{};
  DWORD size = sizeof(saved);
  if (RegGetValue(HKEY_CURRENT_USER, kKey, kValue, RRF_RT_REG_BINARY, nullptr,
                  &saved, &size) != ERROR_SUCCESS ||
      size != sizeof(saved)) {
    return false;
  }
  RECT rect = {saved.left, saved.top, saved.right, saved.bottom};
  if (rect.right <= rect.left || rect.bottom <= rect.top) {
    return false;
  }
  if (!CanBeGrabbed(rect)) {
    rect = MovedOntoMonitor(rect);
  }
  // Moving to a monitor with another scale resizes the window to suit it
  // (WM_DPICHANGED), so set the size again once it is there.
  for (int i = 0; i < 2; i++) {
    SetWindowPos(window, nullptr, rect.left, rect.top, rect.right - rect.left,
                 rect.bottom - rect.top, SWP_NOZORDER | SWP_NOACTIVATE);
  }
  return saved.maximized != 0;
}
