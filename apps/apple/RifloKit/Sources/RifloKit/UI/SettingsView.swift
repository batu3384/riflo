import SwiftUI

/// Bağlanan taraf ayarları — iki platformda aynı. Mac'e özgü paylaşım ayarları
/// "Bu Mac" bölümündedir.
public struct ClientSettingsForm: View {
    @Bindable private var preferences = Preferences.shared
    let directory: DeviceDirectory
    @State private var copied = false

    public init(directory: DeviceDirectory) {
        self.directory = directory
    }

    public var body: some View {
        Form {
            Section("Oturum") {
                Toggle("Panoyu paylaş", isOn: $preferences.clipboardSync)
                Toggle("Cihaz önizlemelerini sakla", isOn: $preferences.storePreviews)
            }
            Section {
                Toggle("Yalnızca yerel ağ", isOn: $preferences.lanOnly)
            } header: {
                Text("Ağ")
            } footer: {
                Text("Açıkken internet üzerinden bağlantı kurulmaz. Değişiklik uygulama yeniden açılınca geçerli olur.")
            }
            Section {
                LabeledContent("Kimlik") {
                    Text(directory.localPeerId.isEmpty ? "—" : "\(directory.localPeerId.prefix(8))…\(directory.localPeerId.suffix(8))")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Button(copied ? "Kopyalandı" : "Kimliği kopyala", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    copy(directory.localPeerId)
                    copied = true
                }
                .disabled(directory.localPeerId.isEmpty)
            } header: {
                Text("Bu cihaz")
            } footer: {
                Text("Uçtan uca şifreli. Yalnızca eşleştiğiniz cihazlar bağlanabilir; eşleştirme her cihaz için bir kez yapılır.")
            }
            Section("Eşleşmiş cihazlar") {
                if directory.pairedDevices.isEmpty {
                    Text("Henüz eşleşmiş cihaz yok").foregroundStyle(.secondary)
                }
                ForEach(directory.pairedDevices) { device in
                    HStack {
                        Label(device.displayName, systemImage: device.symbol)
                        Spacer()
                        Button("Unut", role: .destructive) { directory.forget(device) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(AmbientBackground())
        .preferredColorScheme(.dark)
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
