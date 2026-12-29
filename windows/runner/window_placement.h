#ifndef RUNNER_WINDOW_PLACEMENT_H_
#define RUNNER_WINDOW_PLACEMENT_H_

#include <windows.h>

// Remembers where the window was (monitor, position, size and whether it was
// maximized) between runs, under HKCU\Software\Embedded Inc\Sprig.

// Saves where |window| is now.
void SaveWindowPlacement(HWND window);

// Moves |window|, which must still be hidden, to where it was last time. A
// place that is no longer on any monitor is moved onto the nearest one.
// Returns true if the window should be shown maximized. Without a saved place
// the window stays where it is.
bool RestoreWindowPlacement(HWND window);

#endif  // RUNNER_WINDOW_PLACEMENT_H_
