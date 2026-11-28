#ifndef RUNNER_TRAY_ICON_H_
#define RUNNER_TRAY_ICON_H_

#include <windows.h>

#include <string>

// Native notification-area icon. The top-level window receives
// kCallbackMessage for mouse input and WM_COMMAND for menu actions.
class TrayIcon {
 public:
  static constexpr UINT kCallbackMessage = WM_APP + 1;
  static constexpr UINT_PTR kCommandShow = 1001;
  static constexpr UINT_PTR kCommandExit = 1002;

  TrayIcon() = default;
  ~TrayIcon();

  TrayIcon(const TrayIcon&) = delete;
  TrayIcon& operator=(const TrayIcon&) = delete;

  bool Create(HWND owner);
  void Remove();
  void ShowContextMenu();
  void SetStatusText(const std::wstring& text);

 private:
  HWND owner_ = nullptr;
  bool created_ = false;
  std::wstring status_text_ = L"Status: Ready";
};

#endif  // RUNNER_TRAY_ICON_H_
