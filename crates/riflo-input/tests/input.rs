use riflo_input::usage;
use riflo_input::{ClientOs, HostOs, RemapEngine, RemapMode, macos, windows};

#[test]
fn macos_keycode_roundtrip() {
    for keycode in [
        0_u16, 1, 8, 12, 36, 48, 49, 51, 53, 55, 56, 58, 59, 96, 99, 103, 109, 115, 117, 122, 123,
        124, 125, 126,
    ] {
        let usage_id = macos::keycode_to_usage(keycode).expect("usage");
        assert_eq!(
            macos::usage_to_keycode(usage_id),
            Some(keycode),
            "roundtrip failed for keycode {keycode}"
        );
    }
}

#[test]
fn windows_scancode_roundtrip() {
    for scancode in [
        0x01_u16, 0x10, 0x1c, 0x2a, 0x38, 0x39, 0x3b, 0x57, 0xe01d, 0xe048, 0xe05b,
    ] {
        let usage_id = windows::scancode_to_usage(scancode).expect("usage");
        assert_eq!(
            windows::usage_to_scancode(usage_id),
            Some(scancode),
            "roundtrip failed for scancode {scancode:#x}"
        );
    }
}

#[test]
fn turkish_q_layout_independence() {
    assert_eq!(macos::keycode_to_usage(12), Some(usage::KEY_Q));
    assert_eq!(windows::scancode_to_usage(0x10), Some(usage::KEY_Q));
}

#[test]
fn natural_mode_cmd_maps_to_ctrl_mac_to_windows() {
    let mut engine = RemapEngine::new(RemapMode::Natural, HostOs::Windows, ClientOs::MacOs);
    let down = engine.translate(usage::KEY_LEFT_META, true);
    assert_eq!(down[0].usage_id, usage::KEY_LEFT_CTRL);
    assert!(down[0].down);
    let c = engine.translate(usage::KEY_C, true);
    assert_eq!(
        c[0].usage_id,
        usage::KEY_C,
        "c passes through - ctrl+c formed"
    );
    let up = engine.translate(usage::KEY_LEFT_META, false);
    assert_eq!(up[0].usage_id, usage::KEY_LEFT_CTRL);
    assert!(!up[0].down);
}

#[test]
fn natural_mode_cmd_q_becomes_alt_f4() {
    let mut engine = RemapEngine::new(RemapMode::Natural, HostOs::Windows, ClientOs::MacOs);
    engine.translate(usage::KEY_LEFT_META, true);
    let q_down = engine.translate(usage::KEY_Q, true);
    let usages: Vec<u32> = q_down.iter().map(|key| key.usage_id).collect();
    assert!(usages.contains(&usage::KEY_LEFT_ALT), "alt pressed");
    assert!(usages.contains(&usage::KEY_F4), "f4 pressed");
    let q_up = engine.translate(usage::KEY_Q, false);
    let usages: Vec<u32> = q_up.iter().map(|key| key.usage_id).collect();
    assert!(usages.contains(&usage::KEY_F4), "f4 released");
    engine.translate(usage::KEY_LEFT_META, false);
}

#[test]
fn natural_mode_cmd_tab_becomes_alt_tab() {
    let mut engine = RemapEngine::new(RemapMode::Natural, HostOs::Windows, ClientOs::MacOs);
    engine.translate(usage::KEY_LEFT_META, true);
    let tab = engine.translate(usage::KEY_TAB, true);
    let usages: Vec<u32> = tab.iter().map(|key| key.usage_id).collect();
    assert!(usages.contains(&usage::KEY_LEFT_ALT));
    assert!(usages.contains(&usage::KEY_TAB));
}

#[test]
fn physical_mode_passes_through() {
    let mut engine = RemapEngine::new(RemapMode::Physical, HostOs::Windows, ClientOs::MacOs);
    let out = engine.translate(usage::KEY_LEFT_META, true);
    assert_eq!(out.len(), 1);
    assert_eq!(out[0].usage_id, usage::KEY_LEFT_META);
}

#[test]
fn windows_to_mac_ctrl_becomes_meta() {
    let mut engine = RemapEngine::new(RemapMode::Natural, HostOs::MacOs, ClientOs::Windows);
    let out = engine.translate(usage::KEY_LEFT_CTRL, true);
    assert_eq!(out[0].usage_id, usage::KEY_LEFT_META);
    let out = engine.translate(usage::KEY_LEFT_META, true);
    assert_eq!(out[0].usage_id, usage::KEY_LEFT_CTRL);
}

#[test]
fn same_os_is_passthrough() {
    let mut engine = RemapEngine::new(RemapMode::Natural, HostOs::MacOs, ClientOs::MacOs);
    let out = engine.translate(usage::KEY_LEFT_META, true);
    assert_eq!(out[0].usage_id, usage::KEY_LEFT_META);
}
