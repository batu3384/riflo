#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kWindowTitle[] = L"Riflo";
constexpr wchar_t kSingleInstanceMutexName[] = L"Local\\RifloGuiSingleInstance";

void FocusExistingInstance() {
  HWND existing = FindWindowW(nullptr, kWindowTitle);
  if (existing == nullptr) {
    return;
  }
  ShowWindow(existing, SW_SHOW);
  if (IsIconic(existing)) {
    ShowWindow(existing, SW_RESTORE);
  }
  BringWindowToTop(existing);
  SetForegroundWindow(existing);
}

void EnablePerMonitorV2DpiAwareness() {
  // Manifest zaten PerMonitorV2 declare eder; explicit fallback runner manifesti
  // embed edilmeden calistirilen debug senaryolarinda double-scaling'i engeller.
  HMODULE user32 = GetModuleHandleW(L"user32.dll");
  if (user32 == nullptr) {
    return;
  }
  using SetProcessDpiAwarenessContextFn =
      BOOL(WINAPI*)(DPI_AWARENESS_CONTEXT);
  auto set_context =
      reinterpret_cast<SetProcessDpiAwarenessContextFn>(
          GetProcAddress(user32, "SetProcessDpiAwarenessContext"));
  if (set_context != nullptr) {
    set_context(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  EnablePerMonitorV2DpiAwareness();

  // Tek instance: mutex proses boyunca bilinçli kapatılmaz. İkinci instance
  // mevcut gizli/minimize pencereyi geri açıp hemen çıkar (winapp parity).
  HANDLE instance_mutex =
      CreateMutexW(nullptr, TRUE, kSingleInstanceMutexName);
  if (instance_mutex != nullptr && GetLastError() == ERROR_ALREADY_EXISTS) {
    CloseHandle(instance_mutex);
    FocusExistingInstance();
    return EXIT_SUCCESS;
  }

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
  Win32Window::Point origin(Win32Window::kCenteredPosition,
                            Win32Window::kCenteredPosition);
  // Logical client hedefi. 1120x720 minimumun uzerinde; sidebar + library
  // filter chipleri 125% DPI'da truncate olmadan acilir.
  Win32Window::Size size(1280, 800);
  if (!window.Create(kWindowTitle, origin, size)) {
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
