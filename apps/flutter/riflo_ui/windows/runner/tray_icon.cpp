#include "tray_icon.h"

#include <shellapi.h>

#include "resource.h"

namespace {

constexpr UINT kTrayIconId = 1;

HICON LoadTrayIcon() {
  const int width = GetSystemMetrics(SM_CXSMICON);
  const int height = GetSystemMetrics(SM_CYSMICON);
  HICON icon = static_cast<HICON>(LoadImageW(
      GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      width, height, LR_DEFAULTCOLOR | LR_SHARED));
  if (icon == nullptr) {
    icon = LoadIconW(GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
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
  data.hIcon = LoadTrayIcon();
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

void TrayIcon::ShowContextMenu() {
  if (owner_ == nullptr) {
    return;
  }

  HMENU menu = CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }

  AppendMenuW(menu, MF_STRING, kCommandShow, L"Show Riflo");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING | MF_DISABLED | MF_GRAYED, 0,
              status_text_.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCommandExit, L"Exit");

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
