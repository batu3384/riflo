#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar.h>

#include <memory>

#include "tray_icon.h"
#include "video_session_controller.h"
#include "wasapi_audio_renderer.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;
  void OnCaptionStateChanged(CaptionButton hover, CaptionButton pressed,
                             bool maximized) override;

 private:
  void RestoreFromTray();
  flutter::EncodableValue CaptionStateEncodable(CaptionButton hover,
                                                CaptionButton pressed,
                                                bool maximized) const;

  // The project to run.
  flutter::DartProject project_;

  // Tray icon window handle'ı sahiplenir; window destroy edilirken kaldırılır.
  TrayIcon tray_icon_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // riflo/video kanal zinciri — engine'den once yikilmali (OnDestroy sirasi).
  // registrar wrapper engine'in registrar ref'ini sarar; sahiplik bizde.
  std::unique_ptr<flutter::PluginRegistrar> video_registrar_;
  std::unique_ptr<VideoSessionController> video_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      video_channel_;

  // riflo/audio kanal zinciri — texture registrar gerektirmez; messenger
  // icin video registrar'i paylasilir (ayni engine). renderer engine'den
  // once yikilmali — render thread mutex'leri guvenli bosaltsin diye.
  std::unique_ptr<WasapiAudioRenderer> audio_renderer_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      audio_channel_;

  // riflo/shell — Dart tray/status gibi native shell yuzeyini besler.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      shell_channel_;

  // riflo/window — caption strip metrikleri, native hover/press/maximize state
  // ve Dart fallback komutlari.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
