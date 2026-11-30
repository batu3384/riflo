import SwiftUI

/// Bağlanan taraf ayarları — iki platformda aynı. Mac'e özgü paylaşım ayarları
/// "Bu Mac" bölümündedir.
public struct ClientSettingsForm: View {
    @Bindable private var preferences = Preferences.shared
    let directory: DeviceDirectory
    var showsBackdrop: Bool = true
    var showsTitle: Bool = false
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    @State private var copied = false
    @State private var forgetting: Device?
    @Environment(\.horizontalSizeClass) private var sizeClass

    public init(directory: DeviceDirectory, showsBackdrop: Bool = true, showsTitle: Bool = false) {
        self.directory = directory
        self.showsBackdrop = showsBackdrop
        self.showsTitle = showsTitle
    }

    public var body: some View {
        // okunmazsa başka ayardan değişen dil bu formu tazelemez
        let _ = appLanguage
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if showsTitle {
                    Text(L10n.s("Ayarlar"))
                        .font(.system(size: sizeClass == .compact ? 34 : 40, weight: .bold, design: .rounded))
                }
                card(L10n.s("Dil"), subtitle: nil) {
                    Picker(selection: Binding(
                        get: { appLanguage },
                        set: { appLanguage = $0; L10n.setPreference($0) }
                    )) {
                        Text(L10n.s("Sistem")).tag("system")
                        Text("Türkçe").tag("tr")
                        Text("English").tag("en")
                    } label: {
                        Text(L10n.s("Uygulama dili"))
                    }
                    .pickerStyle(.menu)
                    .frame(minHeight: 44)
                }
                card(L10n.s("Oturum"), subtitle: nil) {
                    SettingToggle(title: L10n.s("Panoyu paylaş"), detail: L10n.s("Kopyaladığınız metin ve görüntü karşı cihaza gider."), isOn: $preferences.clipboardSync)
                    #if os(iOS)
                    Divider().overlay(.white.opacity(0.08))
                    SettingToggle(
                        title: L10n.s("Dokunmatik mod"),
                        detail: L10n.s("Açıkken dokunduğunuz yer tıklanır. Kapalıyken parmak imleci kaydırır."),
                        isOn: $preferences.directTouch
                    )
                    #endif
                }
                card(L10n.s("Ağ"), subtitle: L10n.s("Açıkken internet üzerinden bağlantı kurulmaz. Değişiklik uygulama yeniden açılınca geçerli olur.")) {
                    SettingToggle(title: L10n.s("Yalnızca yerel ağ"), detail: nil, isOn: $preferences.lanOnly)
                }
                card(L10n.s("Bu cihaz"), subtitle: L10n.s("Uçtan uca şifreli. Yalnızca eşleştiğiniz cihazlar bağlanabilir; eşleştirme her cihaz için bir kez yapılır.")) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            identityLabel.frame(minWidth: 100, alignment: .leading)
                            copyIdentityButton.fixedSize(horizontal: true, vertical: false)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            identityLabel
                            copyIdentityButton
                        }
                    }
                }
                card(L10n.s("Eşleşmiş cihazlar"), subtitle: L10n.s("Bu cihazın kontrol edebildiği cihazlar")) {
                    if directory.pairedDevices.isEmpty {
                        Text(L10n.s("Henüz eşleşmiş cihaz yok."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(L10n.s("Karşı cihazda eşleştirme kodunu gösterin, sonra listeden ona dokunun."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(L10n.s("Unutulan cihazla açık oturum kapanır."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(directory.pairedDevices) { device in
                        HStack(spacing: 12) {
                            Image(systemName: device.symbol)
                                .foregroundStyle(Riflo.brand)
                                .frame(width: 28)
                            Text(device.displayName)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Button("\(L10n.s("Unut"))", role: .destructive) { forgetting = device }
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
        .alert("\(L10n.s("Cihaz unutulsun mu?"))", isPresented: Binding(
            get: { forgetting != nil },
            set: { if !$0 { forgetting = nil } }
        )) {
            Button("\(L10n.s("Vazgeç"))", role: .cancel) { forgetting = nil }
            Button("\(L10n.s("Unut"))", role: .destructive) {
                if let device = forgetting { directory.forget(device) }
                forgetting = nil
            }
        } message: {
            Text(L10n.f("%@ ile eşleşme kaldırılır. Açık oturum kapanır. Tekrar bağlanmak için karşı cihazda yeni bir eşleştirme kodu gerekir.", forgetting?.displayName ?? ""))
        }
    }

    private var identityLabel: some View {
        Text(directory.localPeerId.isEmpty ? L10n.s("Kimlik henüz yok") : directory.localPeerId)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var copyIdentityButton: some View {
        Button("\(L10n.s(copied ? "Kopyalandı" : "Kimliği kopyala"))", systemImage: copied ? "checkmark" : "doc.on.doc") {
            copy(directory.localPeerId)
            copied = true
        }
        .buttonStyle(.glass)
        .disabled(directory.localPeerId.isEmpty)
        .frame(minHeight: 44)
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
