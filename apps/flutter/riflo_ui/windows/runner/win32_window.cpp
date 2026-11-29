#include "win32_window.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <flutter_windows.h>
#include <windowsx.h>

#include <cmath>

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif
#ifndef DWMWCP_ROUND
#define DWMWCP_ROUND 2
#endif
#ifndef HTMINBUTTON
#define HTMINBUTTON 8
#endif
#ifndef HTMAXBUTTON
#define HTMAXBUTTON 9
#endif
#ifndef HTCLOSE
#define HTCLOSE 20
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr UINT_PTR kContentSubclassId = 0x5249464c;  // "RIFL"

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(std::lround(source * scale_factor));
}

// Win10/11'in gorunmez sizing frame'i + padding'i. Client rect bu kadar
// iceride tutulursa hem resize border hem DWM shadow dogru calisir.
int FrameMarginX(UINT dpi) {
  return GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) +
         GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

int FrameMarginY(UINT dpi) {
  return GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) +
         GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const bool centered = origin.x == kCenteredPosition ||
                        origin.y == kCenteredPosition;
  HMONITOR monitor;
  if (centered) {
    monitor = MonitorFromWindow(GetDesktopWindow(), MONITOR_DEFAULTTOPRIMARY);
  } else {
    const POINT target_point = {static_cast<LONG>(origin.x),
                                static_cast<LONG>(origin.y)};
    monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  }
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  // `size` logical client hedefidir. Captionless NCCALCSIZE geometrisi
  // sol/sag/alt gorunmez sizing frame'i client disinda biraktigi icin outer
  // rect'i bu margin kadar buyuturuz; aksi halde 125%/150% DPI'da client
  // kullaniciya vaat edilen logical boyuttan kucuk acilir.
  const int margin_x = FrameMarginX(dpi);
  const int margin_y = FrameMarginY(dpi);
  const int window_width = Scale(size.width, scale_factor) + 2 * margin_x;
  const int window_height = Scale(size.height, scale_factor) + margin_y;

  int x = Scale(origin.x, scale_factor);
  int y = Scale(origin.y, scale_factor);
  if (centered) {
    MONITORINFO monitor_info{};
    monitor_info.cbSize = sizeof(monitor_info);
    GetMonitorInfoW(monitor, &monitor_info);
    const int work_width =
        monitor_info.rcWork.right - monitor_info.rcWork.left;
    const int work_height =
        monitor_info.rcWork.bottom - monitor_info.rcWork.top;
    x = monitor_info.rcWork.left + (work_width - window_width) / 2;
    y = monitor_info.rcWork.top + (work_height - window_height) / 2;
    // Kucuk/uzun ekranlarda negative merkezleme ust-sol koseyi tamamen
    // disari tasimasin; pencere en azindan work area icinden baslar.
    if (x < monitor_info.rcWork.left) x = monitor_info.rcWork.left;
    if (y < monitor_info.rcWork.top) y = monitor_info.rcWork.top;
  }

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, x,
      y, window_width, window_height, nullptr, nullptr, GetModuleHandle(nullptr),
      this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);

  // DWM shadow + Win11 rounded corners standard overlapped-window davranisinda
  // kalir; client caption uzerine genisledigi halde native caption cizilmez.
  MARGINS frame_margins = {0, 0, 1, 0};
  DwmExtendFrameIntoClientArea(window, &frame_margins);
  const DWORD corner_preference = DWMWCP_ROUND;
  DwmSetWindowAttribute(window, DWMWA_WINDOW_CORNER_PREFERENCE,
                        &corner_preference, sizeof(corner_preference));
  SetWindowPos(window, nullptr, 0, 0, 0, 0,
               SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                   SWP_NOACTIVATE);

  return OnCreate();
}

bool Win32Window::Show() {
  return ShowWindow(window_handle_, SW_SHOWNORMAL);
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_DESTROY:
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_NCCALCSIZE: {
      if (lparam == 0) {
        return 0;
      }
      // Native caption'i kaldirirken sol/sag/alt gorunmez sizing frame'i
      // client disinda birak. Top frame normal restored durumda custom
      // caption'in parcasi; maximize'da monitor disi overhang'i telafi etmek
      // icin top da client disina alinir. Bu, standart Win32 custom-frame
      // geometrisidir — resize, DWM shadow ve work-area maximize korunur.
      // wParam FALSE formu bazi restore/move gecislerinde gelir; ikisi de
      // handle edilmezse native caption kisa sureli geri cizilebilir.
      RECT* rect = wparam == TRUE
                       ? &reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)->rgrc[0]
                       : reinterpret_cast<RECT*>(lparam);
      if (fullscreen_) {
        // Borderless fullscreen'de gorunmez sizing frame client'i monitorun
        // icine cekmemeli; video ve overlay fiziksel monitor rect'ini birebir
        // kaplar.
        return 0;
      }
      const UINT dpi = GetDpiForWindow(hwnd);
      const int margin_x = FrameMarginX(dpi);
      const int margin_y = FrameMarginY(dpi);
      rect->left += margin_x;
      rect->right -= margin_x;
      rect->bottom -= margin_y;
      if (IsZoomed(hwnd)) {
        rect->top += margin_y;
      }
      return 0;
    }

    case WM_NCHITTEST: {
      // Once DefWindowProc: korunan sol/sag/alt non-client sizing frame'in
      // hit-test'ini sistemin kendisi hesaplar. Client icine tasman top edge,
      // caption ve caption button'lari bizim geometriye gore tamamlanir.
      const LRESULT default_hit =
          DefWindowProc(hwnd, message, wparam, lparam);
      if (IsResizeHit(default_hit) || default_hit == HTNOWHERE) {
        return default_hit;
      }
      const POINT screen_point = {GET_X_LPARAM(lparam),
                                  GET_Y_LPARAM(lparam)};
      return HitTestChrome(hwnd, screen_point);
    }

    case WM_GETMINMAXINFO: {
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      const UINT dpi = GetDpiForWindow(hwnd);
      const double scale_factor = dpi / 96.0;
      const int margin_x = FrameMarginX(dpi);
      const int margin_y = FrameMarginY(dpi);
      info->ptMinTrackSize.x =
          Scale(kMinimumClientWidth, scale_factor) + 2 * margin_x;
      info->ptMinTrackSize.y =
          Scale(kMinimumClientHeight, scale_factor) + margin_y;
      return 0;
    }

    case WM_NCMOUSEMOVE: {
      const POINT screen_point = {GET_X_LPARAM(lparam),
                                  GET_Y_LPARAM(lparam)};
      UpdateCaptionHover(hwnd, HitTestChrome(hwnd, screen_point));
      if (!caption_tracking_mouse_) {
        TRACKMOUSEEVENT track{};
        track.cbSize = sizeof(track);
        track.dwFlags = TME_LEAVE | TME_NONCLIENT;
        track.hwndTrack = hwnd;
        if (TrackMouseEvent(&track)) {
          caption_tracking_mouse_ = true;
        }
      }
      break;
    }

    case WM_NCMOUSELEAVE:
      caption_tracking_mouse_ = false;
      if (caption_pressed_hit_ == HTNOWHERE) {
        UpdateCaptionHover(hwnd, HTNOWHERE);
      }
      break;

    case WM_NCLBUTTONDOWN:
      if (IsCaptionButtonHit(static_cast<LRESULT>(wparam))) {
        BeginCaptionButtonPress(hwnd, static_cast<LRESULT>(wparam));
        return 0;
      }
      if (wparam == HTCAPTION) {
        // DefWindowProc'un HTCAPTION move-loop'u ilk mousemove'a kadar
        // 500ms bekleyebilir. Flutter engine'in HostWindow workaround'u ile
        // ayni: synthetic move post edip modal drag'in derin baslamasini sagla.
        POINT cursor{};
        GetCursorPos(&cursor);
        ScreenToClient(hwnd, &cursor);
        PostMessage(hwnd, WM_MOUSEMOVE, 0,
                    MAKELPARAM(cursor.x, cursor.y));
      }
      break;

    case WM_NCLBUTTONUP:
      if (caption_pressed_hit_ != HTNOWHERE) {
        FinishCaptionButtonPress(hwnd);
        return 0;
      }
      break;

    case WM_LBUTTONUP:
      // Button press sirasinda capture parent'a alinir; bu durumda up NC yerine
      // normal client mesaji olarak gelir.
      if (caption_pressed_hit_ != HTNOWHERE) {
        FinishCaptionButtonPress(hwnd);
        return 0;
      }
      break;

    case WM_MOUSEMOVE:
      if (caption_pressed_hit_ != HTNOWHERE) {
        UpdateCaptionButtonPress(hwnd);
        return 0;
      }
      break;

    case WM_CAPTURECHANGED:
      if (caption_pressed_hit_ != HTNOWHERE &&
          reinterpret_cast<HWND>(lparam) != hwnd) {
        CancelCaptionButtonPress();
      }
      break;

    case WM_NCLBUTTONDBLCLK:
      if (!fullscreen_ && wparam == HTCAPTION) {
        ShowWindow(hwnd, IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
        return 0;
      }
      break;

    case WM_DPICHANGED: {
      RECT target_rect = *reinterpret_cast<RECT*>(lparam);
      if (fullscreen_) {
        // DPI/monitor degisiminde Windows'un onerdigi rect normal boyuta
        // dondurebilir. Fullscreen sozlesmesi her zaman mevcut monitor rect'i.
        HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        MONITORINFO monitor_info{};
        monitor_info.cbSize = sizeof(monitor_info);
        if (GetMonitorInfoW(monitor, &monitor_info)) {
          target_rect = monitor_info.rcMonitor;
        }
      }
      const LONG new_width = target_rect.right - target_rect.left;
      const LONG new_height = target_rect.bottom - target_rect.top;
      SetWindowPos(hwnd, nullptr, target_rect.left, target_rect.top, new_width,
                   new_height,
                   SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
      PublishCaptionState(hwnd, true);
      return 0;
    }
    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      PublishCaptionState(hwnd, true);
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
    child_content_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

// static
Win32Window::CaptionButton Win32Window::CaptionButtonFromHit(
    LRESULT hit) noexcept {
  switch (hit) {
    case HTMINBUTTON:
      return CaptionButton::minimize;
    case HTMAXBUTTON:
      return CaptionButton::maximize;
    case HTCLOSE:
      return CaptionButton::close;
    default:
      return CaptionButton::none;
  }
}

// static
bool Win32Window::IsCaptionButtonHit(LRESULT hit) noexcept {
  return hit == HTMINBUTTON || hit == HTMAXBUTTON || hit == HTCLOSE;
}

// static
bool Win32Window::IsResizeHit(LRESULT hit) noexcept {
  switch (hit) {
    case HTLEFT:
    case HTRIGHT:
    case HTTOP:
    case HTTOPLEFT:
    case HTTOPRIGHT:
    case HTBOTTOM:
    case HTBOTTOMLEFT:
    case HTBOTTOMRIGHT:
    case HTBORDER:
      return true;
    default:
      return false;
  }
}

int Win32Window::LogicalToPhysical(double logical, UINT dpi) const noexcept {
  return static_cast<int>(std::lround(logical * dpi / 96.0));
}

int Win32Window::CaptionHeightPixels(HWND hwnd) const noexcept {
  return LogicalToPhysical(caption_height_logical_, GetDpiForWindow(hwnd));
}

int Win32Window::CaptionButtonWidthPixels(HWND hwnd) const noexcept {
  return LogicalToPhysical(caption_button_width_logical_,
                           GetDpiForWindow(hwnd));
}

LRESULT Win32Window::HitTestChrome(HWND hwnd,
                                   POINT screen_point) const noexcept {
  if (fullscreen_) {
    // Caption/resize hit-zone'lari fullscreen'de tamamen kapali. Dart chrome
    // kendi autohide yuzeyini gosterir; native chrome hayalet input yemez.
    return HTCLIENT;
  }
  POINT point = screen_point;
  ScreenToClient(hwnd, &point);
  RECT client_rect{};
  GetClientRect(hwnd, &client_rect);
  const int width = client_rect.right - client_rect.left;
  if (width <= 0 || point.x < 0 || point.x >= width || point.y < 0) {
    return HTCLIENT;
  }

  const int caption_height = CaptionHeightPixels(hwnd);
  const int button_width = CaptionButtonWidthPixels(hwnd);
  if (point.y < caption_height) {
    // Button'lar resize border'dan once gelir: 38px strip'in ust birkac
    // pikseli de kullanicinin gordugu button hit-zone'unun parcasidir.
    if (point.x >= width - button_width) {
      return HTCLOSE;
    }
    if (point.x >= width - 2 * button_width) {
      // Bilinen sinir: Win11 snap-layout flyout'u HTTRANSPARENT uzerinden
      // parent'a devredilen bu hit zincirinde tetiklenmiyor. Gelecekteki
      // cozum, maximize rect'inde hit-test yuzeyi saglayan transparent child
      // window teknigidir; snap-layout bilincli olarak bu fazin kapsami disinda.
      return HTMAXBUTTON;
    }
    if (point.x >= width - 3 * button_width) {
      return HTMINBUTTON;
    }
  }

  const UINT dpi = GetDpiForWindow(hwnd);
  if (!IsZoomed(hwnd)) {
    const int resize_y = FrameMarginY(dpi);
    const int resize_x = FrameMarginX(dpi);
    if (point.y < resize_y) {
      if (point.x < resize_x) return HTTOPLEFT;
      if (point.x >= width - resize_x) return HTTOPRIGHT;
      return HTTOP;
    }
  }

  if (point.y < caption_height) {
    return HTCAPTION;
  }
  return HTCLIENT;
}

bool Win32Window::IsTopChromePoint(POINT screen_point) const noexcept {
  if (window_handle_ == nullptr || fullscreen_) {
    return false;
  }
  POINT point = screen_point;
  ScreenToClient(window_handle_, &point);
  RECT client_rect{};
  GetClientRect(window_handle_, &client_rect);
  const int width = client_rect.right - client_rect.left;
  return point.x >= 0 && point.x < width && point.y >= 0 &&
         point.y < CaptionHeightPixels(window_handle_);
}

void Win32Window::UpdateCaptionHover(HWND hwnd, LRESULT hit) {
  if (!IsCaptionButtonHit(hit)) {
    hit = HTNOWHERE;
  }
  if (caption_hover_hit_ == hit) {
    return;
  }
  caption_hover_hit_ = hit;
  PublishCaptionState(hwnd);
}

void Win32Window::BeginCaptionButtonPress(HWND hwnd, LRESULT hit) {
  caption_pressed_hit_ = hit;
  caption_pressed_inside_ = true;
  caption_hover_hit_ = hit;
  SetCapture(hwnd);
  PublishCaptionState(hwnd, true);
}

void Win32Window::UpdateCaptionButtonPress(HWND hwnd) {
  if (caption_pressed_hit_ == HTNOWHERE) {
    return;
  }
  POINT cursor{};
  GetCursorPos(&cursor);
  const LRESULT hit = HitTestChrome(hwnd, cursor);
  caption_pressed_inside_ = hit == caption_pressed_hit_;
  caption_hover_hit_ =
      caption_pressed_inside_ ? caption_pressed_hit_ : HTNOWHERE;
  PublishCaptionState(hwnd);
}

void Win32Window::FinishCaptionButtonPress(HWND hwnd) {
  if (caption_pressed_hit_ == HTNOWHERE) {
    return;
  }
  POINT cursor{};
  GetCursorPos(&cursor);
  const LRESULT hit = HitTestChrome(hwnd, cursor);
  const LRESULT pressed = caption_pressed_hit_;
  const bool activate = hit == pressed;
  if (GetCapture() == hwnd) {
    ReleaseCapture();
  }
  caption_pressed_hit_ = HTNOWHERE;
  caption_pressed_inside_ = false;
  caption_hover_hit_ = IsCaptionButtonHit(hit) ? hit : HTNOWHERE;
  PublishCaptionState(hwnd, true);
  if (activate) {
    ActivateCaptionButton(hwnd, pressed);
  }
}

void Win32Window::CancelCaptionButtonPress() {
  caption_pressed_hit_ = HTNOWHERE;
  caption_pressed_inside_ = false;
  caption_hover_hit_ = HTNOWHERE;
  if (window_handle_ != nullptr) {
    PublishCaptionState(window_handle_, true);
  }
}

void Win32Window::ActivateCaptionButton(HWND hwnd, LRESULT hit) {
  switch (hit) {
    case HTMINBUTTON:
      ShowWindow(hwnd, SW_MINIMIZE);
      break;
    case HTMAXBUTTON:
      ShowWindow(hwnd, IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
      break;
    case HTCLOSE:
      // WM_CLOSE uygulama politikasiyla cozulur (Riflo'da close-to-tray).
      PostMessage(hwnd, WM_CLOSE, 0, 0);
      break;
    default:
      break;
  }
}

void Win32Window::PublishCaptionState(HWND hwnd, bool force) {
  const CaptionButton hover = CaptionButtonFromHit(caption_hover_hit_);
  const CaptionButton pressed = CaptionButtonFromHit(caption_pressed_hit_);
  const bool maximized = IsZoomed(hwnd);
  if (!force && caption_publish_valid_ &&
      hover == caption_published_hover_ &&
      pressed == caption_published_pressed_ &&
      maximized == caption_published_maximized_) {
    return;
  }
  caption_publish_valid_ = true;
  caption_published_hover_ = hover;
  caption_published_pressed_ = pressed;
  caption_published_maximized_ = maximized;
  OnCaptionStateChanged(hover, pressed, maximized);
}

bool Win32Window::EnterFullscreen() {
  HWND hwnd = window_handle_;
  if (hwnd == nullptr) {
    return false;
  }
  if (fullscreen_) {
    return true;
  }

  WINDOWPLACEMENT placement{};
  placement.length = sizeof(placement);
  if (!GetWindowPlacement(hwnd, &placement)) {
    return false;
  }

  HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  MONITORINFO monitor_info{};
  monitor_info.cbSize = sizeof(monitor_info);
  if (!GetMonitorInfoW(monitor, &monitor_info)) {
    return false;
  }

  fullscreen_restore_placement_ = placement;
  fullscreen_restore_style_ = GetWindowLongPtr(hwnd, GWL_STYLE);
  fullscreen_restore_valid_ = true;
  CancelCaptionButtonPress();

  // WS_POPUP taskbar'i kaplayan borderless fullscreen icin standart windowed
  // tekniktir. Eski style paketi saklanir; restore'da bit bit geri konur.
  // WS_MAXIMIZE biti tasinnmaz — maximize pencerede SetWindowPos monitor
  // rect'ini uygulayamaz. Placement zaten maximize durumunu restore icin
  // sakladi; gecis icin once normal frame'e dondurulur.
  if (IsZoomed(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  }
  const LONG_PTR popup_style =
      (fullscreen_restore_style_ &
       ~static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW | WS_MAXIMIZE | WS_MINIMIZE)) |
      WS_POPUP | WS_CLIPCHILDREN;
  SetWindowLongPtr(hwnd, GWL_STYLE, popup_style);
  fullscreen_ = true;
  SetWindowPos(hwnd, HWND_TOP, monitor_info.rcMonitor.left,
               monitor_info.rcMonitor.top,
               monitor_info.rcMonitor.right - monitor_info.rcMonitor.left,
               monitor_info.rcMonitor.bottom - monitor_info.rcMonitor.top,
               SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  PublishCaptionState(hwnd, true);
  return true;
}

bool Win32Window::ExitFullscreen() {
  HWND hwnd = window_handle_;
  if (hwnd == nullptr) {
    return false;
  }
  if (!fullscreen_) {
    return true;
  }

  fullscreen_ = false;
  CancelCaptionButtonPress();
  if (fullscreen_restore_valid_) {
    SetWindowLongPtr(hwnd, GWL_STYLE, fullscreen_restore_style_);
    // Placement maximize edilmis durumu da tasir; kullanici fullscreen'e
    // maximize pencereden girdiyse ayni maximize durumuna doner.
    SetWindowPlacement(hwnd, &fullscreen_restore_placement_);
  } else {
    ShowWindow(hwnd, SW_RESTORE);
  }
  SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
               SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                   SWP_NOACTIVATE);
  PublishCaptionState(hwnd, true);
  return true;
}

bool Win32Window::IsFullscreen() const {
  return fullscreen_;
}

void Win32Window::ConfigureCaptionMetrics(double height, double button_width) {
  // Sinirlar yanlis Dart config'iyle hit-test geometrisini kullanilmaz hale
  // getirmesin; production degerleri 38/46 logical.
  if (height >= 24.0 && height <= 80.0) {
    caption_height_logical_ = height;
  }
  if (button_width >= 32.0 && button_width <= 96.0) {
    caption_button_width_logical_ = button_width;
  }
  if (window_handle_ != nullptr) {
    PublishCaptionState(window_handle_, true);
  }
}

// static
LRESULT CALLBACK Win32Window::ContentSubclassProc(
    HWND window,
    UINT message,
    WPARAM wparam,
    LPARAM lparam,
    UINT_PTR subclass_id,
    DWORD_PTR ref_data) noexcept {
  auto* that = reinterpret_cast<Win32Window*>(ref_data);
  if (that == nullptr) {
    return DefSubclassProc(window, message, wparam, lparam);
  }
  if (message == WM_NCHITTEST) {
    const POINT screen_point = {GET_X_LPARAM(lparam),
                                GET_Y_LPARAM(lparam)};
    if (that->IsTopChromePoint(screen_point)) {
      return HTTRANSPARENT;
    }
  }
  return DefSubclassProc(window, message, wparam, lparam);
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  // Flutter view tum client alanini kapladigi icin ust caption/resize hit-test
  // mesajlari once child'a gider. Child subclass bu bolgede HTTRANSPARENT
  // dondurur; boylece input parent top-level HWND'in WM_NCHITTEST'ine duser.
  // Render/input geri kalan her yerde Flutter'in kendi window proc'una gider.
  SetWindowSubclass(content, ContentSubclassProc, kContentSubclassId,
                    reinterpret_cast<DWORD_PTR>(this));
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::OnCaptionStateChanged(CaptionButton hover,
                                        CaptionButton pressed,
                                        bool maximized) {
  // No-op; FlutterWindow MethodChannel kopruler.
}

void Win32Window::UpdateTheme(HWND const window) {
  DWORD light_mode;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}
