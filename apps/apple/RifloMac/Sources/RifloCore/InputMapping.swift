import CRiflo
import Foundation

public enum InputMapping {
    public static func usageId(forMacKeyCode keyCode: UInt16) -> UInt32 {
        riflo_input_macos_keycode_to_usage(keyCode)
    }
}
