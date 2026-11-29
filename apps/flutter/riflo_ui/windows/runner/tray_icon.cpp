#include "tray_icon.h"

#include <shellapi.h>

#include "resource.h"

namespace {

constexpr UINT kTrayIconId = 1;

int ResourceForState(TrayIcon::State state) {
  switch (state) {
    case TrayIcon::State::ready:
      return IDI_TRAY_ICON_READY;
    case TrayIcon::State::controlled:
      return IDI_TRAY_ICON_CONTROLLED;
    case TrayIcon::State::off:
    default:
      return IDI_TRAY_ICON_OFF;
  }
}

HICON LoadTrayIcon(TrayIcon::State state) {
  const int width = GetSystemMetrics(SM_CXSMICON);
  const int height = GetSystemMetrics(SM_CYSMICON);
  const int resource_id = ResourceForState(state);
  HICON icon = static_cast<HICON>(LoadImageW(
      GetModuleHandle(nullptr), MAKEINTRESOURCEW(resource_id), IMAGE_ICON,
      width, height, LR_DEFAULTCOLOR | LR_SHARED));
  if (icon == nullptr) {
    icon = LoadIconW(GetModuleHandle(nullptr), MAKEINTRESOURCEW(resource_id));
  }
  return icon;
}

}  // namespace

TrayIcon::~TrayIcon() {
  Remove();
}

bool TrayIcon::Create(HWND owner) {
  if (created_) {
    return true;
  }

  owner_ = owner;
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = owner_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kCallbackMessage;
  data.hIcon = LoadTrayIcon(state_);
  wcscpy_s(data.szTip, L"Riflo");

  created_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;
  return created_;
}

void TrayIcon::Remove() {
  if (!created_) {
    return;
  }

  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = owner_;
  data.uID = kTrayIconId;
  Shell_NotifyIconW(NIM_DELETE, &data);
  created_ = false;
  owner_ = nullptr;
}

void TrayIcon::SetStatusText(const std::wstring& text) {
  if (!text.empty()) {
    status_text_ = text;
  }
}

void TrayIcon::SetMenuLabels(const std::wstring& show,
                             const std::wstring& exit,
                             const std::wstring& disconnect_all) {
  if (!show.empty()) {
    show_text_ = show;
  }
  if (!exit.empty()) {
    exit_text_ = exit;
  }
  if (!disconnect_all.empty()) {
    disconnect_all_text_ = disconnect_all;
  }
}

void TrayIcon::SetState(State state) {
  if (state_ == state) {
    return;
  }
  state_ = state;
  UpdateIcon();
}

void TrayIcon::UpdateIcon() {
  if (!created_) {
    return;
  }
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = owner_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_ICON;
  data.hIcon = LoadTrayIcon(state_);
  Shell_NotifyIconW(NIM_MODIFY, &data);
}

void TrayIcon::ShowContextMenu() {
  if (owner_ == nullptr) {
    return;
  }

  HMENU menu = CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }

  AppendMenuW(menu, MF_STRING, kCommandShow, show_text_.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING | MF_DISABLED, 0,
              status_text_.c_str());
  if (state_ == State::controlled) {
    AppendMenuW(menu, MF_STRING, kCommandDisconnectAll,
                disconnect_all_text_.c_str());
  }
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCommandExit, exit_text_.c_str());

  POINT cursor{};
  GetCursorPos(&cursor);
  // Menu sahibi foreground olmazsa TrackPopupMenu bazı oturumlarda hemen
  // kapanır; WM_NULL ise dikkat menüden geri alınır. Standart Win32 kalıbı.
  SetForegroundWindow(owner_);
  TrackPopupMenu(menu, TPM_RIGHTBUTTON, cursor.x, cursor.y, 0, owner_,
                 nullptr);
  PostMessageW(owner_, WM_NULL, 0, 0);
  DestroyMenu(menu);
}
