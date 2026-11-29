#ifndef RUNNER_TRAY_ICON_H_
#define RUNNER_TRAY_ICON_H_

#include <windows.h>

#include <string>

// Native notification-area icon. The top-level window receives
// kCallbackMessage for mouse input and WM_COMMAND for menu actions.
class TrayIcon {
 public:
  enum class State { off, ready, controlled };

  static constexpr UINT kCallbackMessage = WM_APP + 1;
  static constexpr UINT_PTR kCommandShow = 1001;
  static constexpr UINT_PTR kCommandExit = 1002;
  static constexpr UINT_PTR kCommandDisconnectAll = 1003;

  TrayIcon() = default;
  ~TrayIcon();

  TrayIcon(const TrayIcon&) = delete;
  TrayIcon& operator=(const TrayIcon&) = delete;

  bool Create(HWND owner);
  void Remove();
  void ShowContextMenu();
  void SetStatusText(const std::wstring& text);
  void SetMenuLabels(const std::wstring& show, const std::wstring& exit,
                     const std::wstring& disconnect_all);
  void SetState(State state);

 private:
  void UpdateIcon();

  HWND owner_ = nullptr;
  bool created_ = false;
  std::wstring status_text_ = L"Status: Ready";
  std::wstring show_text_ = L"Show Riflo";
  std::wstring exit_text_ = L"Exit";
  std::wstring disconnect_all_text_ = L"Disconnect all";
  State state_ = State::off;
};

#endif  // RUNNER_TRAY_ICON_H_
