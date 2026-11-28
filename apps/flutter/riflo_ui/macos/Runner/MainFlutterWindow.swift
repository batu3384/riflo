import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // hevc video renderer — rust frame stream'i bu channel'a akar.
    // Kanal protokolu dart tarafinda MethodChannelVideoBridge ve windows
    // runner hevc_decoder zinciriyle ayni:
    //   init     -> { textureId }  (lazy register — engine run sonrasi)
    //   frame    -> inFlight derinligi (int) — dart backpressure sinyali
    //   stats    -> kumulatif sayac map'i
    //   shutdown -> decoder session yikimi, texture kaydi korunur
    // FlutterViewController dogrudan FlutterTextureRegistry — registrar plugin
    // context'i engine hazir olmadan invalid handle donduruyor
    let renderer = HevcVideoRenderer(registry: flutterViewController.engine)
    let channel = FlutterMethodChannel(
      name: "riflo/video",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "init":
        result(["textureId": renderer.ensureRegistered()])
      case "frame":
        guard let args = call.arguments as? [String: Any],
              let bytes = args["data"] as? FlutterStandardTypedData else {
          result(FlutterError(code: "bad_args", message: "frame data eksik", details: nil))
          return
        }
        let keyframe = (args["keyframe"] as? Bool) ?? false
        let reconfigure = (args["reconfigure"] as? Bool) ?? false
        let seq = UInt32((args["seq"] as? Int) ?? 0)
        _ = renderer.ensureRegistered()
        let depth = renderer.decodeFrame(
          bytes.data,
          keyframe: keyframe,
          reconfigure: reconfigure,
          seq: seq
        )
        result(depth)
      case "stats":
        result(renderer.stats)
      // legacy spike hook uyumlulugu (main.dart autopair): ayni map'ler
      case "decodedCount":
        result(renderer.stats)
      case "videoSize":
        let stats = renderer.stats
        result(["width": stats["width"] ?? 0, "height": stats["height"] ?? 0])
      case "shutdown":
        renderer.shutdownDecoder()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // riflo/audio kanali — uzak ses playout'u. Kanal protokolu dart tarafinda
    // MethodChannelAudioBridge ve windows runner wasapi renderer ile ayni:
    //   init     -> nil (idempotent kurulum: queue + buffer prime + start)
    //   pcm      -> nil (data: LE i16 interleaved stereo, 20ms katlari)
    //   stats    -> kumulatif sayac map'i
    //   shutdown -> queue durur+yikilir, halka temizlenir, sayaclar korunur
    let audioPlayer = PcmAudioPlayer()
    let audioChannel = FlutterMethodChannel(
      name: "riflo/audio",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    audioChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "init":
        audioPlayer.ensureStarted()
        result(nil)
      case "pcm":
        guard let args = call.arguments as? [String: Any],
              let bytes = args["data"] as? FlutterStandardTypedData else {
          result(FlutterError(code: "bad_args", message: "pcm data eksik", details: nil))
          return
        }
        audioPlayer.writePcm(bytes.data)
        result(nil)
      case "stats":
        result(audioPlayer.stats)
      case "shutdown":
        audioPlayer.shutdown()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
