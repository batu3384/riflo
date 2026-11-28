import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // hevc video renderer — rust frame stream'i bu channel'a akar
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
        renderer.ensureRegistered()
        renderer.decodeAnnexbFrame(bytes.data, keyframe: keyframe)
        result(nil)
      case "decodedCount":
        result(renderer.debugStats)
      case "videoSize":
        result(renderer.videoSize)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
