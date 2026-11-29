#include "flutter_window.h"

#include <shellapi.h>

#include <map>
#include <optional>
#include <string>
#include <variant>
#include <vector>

#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"

namespace {

// riflo/video kanal protokolu — macos/Runner/MainFlutterWindow.swift ve dart
// MethodChannelVideoBridge ile birebir ayni:
//   init     -> { textureId }
//   frame    -> kuyruk derinligi (int) — dart backpressure sinyali
//   stats    -> kumulatif sayac map'i
//   shutdown -> oturum decoder yikimi, texture kaydi korunur

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty() || utf8.size() > 256) {
    return std::wstring();
  }
  const int input_length = static_cast<int>(utf8.size());
  const int output_length = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), input_length, nullptr, 0);
  if (output_length <= 0) {
    return std::wstring();
  }
  std::wstring output(static_cast<size_t>(output_length), L'\0');
  const int written = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), input_length, output.data(),
      output_length);
  if (written != output_length) {
    return std::wstring();
  }
  return output;
}

TrayIcon::State TrayStateFromString(const std::string& state) {
  if (state == "ready") {
    return TrayIcon::State::ready;
  }
  if (state == "controlled") {
    return TrayIcon::State::controlled;
  }
  return TrayIcon::State::off;
}

const char* CaptionButtonName(Win32Window::CaptionButton button) {
  switch (button) {
    case Win32Window::CaptionButton::minimize:
      return "minimize";
    case Win32Window::CaptionButton::maximize:
      return "maximize";
    case Win32Window::CaptionButton::close:
      return "close";
    default:
      return "none";
  }
}

std::optional<double> EncodableNumberAsDouble(
    const flutter::EncodableValue& value) {
  if (std::holds_alternative<double>(value)) {
    return std::get<double>(value);
  }
  if (std::holds_alternative<int32_t>(value)) {
    return static_cast<double>(std::get<int32_t>(value));
  }
  if (std::holds_alternative<int64_t>(value)) {
    return static_cast<double>(std::get<int64_t>(value));
  }
  return std::nullopt;
}

flutter::EncodableValue StatsToEncodable(
    const VideoSessionController::Stats& stats) {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("decoded")] =
      flutter::EncodableValue(stats.decoded);
  map[flutter::EncodableValue("issued")] =
      flutter::EncodableValue(stats.issued);
  map[flutter::EncodableValue("configures")] =
      flutter::EncodableValue(stats.configures);
  map[flutter::EncodableValue("keyframes")] =
      flutter::EncodableValue(stats.keyframes);
  map[flutter::EncodableValue("drops")] = flutter::EncodableValue(stats.drops);
  map[flutter::EncodableValue("decodeErrors")] =
      flutter::EncodableValue(stats.decode_errors);
  map[flutter::EncodableValue("inFlight")] =
      flutter::EncodableValue(stats.in_flight);
  map[flutter::EncodableValue("avgLatencyUs")] =
      flutter::EncodableValue(stats.avg_latency_us);
  map[flutter::EncodableValue("width")] = flutter::EncodableValue(stats.width);
  map[flutter::EncodableValue("height")] =
      flutter::EncodableValue(stats.height);
  return flutter::EncodableValue(map);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

flutter::EncodableValue FlutterWindow::CaptionStateEncodable(
    CaptionButton hover,
    CaptionButton pressed,
    bool maximized) const {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("hover")] =
      flutter::EncodableValue(CaptionButtonName(hover));
  map[flutter::EncodableValue("pressed")] =
      flutter::EncodableValue(CaptionButtonName(pressed));
  map[flutter::EncodableValue("maximized")] =
      flutter::EncodableValue(maximized);
  map[flutter::EncodableValue("fullscreen")] =
      flutter::EncodableValue(IsFullscreen());
  return flutter::EncodableValue(map);
}

void FlutterWindow::OnCaptionStateChanged(CaptionButton hover,
                                          CaptionButton pressed,
                                          bool maximized) {
  if (!window_channel_) {
    return;
  }
  auto state = std::make_unique<flutter::EncodableValue>(
      CaptionStateEncodable(hover, pressed, maximized));
  window_channel_->InvokeMethod("captionState", std::move(state));
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  tray_icon_.Create(GetHandle());

  // riflo/video kanali — texture registrar'a plugin registrar uzerinden
  // erisilir (windows embedder'da engine wrapper'i texture_registrar
  // expose etmez; GetRegistrarForPlugin public API'si kanonik yol).
  FlutterDesktopPluginRegistrarRef registrar_ref =
      flutter_controller_->engine()->GetRegistrarForPlugin("riflo_video");
  video_registrar_ =
      std::make_unique<flutter::PluginRegistrar>(registrar_ref);
  video_controller_ =
      std::make_unique<VideoSessionController>(
          video_registrar_->texture_registrar());

  video_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          video_registrar_->messenger(), "riflo/video",
          &flutter::StandardMethodCodec::GetInstance());

  auto* controller = video_controller_.get();
  video_channel_->SetMethodCallHandler(
      [controller](const auto& call, auto result) {
        if (call.method_name() == "init") {
          NativeVideoLog("native: init enter");
          const int64_t texture_id = controller->EnsureTextureRegistered();
          NativeVideoLog("native: init texture id=" +
                         std::to_string(texture_id));
          flutter::EncodableMap map;
          map[flutter::EncodableValue("textureId")] =
              flutter::EncodableValue(texture_id);
          result->Success(flutter::EncodableValue(map));
          return;
        }
        if (call.method_name() == "frame") {
          if (!call.arguments() ||
              !std::holds_alternative<flutter::EncodableMap>(
                  *call.arguments())) {
            result->Error("bad_args", "frame args eksik");
            return;
          }
          const auto& args =
              std::get<flutter::EncodableMap>(*call.arguments());
          const auto data_it = args.find(flutter::EncodableValue("data"));
          if (data_it == args.end() ||
              !std::holds_alternative<std::vector<uint8_t>>(data_it->second)) {
            result->Error("bad_args", "frame data eksik");
            return;
          }
          const auto& bytes =
              std::get<std::vector<uint8_t>>(data_it->second);
          bool keyframe = false;
          bool reconfigure = false;
          int32_t seq = 0;
          const auto keyframe_it = args.find(flutter::EncodableValue("keyframe"));
          if (keyframe_it != args.end() &&
              std::holds_alternative<bool>(keyframe_it->second)) {
            keyframe = std::get<bool>(keyframe_it->second);
          }
          const auto reconfig_it =
              args.find(flutter::EncodableValue("reconfigure"));
          if (reconfig_it != args.end() &&
              std::holds_alternative<bool>(reconfig_it->second)) {
            reconfigure = std::get<bool>(reconfig_it->second);
          }
          const auto seq_it = args.find(flutter::EncodableValue("seq"));
          if (seq_it != args.end()) {
            // dart int -> int32 veya int64 gelebilir
            if (std::holds_alternative<int32_t>(seq_it->second)) {
              seq = std::get<int32_t>(seq_it->second);
            } else if (std::holds_alternative<int64_t>(seq_it->second)) {
              seq = static_cast<int32_t>(std::get<int64_t>(seq_it->second));
            }
          }
          const int depth = controller->EnqueueFrame(
              bytes.data(), bytes.size(), keyframe, reconfigure,
              static_cast<uint32_t>(seq));
          result->Success(flutter::EncodableValue(depth));
          return;
        }
        if (call.method_name() == "stats") {
          result->Success(StatsToEncodable(controller->GetStats()));
          return;
        }
        // legacy spike hook uyumlulugu (main.dart autopair)
        if (call.method_name() == "decodedCount") {
          result->Success(StatsToEncodable(controller->GetStats()));
          return;
        }
        if (call.method_name() == "videoSize") {
          const auto stats = controller->GetStats();
          flutter::EncodableMap map;
          map[flutter::EncodableValue("width")] =
              flutter::EncodableValue(stats.width);
          map[flutter::EncodableValue("height")] =
              flutter::EncodableValue(stats.height);
          result->Success(flutter::EncodableValue(map));
          return;
        }
        if (call.method_name() == "shutdown") {
          controller->ShutdownSession();
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  // riflo/audio kanali — dart MethodChannelAudioBridge ile birebir ayni
  // protokol: init / pcm (data) / stats / shutdown. macOS tarafi:
  // macos/Runner/PcmAudioPlayer.swift.
  audio_renderer_ = std::make_unique<WasapiAudioRenderer>();
  audio_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          video_registrar_->messenger(), "riflo/audio",
          &flutter::StandardMethodCodec::GetInstance());

  auto* audio = audio_renderer_.get();
  audio_channel_->SetMethodCallHandler(
      [audio](const auto& call, auto result) {
        if (call.method_name() == "init") {
          // Render thread ilk cagrida kurulur; cikis aygiti yoksa native
          // taraf sessizce veri yutar (halka yine de tasinir).
          audio->EnsureStarted();
          result->Success();
          return;
        }
        if (call.method_name() == "pcm") {
          if (!call.arguments() ||
              !std::holds_alternative<flutter::EncodableMap>(
                  *call.arguments())) {
            result->Error("bad_args", "pcm args eksik");
            return;
          }
          const auto& args =
              std::get<flutter::EncodableMap>(*call.arguments());
          const auto data_it = args.find(flutter::EncodableValue("data"));
          if (data_it == args.end() ||
              !std::holds_alternative<std::vector<uint8_t>>(data_it->second)) {
            result->Error("bad_args", "pcm data eksik");
            return;
          }
          const auto& bytes =
              std::get<std::vector<uint8_t>>(data_it->second);
          if (!bytes.empty()) {
            audio->WritePcm(bytes.data(), bytes.size());
          }
          result->Success();
          return;
        }
        if (call.method_name() == "stats") {
          const auto stats = audio->GetStats();
          flutter::EncodableMap map;
          map[flutter::EncodableValue("written")] =
              flutter::EncodableValue(stats.written);
          map[flutter::EncodableValue("played")] =
              flutter::EncodableValue(stats.played);
          map[flutter::EncodableValue("underruns")] =
              flutter::EncodableValue(stats.underruns);
          map[flutter::EncodableValue("droppedOverflow")] =
              flutter::EncodableValue(stats.dropped_overflow);
          map[flutter::EncodableValue("ringMs")] =
              flutter::EncodableValue(stats.ring_ms);
          result->Success(flutter::EncodableValue(map));
          return;
        }
        if (call.method_name() == "shutdown") {
          audio->Shutdown();
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  // riflo/shell kontrati: Dart tarafi localized tray durum metnini
  // `setTrayStatus` + {"text": string} ile push eder. Native taraf metni
  // yorumlamaz; boylece l10n ve active-session sayisi Dart/FRB tarafinda kalir.
  shell_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          video_registrar_->messenger(), "riflo/shell",
          &flutter::StandardMethodCodec::GetInstance());
  auto* tray = &tray_icon_;
  shell_channel_->SetMethodCallHandler(
      [tray](const auto& call, auto result) {
        if (call.method_name() != "setTrayStatus") {
          result->NotImplemented();
          return;
        }
        if (!call.arguments() ||
            !std::holds_alternative<flutter::EncodableMap>(*call.arguments())) {
          result->Error("bad_args", "setTrayStatus map bekliyor");
          return;
        }
        const auto& args = std::get<flutter::EncodableMap>(*call.arguments());
        const auto text_it = args.find(flutter::EncodableValue("text"));
        if (text_it == args.end() ||
            !std::holds_alternative<std::string>(text_it->second)) {
          result->Error("bad_args", "setTrayStatus text eksik");
          return;
        }
        const std::wstring text =
            Utf16FromUtf8(std::get<std::string>(text_it->second));
        if (text.empty()) {
          result->Error("bad_args", "setTrayStatus text bos/gecersiz");
          return;
        }
        tray->SetStatusText(text);
        const auto state_it = args.find(flutter::EncodableValue("state"));
        if (state_it != args.end() &&
            std::holds_alternative<std::string>(state_it->second)) {
          tray->SetState(TrayStateFromString(std::get<std::string>(state_it->second)));
        }
        const auto show_it = args.find(flutter::EncodableValue("show"));
        const auto exit_it = args.find(flutter::EncodableValue("exit"));
        const auto disconnect_it = args.find(flutter::EncodableValue("disconnectAll"));
        if (show_it != args.end() && exit_it != args.end() &&
            disconnect_it != args.end() &&
            std::holds_alternative<std::string>(show_it->second) &&
            std::holds_alternative<std::string>(exit_it->second) &&
            std::holds_alternative<std::string>(disconnect_it->second)) {
          tray->SetMenuLabels(
              Utf16FromUtf8(std::get<std::string>(show_it->second)),
              Utf16FromUtf8(std::get<std::string>(exit_it->second)),
              Utf16FromUtf8(std::get<std::string>(disconnect_it->second)));
        }
        result->Success();
      });

  // riflo/window kontrati:
  //   configureCaption {height,buttonWidth} -> state map
  //   native -> dart `captionState` push: hover/pressed/maximized/fullscreen
  //   enterFullscreen/exitFullscreen/getFullscreenState -> ayni state map
  //   minimize/maximizeOrRestore/close/startDrag: Dart fallback komutlari.
  // Uretim hit-test'i native non-client mesajlariyla calisir; Dart komutlari
  // accessibility/action injection ve olasi hit-test gap'leri icin yedek.
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          video_registrar_->messenger(), "riflo/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HWND hwnd = GetHandle();
        if (hwnd == nullptr) {
          result->Error("no_window", "window henuz hazir degil");
          return;
        }
        if (call.method_name() == "configureCaption") {
          double height = 38.0;
          double button_width = 46.0;
          if (call.arguments() &&
              std::holds_alternative<flutter::EncodableMap>(
                  *call.arguments())) {
            const auto& args =
                std::get<flutter::EncodableMap>(*call.arguments());
            const auto height_it = args.find(flutter::EncodableValue("height"));
            if (height_it != args.end()) {
              height = EncodableNumberAsDouble(height_it->second).value_or(height);
            }
            const auto width_it =
                args.find(flutter::EncodableValue("buttonWidth"));
            if (width_it != args.end()) {
              button_width =
                  EncodableNumberAsDouble(width_it->second).value_or(button_width);
            }
          }
          ConfigureCaptionMetrics(height, button_width);
          result->Success(CaptionStateEncodable(
              CaptionButton::none, CaptionButton::none, IsZoomed(hwnd)));
          return;
        }
        if (call.method_name() == "getCaptionState") {
          result->Success(CaptionStateEncodable(
              CaptionButton::none, CaptionButton::none, IsZoomed(hwnd)));
          return;
        }
        if (call.method_name() == "getFullscreenState") {
          result->Success(CaptionStateEncodable(
              CaptionButton::none, CaptionButton::none, IsZoomed(hwnd)));
          return;
        }
        if (call.method_name() == "enterFullscreen") {
          EnterFullscreen();
          result->Success(CaptionStateEncodable(
              CaptionButton::none, CaptionButton::none, IsZoomed(hwnd)));
          return;
        }
        if (call.method_name() == "exitFullscreen") {
          ExitFullscreen();
          result->Success(CaptionStateEncodable(
              CaptionButton::none, CaptionButton::none, IsZoomed(hwnd)));
          return;
        }
        if (call.method_name() == "minimize") {
          ShowWindow(hwnd, SW_MINIMIZE);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() == "maximizeOrRestore") {
          ShowWindow(hwnd, IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() == "close") {
          PostMessage(hwnd, WM_CLOSE, 0, 0);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() == "startDrag") {
          ReleaseCapture();
          PostMessage(hwnd, WM_SYSCOMMAND, SC_MOVE | HTCAPTION, 0);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        result->NotImplemented();
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  tray_icon_.Remove();

  // Video/ses/shell zincirleri engine'den once yikilir — worker thread'lerin son
  // isi engine kaynaklarina dokunabilir; handler temizlenmeden yikilmaz.
  if (window_channel_) {
    window_channel_->SetMethodCallHandler(nullptr);
    window_channel_ = nullptr;
  }
  if (shell_channel_) {
    shell_channel_->SetMethodCallHandler(nullptr);
    shell_channel_ = nullptr;
  }
  if (audio_channel_) {
    audio_channel_->SetMethodCallHandler(nullptr);
    audio_channel_ = nullptr;
  }
  if (audio_renderer_) {
    audio_renderer_->Shutdown();
    audio_renderer_ = nullptr;
  }
  if (video_channel_) {
    video_channel_->SetMethodCallHandler(nullptr);
    video_channel_ = nullptr;
  }
  video_controller_ = nullptr;
  video_registrar_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::RestoreFromTray() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  ShowWindow(hwnd, SW_SHOW);
  if (IsIconic(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  }
  BringWindowToTop(hwnd);
  SetForegroundWindow(hwnd);
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Restart Manager (Inno upgrade/uninstall) ve Windows oturum kapanışı ayrımı:
  // kullanıcı X'i arka plana gizler, fakat ENDSESSION gerçek çıkıştır. RM önce
  // QUERYENDSESSION/ENDSESSION_CLOSEAPP gönderir; buna razı olmazsak setup
  // process'i force-kill etmek zorunda kalır veya hidden instance dosyayı kilitler.
  if (message == WM_QUERYENDSESSION) {
    return TRUE;
  }
  if (message == WM_ENDSESSION && wparam != 0) {
    PostQuitMessage(0);
    return 0;
  }

  // Close pencereyi yok etmez; host session'ları process içinde yaşamaya devam
  // eder. Gerçek kullanıcı çıkışı tray Exit ile message pump'tan yapılır.
  if (message == WM_CLOSE) {
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }

  if (message == TrayIcon::kCallbackMessage) {
    const UINT tray_mouse_message = LOWORD(lparam);
    if (tray_mouse_message == WM_LBUTTONUP ||
        tray_mouse_message == WM_LBUTTONDBLCLK ||
        tray_mouse_message == NIN_SELECT) {
      RestoreFromTray();
    } else if (tray_mouse_message == WM_RBUTTONUP ||
               tray_mouse_message == WM_CONTEXTMENU) {
      tray_icon_.ShowContextMenu();
    }
    return 0;
  }

  if (message == WM_COMMAND) {
    const WORD command = LOWORD(wparam);
    if (command == static_cast<WORD>(TrayIcon::kCommandShow)) {
      RestoreFromTray();
      return 0;
    }
    if (command == static_cast<WORD>(TrayIcon::kCommandDisconnectAll)) {
      if (shell_channel_) {
        shell_channel_->InvokeMethod(
            "terminateAllSessions",
            std::make_unique<flutter::EncodableValue>());
      }
      return 0;
    }
    if (command == static_cast<WORD>(TrayIcon::kCommandExit)) {
      // Window bu message pump turundan sonra normal destructor zinciriyle
      // kapanır; böylece Flutter engine ve render thread'leri temiz yıkılır.
      PostQuitMessage(0);
      return 0;
    }
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
