#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

// Opens the window in the middle of the main screen, at the same size as on
// the Mac (1440 x 900), or smaller when the screen has no room for that.
// Sizes here are logical pixels: Win32Window::Create scales them for the
// screen's DPI. The smallest size (1080 x 680) is set from Dart.
static void PlaceWindow(Win32Window::Point* origin, Win32Window::Size* size) {
  RECT work;
  if (!::SystemParametersInfo(SPI_GETWORKAREA, 0, &work, 0)) {
    return;
  }
  const POINT corner = {work.left, work.top};
  const HMONITOR monitor = ::MonitorFromPoint(corner, MONITOR_DEFAULTTOPRIMARY);
  const double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
  const int work_w = static_cast<int>((work.right - work.left) / scale);
  const int work_h = static_cast<int>((work.bottom - work.top) / scale);
  const int left = static_cast<int>(work.left / scale);
  const int top = static_cast<int>(work.top / scale);
  int w = static_cast<int>(size->width);
  int h = static_cast<int>(size->height);
  w = (std::max)(1080, (std::min)(w, work_w * 9 / 10));
  h = (std::max)(680, (std::min)(h, work_h * 9 / 10));
  const int x = (std::max)(0, left + (work_w - w) / 2);
  const int y = (std::max)(0, top + (work_h - h) / 2);
  *size = Win32Window::Size(static_cast<unsigned int>(w),
                            static_cast<unsigned int>(h));
  *origin = Win32Window::Point(static_cast<unsigned int>(x),
                               static_cast<unsigned int>(y));
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1440, 900);
  PlaceWindow(&origin, &size);
  if (!window.Create(L"Wren", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
