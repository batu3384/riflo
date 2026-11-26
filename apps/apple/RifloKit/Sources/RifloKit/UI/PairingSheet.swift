import SwiftUI

/// Eşleştirme: karşı cihazın ekranındaki 6 haneli kod. Altı hane girilince
/// kendiliğinden gönderilir; başarıda oturum hemen açılır.
struct PairingSheet: View {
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
        VStack(spacing: 22) {
            Image(systemName: device.symbol)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Riflo.accent)
                .padding(.top, 8)
            VStack(spacing: 6) {
                Text("\(device.displayName) ile eşleş")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("O cihazda Riflo › Bu Mac › Yeni cihaz ekle'de görünen 6 haneli kodu girin.")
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
                Button("Vazgeç", role: .cancel) { dismiss() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                Button {
                    submit()
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text("Eşleş ve bağlan") }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(code.count != 6 || working)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("riflo-pair-submit")
            }
            #if os(iOS)
            Button("QR kodu tara", systemImage: "qrcode.viewfinder") { scanning = true }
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

/// Ağda görünmeyen (ör. internetteki) bir cihaza kimliğiyle bağlanma.
struct ConnectByIdSheet: View {
    let onConnect: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var peerId = ""

    private var valid: Bool {
        let trimmed = peerId.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count == 64 && trimmed.allSatisfy(\.isHexDigit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Kimlikle bağlan").font(.title2.weight(.semibold))
            Text("Cihaz aynı ağda değilse, o cihazda Bu Mac › Cihaz kimliği'nde görünen 64 karakterlik kimliği yapıştırın. Cihazla önceden eşleşmiş olmanız gerekir.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Cihaz kimliği", text: $peerId, axis: .vertical)
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...3)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            HStack {
                Spacer()
                Button("Vazgeç", role: .cancel) { dismiss() }
                    .buttonStyle(.glass)
                Button("Bağlan") { onConnect(peerId) }
                    .buttonStyle(.glassProminent)
                    .disabled(!valid)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        #if os(macOS)
        .frame(width: 460)
        #endif
        .presentationDetents([.medium])
    }
}
