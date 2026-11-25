import RifloCore
import SwiftUI

struct DeviceCenterView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.3)
            deviceList
            Divider().opacity(0.3)
            footer
        }
        .frame(width: 320)
        .background(Color(white: 0.13))
        .onAppear {
            appState.startDiscoveryIfNeeded()
        }
    }

    private var header: some View {
        HStack {
            Text("Riflo")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()
            Toggle(isOn: Binding(
                get: { appState.hostEnabled },
                set: { _ in appState.toggleHost() }
            )) {
                Text("Paylaş")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var deviceList: some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                if appState.devices.isEmpty {
                    Text("Ağda cihaz aranıyor…")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
                ForEach(appState.devices) { device in
                    DeviceRow(device: device, trusted: appState.trustedPeerIds.contains(device.peerId)) {
                        appState.connect(to: device) { peerId in
                            openWindow(id: "session", value: peerId)
                        }
                    } onTrust: {
                        appState.trust(device)
                    }
                }
            }
        }
        .frame(maxHeight: 300)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = appState.hostError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.red.opacity(0.9))
                    .lineLimit(2)
            }
            HStack {
                Text(appState.hostPeerId.isEmpty ? "" : "Kimlik: \(appState.hostPeerId.prefix(12))…")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer()
                Button("Çıkış") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct DeviceRow: View {
    let device: DiscoveredDevice
    let trusted: Bool
    let onConnect: () -> Void
    let onTrust: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "laptopcomputer")
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name.isEmpty ? "Bilinmeyen cihaz" : device.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                Text(device.ip.isEmpty ? "LAN" : "\(device.ip):\(device.port)")
                    .font(.system(size: 9, design: .monospaced).monospacedDigit())
                    .foregroundStyle(Color(red: 0.17, green: 0.56, blue: 0.68))
            }
            Spacer()

            if trusted {
                Button("Bağlan") {
                    onConnect()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(red: 0.11, green: 0.44, blue: 0.59), in: Capsule())
            } else {
                Button("Güven") {
                    onTrust()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(.white.opacity(0.12), in: Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(hovering ? .white.opacity(0.06) : .clear)
        .onHover { hovering = $0 }
    }
}
