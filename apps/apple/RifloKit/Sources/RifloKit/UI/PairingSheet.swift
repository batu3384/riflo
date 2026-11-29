import SwiftUI

/// Eşleştirme: karşı cihazın ekranındaki 6 haneli kod. Altı hane girilince
/// kendiliğinden gönderilir; başarıda oturum hemen açılır.
struct PairingSheet: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let directory: DeviceDirectory
    let device: Device
    let onPaired: (Device) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @State private var scanning = false
    @FocusState private var focused: Bool

    var body: some View {
        let _ = appLanguage
        VStack(spacing: 22) {
            Image(systemName: device.symbol)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Riflo.accent)
                .padding(.top, 8)
            VStack(spacing: 6) {
                Text(L10n.f("%@ ile eşleş", device.displayName))
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(L10n.s("O cihazda Riflo'da görünen 6 haneli eşleştirme kodunu girin."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            CodeField(code: $code, focused: $focused, disabled: working)
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Riflo.danger)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            }
            HStack(spacing: 12) {
                Button("\(L10n.s("Vazgeç"))", role: .cancel) { dismiss() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                Button {
                    submit()
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text(L10n.s("Eşleş ve bağlan")) }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(code.count != 6 || working)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("riflo-pair-submit")
            }
            #if os(iOS)
            Button("\(L10n.s("QR kodu tara"))", systemImage: "qrcode.viewfinder") { scanning = true }
                .font(.callout)
            #endif
        }
        .padding(28)
        #if os(macOS)
        .frame(width: 420)
        #endif
        .presentationDetents([.medium])
        .onAppear { focused = true }
        .onChange(of: code) { _, value in
            error = nil
            if value.count == 6 { submit() }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $scanning) {
            QrScannerView { payload in
                scanning = false
                Task { await pair(qr: payload) }
            } onDismiss: {
                scanning = false
            }
            .ignoresSafeArea()
        }
        #endif
    }

    private func submit() {
        guard code.count == 6, !working else { return }
        working = true
        Task {
            do {
                try await directory.pair(device, pin: code)
                onPaired(directory.device(id: device.id) ?? device)
            } catch {
                withAnimation { self.error = error.localizedDescription }
                code = ""
                focused = true
            }
            working = false
        }
    }

    private func pair(qr payload: String) async {
        working = true
        do {
            onPaired(try await directory.pair(qr: payload))
        } catch {
            self.error = error.localizedDescription
        }
        working = false
    }
}

/// Altı kutu; gerçek giriş görünmez bir metin alanından gelir (yapıştırma çalışır).
struct CodeField: View {
    @Binding var code: String
    var focused: FocusState<Bool>.Binding
    let disabled: Bool

    var body: some View {
        ZStack {
            TextField("", text: Binding(
                get: { code },
                set: { code = String($0.filter(\.isNumber).prefix(6)) }
            ))
            .focused(focused)
            #if os(iOS)
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            #endif
            .opacity(0.02)
            .disabled(disabled)
            .accessibilityIdentifier("riflo-pin-field")

            HStack(spacing: 10) {
                ForEach(0..<6, id: \.self) { index in
                    let chars = Array(code)
                    let active = index == chars.count && focused.wrappedValue
                    Text(index < chars.count ? String(chars[index]) : "")
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .frame(width: 44, height: 54)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(active ? Riflo.accent : .primary.opacity(0.1), lineWidth: active ? 2 : 1)
                        }
                }
            }
            .allowsHitTesting(false)
        }
        .onTapGesture { focused.wrappedValue = true }
    }
}

/// Başka ağdaki (internet) bir cihaza bağlanma: kimlik + ilk seferde eşleştirme kodu.
struct ConnectByIdSheet: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let directory: DeviceDirectory
    let onOpen: (RemoteSession) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var peerId = ""
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @State private var scanning = false
    @FocusState private var codeFocused: Bool

    private var trimmedId: String { peerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private var validId: Bool { trimmedId.count == 64 && trimmedId.allSatisfy(\.isHexDigit) }
    private var alreadyPaired: Bool { directory.device(id: trimmedId)?.isPaired == true }

    var body: some View {
        let _ = appLanguage
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "globe")
                    .font(.title2)
                    .foregroundStyle(Riflo.brand)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular, in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.s("Uzaktaki cihaza bağlan")).font(.system(.title2, design: .rounded).weight(.bold))
                    Text(L10n.s("Farklı ağdaki cihazlar için — uçtan uca şifreli")).font(.caption).foregroundStyle(.secondary)
                }
            }
            #if os(iOS)
            Button {
                scanning = true
            } label: {
                Label("\(L10n.s("Karşı cihazın ekranındaki QR kodu tara"))", systemImage: "qrcode.viewfinder")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .disabled(working)
            .accessibilityIdentifier("riflo-remote-scan")
            Text(L10n.s("ya da kimlikle")).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            #endif
            Text(L10n.s("Karşı bilgisayarda Riflo'da görünen cihaz kimliğini yapıştırın. İlk bağlantıda oradaki eşleştirme kodunu da girin; sonraki bağlantılarda kod gerekmez."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(L10n.s("Cihaz kimliği (64 karakter)"), text: $peerId, axis: .vertical)
                .font(.system(.callout, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...3)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            if validId && !alreadyPaired {
                Text(L10n.s("Eşleştirme kodu")).font(.callout.weight(.semibold))
                CodeField(code: $code, focused: $codeFocused, disabled: working)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.callout).foregroundStyle(Riflo.danger)
            }
            HStack {
                Spacer()
                Button("\(L10n.s("Vazgeç"))", role: .cancel) { dismiss() }.buttonStyle(.glass)
                Button {
                    submit()
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text(alreadyPaired ? L10n.s("Bağlan") : L10n.s("Eşleş ve bağlan")) }
                }
                .buttonStyle(.glassProminent)
                .disabled(!validId || working || (!alreadyPaired && code.count != 6))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("riflo-remote-connect")
            }
        }
        .padding(26)
        #if os(macOS)
        .frame(width: 480)
        #endif
        .presentationDetents([.large])
        #if os(iOS)
        .fullScreenCover(isPresented: $scanning) {
            QrScannerView { payload in
                scanning = false
                scanned(payload)
            } onDismiss: {
                scanning = false
            }
            .ignoresSafeArea()
        }
        #endif
    }

    /// QR: kimlik + tek kullanımlık kod. Aynı ağda değilsek eşleşme internet yolundan yapılır.
    private func scanned(_ payload: String) {
        working = true
        error = nil
        Task {
            do {
                let device = try await directory.pair(qr: payload)
                if let session = directory.connect(device) { onOpen(session) }
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }

    private func submit() {
        if alreadyPaired {
            if let session = directory.connect(peerId: trimmedId) { onOpen(session) }
            return
        }
        working = true
        error = nil
        Task {
            do {
                if let session = try await directory.pairRemote(peerId: trimmedId, pin: code) { onOpen(session) }
            } catch {
                self.error = error.localizedDescription
                code = ""
            }
            working = false
        }
    }
}
