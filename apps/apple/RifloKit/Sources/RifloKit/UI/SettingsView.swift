import SwiftUI

/// Bağlanan taraf ayarları — iki platformda aynı. Mac'e özgü paylaşım ayarları
/// "Bu Mac" bölümündedir.
public struct ClientSettingsForm: View {
    @Bindable private var preferences = Preferences.shared
    let directory: DeviceDirectory
    var showsBackdrop: Bool = true
    @State private var copied = false
    @State private var forgetting: Device?
    @Environment(\.horizontalSizeClass) private var sizeClass

    public init(directory: DeviceDirectory, showsBackdrop: Bool = true) {
        self.directory = directory
        self.showsBackdrop = showsBackdrop
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                card("Oturum", subtitle: nil) {
                    SettingToggle(title: "Panoyu paylaş", detail: "Kopyaladığınız metin ve görüntü karşı cihaza gider.", isOn: $preferences.clipboardSync)
                    #if os(iOS)
                    Divider().overlay(.white.opacity(0.08))
                    SettingToggle(
                        title: "Dokunmatik mod",
                        detail: "Açıkken dokunduğunuz yer tıklanır. Kapalıyken parmak imleci kaydırır.",
                        isOn: $preferences.directTouch
                    )
                    #endif
                }
                card("Ağ", subtitle: "Açıkken internet üzerinden bağlantı kurulmaz. Değişiklik uygulama yeniden açılınca geçerli olur.") {
                    SettingToggle(title: "Yalnızca yerel ağ", detail: nil, isOn: $preferences.lanOnly)
                }
                card("Bu cihaz", subtitle: "Uçtan uca şifreli. Yalnızca eşleştiğiniz cihazlar bağlanabilir; eşleştirme her cihaz için bir kez yapılır.") {
                    HStack(spacing: 12) {
                        Text(directory.localPeerId.isEmpty ? "Kimlik henüz yok" : directory.localPeerId)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button(copied ? "Kopyalandı" : "Kimliği kopyala", systemImage: copied ? "checkmark" : "doc.on.doc") {
                            copy(directory.localPeerId)
                            copied = true
                        }
                        .buttonStyle(.glass)
                        .disabled(directory.localPeerId.isEmpty)
                        .frame(minHeight: 44)
                    }
                }
                card("Eşleşmiş cihazlar", subtitle: directory.pairedDevices.isEmpty ? "Henüz eşleşmiş cihaz yok." : "Unutulan cihazla açık oturum kapanır.") {
                    if directory.pairedDevices.isEmpty {
                        Text("Karşı cihazda eşleştirme kodunu gösterin, sonra listeden ona dokunun.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(directory.pairedDevices) { device in
                        HStack(spacing: 12) {
                            Image(systemName: device.symbol)
                                .foregroundStyle(Riflo.brand)
                                .frame(width: 28)
                            Text(device.displayName)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Button("Unut", role: .destructive) { forgetting = device }
                                .buttonStyle(.borderless)
                                .frame(minHeight: 44)
                        }
                        if device.id != directory.pairedDevices.last?.id {
                            Divider().overlay(.white.opacity(0.08))
                        }
                    }
                }
            }
            .padding(sizeClass == .compact ? 18 : 28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .rifloHideScrollLine()
        .background { if showsBackdrop { AmbientBackground() } }
        .preferredColorScheme(.dark)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
        .alert("Cihaz unutulsun mu?", isPresented: Binding(
            get: { forgetting != nil },
            set: { if !$0 { forgetting = nil } }
        )) {
            Button("Vazgeç", role: .cancel) { forgetting = nil }
            Button("Unut", role: .destructive) {
                if let device = forgetting { directory.forget(device) }
                forgetting = nil
            }
        } message: {
            Text("\(forgetting?.displayName ?? "") ile eşleşme kaldırılır. Açık oturum kapanır. Tekrar bağlanmak için karşı cihazda yeni bir eşleştirme kodu gerekir.")
        }
    }

    private func card<Content: View>(_ title: String, subtitle: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

private struct SettingToggle: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.switch)
        .frame(minHeight: 44)
    }
}
