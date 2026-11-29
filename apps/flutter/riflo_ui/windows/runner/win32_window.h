#ifndef RUNNER_WIN32_WINDOW_H_
#define RUNNER_WIN32_WINDOW_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

// A class abstraction for a high DPI-aware Win32 Window. Intended to be
// inherited from by classes that wish to specialize with custom
// rendering and input handling
class Win32Window {
 public:
  struct Point {
    unsigned int x;
    unsigned int y;
    Point(unsigned int x, unsigned int y) : x(x), y(y) {}
  };

  struct Size {
    unsigned int width;
    unsigned int height;
    Size(unsigned int width, unsigned int height)
        : width(width), height(height) {}
  };

  enum class CaptionButton { none, minimize, maximize, close };

  // `Create` icin sentinel: birincil monitorun work area'sina ortala.
  static constexpr unsigned int kCenteredPosition = 0xffffffffu;

  // Captionless frame'de bile kullaniciya garanti edilen minimum logical
  // client boyutu. Sidebar+library filter satiri bu genislikte truncate olmaz.
  static constexpr unsigned int kMinimumClientWidth = 1120;
  static constexpr unsigned int kMinimumClientHeight = 720;

  Win32Window();
  virtual ~Win32Window();

  // Creates a win32 window with |title|. |origin| logical pixel olarak
  // kullanilir veya kCenteredPosition ile work-area merkezleme secilir; |size|
  // hedef logical CLIENT boyutudur (DPI ve gorunmez resize frame telafisi
  // Create icinde yapilir). The window is invisible until |Show| is called.
  // Returns true if the window was created successfully.
  bool Create(const std::wstring& title, const Point& origin, const Size& size);

  // Show the current window. Returns true if the window was successfully shown.
  bool Show();

  // Release OS resources associated with window.
  void Destroy();

  // Inserts |content| into the window tree.
  void SetChildContent(HWND content);

  // Returns the backing Window handle to enable clients to set icon and other
  // window properties. Returns nullptr if the window has been destroyed.
  HWND GetHandle();

  // If true, closing this window will quit the application.
  void SetQuitOnClose(bool quit_on_close);

  // Return a RECT representing the bounds of the current client area.
  RECT GetClientArea();

  // Dart caption strip'in logical olculeri. Native hit-test bunlari mevcut
  // DPI ile physical pixel'e cevirdiginden layout tek kaynaktan beslenir.
  void ConfigureCaptionMetrics(double height, double button_width);

  // Borderless fullscreen: mevcut monitoru kaplayan popup geometrisi +
  // normal placement/style geri yukleme. Exclusive mode degildir; task switch,
  // overlay ve diger masaustu davranislari bozulmaz.
  bool EnterFullscreen();
  bool ExitFullscreen();
  bool IsFullscreen() const;

 protected:
  // Native non-client hover/press/maximize durumu degistiginde cagrilir.
  // FlutterWindow bunu MethodChannel uzerinden Dart strip'ine yayinlar.
  virtual void OnCaptionStateChanged(CaptionButton hover,
                                     CaptionButton pressed,
                                     bool maximized);

  // Processes and route salient window messages for mouse handling,
  // size change and DPI. Delegates handling of these to member overloads that
  // inheriting classes can handle.
  virtual LRESULT MessageHandler(HWND window,
                                 UINT const message,
                                 WPARAM const wparam,
                                 LPARAM const lparam) noexcept;

  // Called when CreateAndShow is called, allowing subclass window-related
  // setup. Subclasses should return false if setup fails.
  virtual bool OnCreate();

  // Called when Destroy is called.
  virtual void OnDestroy();

 private:
  friend class WindowClassRegistrar;

  // OS callback called by message pump. Handles the WM_NCCREATE message which
  // is passed when the non-client area is being created and enables automatic
  // non-client DPI scaling so that the non-client area automatically
  // responds to changes in DPI. All other messages are handled by
  // MessageHandler.
  static LRESULT CALLBACK WndProc(HWND const window,
                                  UINT const message,
                                  WPARAM const wparam,
                                  LPARAM const lparam) noexcept;

  // Retrieves a class instance pointer for |window|
  static Win32Window* GetThisFromHandle(HWND const window) noexcept;

  // Update the window frame's theme to match the system theme.
  static void UpdateTheme(HWND const window);

  // Captionless frame yardimcilari. Hit-test parent HWND'de yapilir; Flutter
  // child HWND ise yalnizca ust chrome bolgesini parent'a seffaf birakir.
  static LRESULT CALLBACK ContentSubclassProc(HWND window,
                                              UINT message,
                                              WPARAM wparam,
                                              LPARAM lparam,
                                              UINT_PTR subclass_id,
                                              DWORD_PTR ref_data) noexcept;
  static CaptionButton CaptionButtonFromHit(LRESULT hit) noexcept;
  static bool IsCaptionButtonHit(LRESULT hit) noexcept;
  static bool IsResizeHit(LRESULT hit) noexcept;

  int LogicalToPhysical(double logical, UINT dpi) const noexcept;
  int CaptionHeightPixels(HWND hwnd) const noexcept;
  int CaptionButtonWidthPixels(HWND hwnd) const noexcept;
  LRESULT HitTestChrome(HWND hwnd, POINT screen_point) const noexcept;
  bool IsTopChromePoint(POINT screen_point) const noexcept;
  void UpdateCaptionHover(HWND hwnd, LRESULT hit);
  void BeginCaptionButtonPress(HWND hwnd, LRESULT hit);
  void UpdateCaptionButtonPress(HWND hwnd);
  void FinishCaptionButtonPress(HWND hwnd);
  void CancelCaptionButtonPress();
  void ActivateCaptionButton(HWND hwnd, LRESULT hit);
  void PublishCaptionState(HWND hwnd, bool force = false);

  bool quit_on_close_ = false;

  // window handle for top level window.
  HWND window_handle_ = nullptr;

  // window handle for hosted content.
  HWND child_content_ = nullptr;

  // Dart strip ile paylasilan logical caption geometrisi.
  double caption_height_logical_ = 38.0;
  double caption_button_width_logical_ = 46.0;

  // Non-client caption button etkilesim state'i. Hit degerleri HTMINBUTTON /
  // HTMAXBUTTON / HTCLOSE; HTNOWHERE bos durumdur.
  LRESULT caption_hover_hit_ = HTNOWHERE;
  LRESULT caption_pressed_hit_ = HTNOWHERE;
  bool caption_pressed_inside_ = false;
  bool caption_tracking_mouse_ = false;

  // Publish dedup'i — her mousemove'da Dart'a bos event basilmaz.
  bool caption_publish_valid_ = false;
  CaptionButton caption_published_hover_ = CaptionButton::none;
  CaptionButton caption_published_pressed_ = CaptionButton::none;
  bool caption_published_maximized_ = false;

  // Borderless fullscreen restore paketi. Placement normal/maximized konumu
  // tasir; style custom captionless frame'in mevcut bitlerini birebir korur.
  bool fullscreen_ = false;
  bool fullscreen_restore_valid_ = false;
  WINDOWPLACEMENT fullscreen_restore_placement_{};
  LONG_PTR fullscreen_restore_style_ = 0;
};

#endif  // RUNNER_WIN32_WINDOW_H_
