import SwiftUI
import RifloCore
import RifloMedia

/// Bağlanırken / koptuğunda ekranın ortasındaki durum kartı.
struct SessionStatusOverlay: View {
    let session: RemoteSession
    let onClose: () -> Void

    var body: some View {
        switch session.state {
        case .connecting:
            card {
                ProgressView().controlSize(.large)
                Text("\(session.device.displayName) bağlanıyor…").font(.headline)
                Text(session.device.isOnline ? "Yerel ağ" : "İnternet üzerinden — biraz sürebilir")
                    .font(.callout).foregroundStyle(.secondary)
                if session.device.isPaired {
                    Text("Karşı cihaz onay istiyorsa orada \"İzin Ver\"e basın.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Vazgeç", action: onClose).buttonStyle(.glass)
            }
        case .reconnecting(let attempt):
            card {
                ProgressView().controlSize(.large)
                Text("Bağlantı yeniden kuruluyor…").font(.headline)
                Text("Deneme \(attempt)/4 · ağ geçişi veya kısa bir kesinti olabilir")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Bağlantıyı kes", action: onClose).buttonStyle(.glass)
            }
        case .failed(let message):
            card {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Riflo.warning)
                Text("Bağlantı kurulamadı").font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Kapat", action: onClose).buttonStyle(.glass)
                    Button("Tekrar dene") { session.reconnect() }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        case .connected where !session.hasVideo:
            card {
                ProgressView()
                Text("Görüntü bekleniyor…").font(.callout).foregroundStyle(.secondary)
            }
        default:
            EmptyView()
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12, content: content)
            .padding(26)
            .frame(maxWidth: 360)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("riflo-session-status")
    }
}

/// Canlı ölçüm etiketi: "60 fps · 12 ms". Renk gecikmeye göre değişir.
struct SessionStatsLabel: View {
    let session: RemoteSession
    // izleme modu görünür olsun: kullanıcı neden tıklamaların gitmediğini anlamalı

    private var color: Color {
        guard let rtt = session.stats.rttMs else { return .secondary }
        return rtt < 40 ? Riflo.online : (rtt < 100 ? Riflo.warning : Riflo.danger)
    }

    @State private var showDetail = false

    var body: some View {
        Button { showDetail.toggle() } label: {
            HStack(spacing: 6) {
                if session.viewOnly {
                    Image(systemName: "eye").font(.caption2.weight(.bold)).foregroundStyle(Riflo.warning)
                }
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text)
                    .font(.caption.monospacedDigit())
                    .accessibilityIdentifier(session.hasVideo ? "riflo-video-frames" : "riflo-stats")
            }
        }
        .buttonStyle(.plain)
        .help("Bağlantı detayları")
        .popover(isPresented: $showDetail, arrowEdge: .top) {
            ConnectionDetailPanel(session: session)
                .padding(16)
        }
    }

    private var text: String {
        var parts = ["\(session.stats.fps) fps"]
        if let latency = session.stats.latencyMs ?? session.stats.rttMs { parts.append(String(format: "%.0f ms", latency)) }
        return parts.joined(separator: " · ")
    }

    private var detail: String {
        let stats = session.stats
        var lines = ["\(session.path) · \(stats.codec)"]
        if stats.videoSize.width > 0 { lines.append("\(Int(stats.videoSize.width))×\(Int(stats.videoSize.height))") }
        if let rtt = stats.rttMs { lines.append(String(format: "Ağ gecikmesi %.1f ms", rtt)) }
        if let latency = stats.latencyMs { lines.append(String(format: "Ekran gecikmesi %.1f ms", latency)) }
        return lines.joined(separator: "\n")
    }
}

/// Dosya aktarımı bildirimi — alttan kayan cam şerit.
struct TransferToast: View {
    let session: RemoteSession
    var body: some View {
        if let text = session.transferText {
            HStack(spacing: 10) {
                if session.transferActive { ProgressView().controlSize(.small) }
                else { Image(systemName: "checkmark.circle.fill").foregroundStyle(Riflo.online) }
                Text(text).font(.callout).lineLimit(1)
                    .accessibilityIdentifier("riflo-transfer-progress")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// Sistem kısayolları menüsü — karşı cihazın platformuna göre.
struct ShortcutsMenu: View {
    let session: RemoteSession
    let onTypeText: () -> Void

    var body: some View {
        Menu {
            Section(session.device.platform == .windows ? "Windows kısayolları" : "Mac kısayolları") {
                ForEach(session.shortcuts) { shortcut in
                    Button(shortcut.title, systemImage: shortcut.symbol) { session.send(shortcut) }
                }
            }
            Divider()
            Button("Metin gönder…", systemImage: "text.cursor", action: onTypeText)
        } label: {
            Image(systemName: "command")
        }
        .accessibilityLabel("Kısayollar")
        .accessibilityIdentifier("riflo-shortcuts-menu")
    }
}

/// Uzun metni ya da parolayı tuş vuruşu olarak gönderir.
struct TypeTextSheet: View {
    let session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var pressReturn = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Metin gönder").font(.system(.title2, design: .rounded).weight(.bold))
            Text("Yazdığınız metin, imlecin bulunduğu yere tuş tuş yazılır. Parola alanlarında da çalışır.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Metin", text: $text, axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            Toggle("Sonunda Enter'a bas", isOn: $pressReturn)
            HStack {
                Spacer()
                Button("Vazgeç", role: .cancel) { dismiss() }.buttonStyle(.glass)
                Button("Gönder") {
                    session.typeText(pressReturn ? text + "\n" : text)
                    dismiss()
                }
                .buttonStyle(.glassProminent)
                .disabled(text.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        #if os(macOS)
        .frame(width: 460)
        #endif
        .presentationDetents([.medium])
        .onAppear { focused = true }
    }
}

/// Kalite ve ekran seçimi menüsü — iki platformda aynı içerik.
struct SessionOptionsMenu: View {
    @Bindable var session: RemoteSession

    var body: some View {
        Menu {
            Picker("Görüntü kalitesi", selection: $session.quality) {
                ForEach(RemoteSession.Quality.allCases) { Text($0.label).tag($0) }
            }
            if session.monitors.count > 1 {
                Picker("Ekran", selection: Binding(get: { session.activeMonitor }, set: { session.selectMonitor($0) })) {
                    ForEach(session.monitors, id: \.monitor_id) { monitor in
                        Text("Ekran \(monitor.monitor_id + 1) · \(monitor.width)×\(monitor.height)").tag(monitor.monitor_id)
                    }
                }
            }
            Toggle("Sesi kapat", isOn: $session.audioMuted)
            Toggle("Yalnızca izle (kontrol etme)", isOn: $session.viewOnly)
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .accessibilityLabel("Oturum seçenekleri")
        .accessibilityIdentifier("riflo-quality-menu")
    }
}

extension View {
    /// Gelen dosya teklifi — kullanıcı açıkça kabul etmeden hiçbir şey yazılmaz.
    func fileOfferAlert(_ session: RemoteSession) -> some View {
        alert("Dosya alınsın mı?", isPresented: Binding(
            get: { session.incomingOffer != nil },
            // butonlar kararı kendisi verir; kapanış sırası kabulü reddetmesin
            set: { _ in }
        )) {
            Button("Kabul") { session.acceptIncomingOffer() }
            Button("Reddet", role: .cancel) { session.rejectIncomingOffer() }
        } message: {
            if let offer = session.incomingOffer {
                Text("\(session.device.displayName) \"\(offer.name)\" dosyasını gönderiyor (\(ByteCountFormatter.string(fromByteCount: Int64(offer.size), countStyle: .file))).")
            }
        }
    }
}

/// Bağlantı kalitesi detay paneli — telemetri ızgarası.
struct ConnectionDetailPanel: View {
    let session: RemoteSession

    var body: some View {
        let stats = session.stats
        VStack(alignment: .leading, spacing: 10) {
            Text("Bağlantı")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                GridRow {
                    Text("Yol").foregroundStyle(.secondary)
                    Text(session.path).font(.system(.body, design: .monospaced))
                }
                GridRow {
                    Text("Codec").foregroundStyle(.secondary)
                    Text(stats.codec).font(.system(.body, design: .monospaced))
                }
                if stats.videoSize.width > 0 {
                    GridRow {
                        Text("Çözünürlük").foregroundStyle(.secondary)
                        Text("\(Int(stats.videoSize.width))×\(Int(stats.videoSize.height))")
                            .font(.system(.body, design: .monospaced))
                    }
                }
                GridRow {
                    Text("Kare hızı").foregroundStyle(.secondary)
                    Text("\(stats.fps) fps").font(.system(.body, design: .monospaced))
                }
                if let rtt = stats.rttMs {
                    GridRow {
                        Text("Ağ gecikmesi").foregroundStyle(.secondary)
                        Text(String(format: "%.1f ms", rtt)).font(.system(.body, design: .monospaced))
                    }
                }
                if let latency = stats.latencyMs {
                    GridRow {
                        Text("Ekran gecikmesi").foregroundStyle(.secondary)
                        Text(String(format: "%.1f ms", latency)).font(.system(.body, design: .monospaced))
                    }
                }
                GridRow {
                    Text("Kalite").foregroundStyle(.secondary)
                    Text(session.quality.label).font(.system(.body, design: .monospaced))
                }
                if session.receivingAudio {
                    GridRow {
                        Text("Ses").foregroundStyle(.secondary)
                        Text("Açık").font(.system(.body, design: .monospaced))
                    }
                }
            }
        }
        .frame(minWidth: 240)
    }
}

/// Oturum içi sohbet paneli — iki platformda aynı.
public struct ChatMessageItem: Identifiable {
    public let id = UUID()
    public let text: String
    public let fromMe: Bool
    public init(text: String, fromMe: Bool) {
        self.text = text
        self.fromMe = fromMe
    }
}

/// Sohbet paneli — veri kaynağından bağımsız; client RemoteSession'a, host kendi store'una bağlar.
public struct ChatPanel: View {
    let messages: [ChatMessageItem]
    let onSend: (String) -> Void
    var onAppearAction: () -> Void = {}
    @State private var draft = ""
    @FocusState private var focused: Bool

    public init(messages: [ChatMessageItem], onSend: @escaping (String) -> Void, onAppearAction: @escaping () -> Void = {}) {
        self.messages = messages
        self.onSend = onSend
        self.onAppearAction = onAppearAction
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if messages.isEmpty {
                            Text("Karşı tarafla yazışın — mesajlar uçtan uca şifreli gider.")
                                .font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 30)
                        }
                        ForEach(messages) { message in
                            HStack {
                                if message.fromMe { Spacer(minLength: 40) }
                                Text(message.text)
                                    .font(.callout)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(message.fromMe ? Riflo.accent.opacity(0.85) : Color.secondary.opacity(0.18),
                                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .foregroundStyle(message.fromMe ? .white : .primary)
                                    .textSelection(.enabled)
                                if !message.fromMe { Spacer(minLength: 40) }
                            }
                            .id(message.id)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: messages.count) {
                    // panel açıkken gelen mesajlar okunmuş sayılır — rozet şişmez
                    onAppearAction()
                    if let last = messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
                TextField("Mesaj", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    #if os(iOS)
                    .textInputAutocapitalization(.sentences)
                    #endif
                    .onSubmit(send)
                    .accessibilityIdentifier("riflo-chat-input")
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Gönder")
                .accessibilityIdentifier("riflo-chat-send")
            }
            .padding(10)
        }
        .frame(minWidth: 300, minHeight: 320)
        .onAppear {
            onAppearAction()
            focused = true
        }
    }

    private func send() {
        onSend(draft)
        draft = ""
    }
}

/// Sohbet düğmesi — okunmamış rozetiyle. Sunum platformda (sheet/popover).
struct ChatBadge: View {
    let count: Int
    var body: some View {
        if count > 0 {
            Text(count > 9 ? "9+" : "\(count)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .padding(4)
                .background(Riflo.danger, in: .circle)
        }
    }
}
