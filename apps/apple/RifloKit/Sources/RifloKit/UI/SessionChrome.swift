import SwiftUI
import RifloCore
import RifloMedia

/// Bağlanırken / koptuğunda ekranın ortasındaki durum kartı.
struct SessionStatusOverlay: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let session: RemoteSession
    let onClose: () -> Void

    var body: some View {
        let _ = appLanguage
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: bottomPinned ? .bottom : .center)
            .padding(.bottom, bottomPinned ? 20 : 0)
            .animation(.snappy(duration: 0.22), value: bottomPinned)
    }

    private var bottomPinned: Bool {
        if case .reconnecting(_) = session.state { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        switch session.state {
        case .connecting:
            card {
                Image(systemName: session.device.symbol)
                    .font(.title2.weight(.medium))
                    .foregroundStyle(Riflo.brand)
                    .frame(width: 52, height: 52)
                    .glassEffect(.regular, in: .circle)
                ProgressView().controlSize(.large)
                Text(L10n.f("%@ bağlanıyor…", session.device.displayName)).font(.headline)
                Text(session.device.isOnline ? L10n.s("Yerel ağ") : L10n.s("İnternet üzerinden — biraz sürebilir"))
                    .font(.callout).foregroundStyle(.secondary)
                if session.device.isPaired {
                    Text(L10n.s("Karşı cihaz onay istiyorsa orada \"İzin Ver\"e basın."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("\(L10n.s("Vazgeç"))", action: onClose).buttonStyle(.glass)
            }
        case .reconnecting(let attempt):
            card {
                ProgressView().controlSize(.large)
                Text(L10n.s("Bağlantı yeniden kuruluyor…")).font(.headline)
                Text(L10n.f("Deneme %d/4", attempt))
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("\(L10n.s("Bağlantıyı kes"))", action: onClose).buttonStyle(.glass)
            }
        case .failed(let message, let untrusted):
            card {
                Image(systemName: untrusted ? "lock.slash" : "wifi.exclamationmark")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Riflo.warning)
                Text(untrusted ? L10n.s("Yeniden eşleştirme gerekli") : L10n.s("Bağlantı kurulamadı")).font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if untrusted {
                    // yeniden denemek boşuna: host bu cihazı tanımadıkça her deneme
                    // aynı redle biter — kullanıcı listeye dönüp cihaza dokunarak
                    // yeni kodla eşleştirme akışını açar
                    Button("\(L10n.s("Cihazlara dön"))", action: onClose)
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    HStack {
                        Button("\(L10n.s("Kapat"))", action: onClose).buttonStyle(.glass)
                        Button("\(L10n.s("Tekrar dene"))") { session.reconnect() }
                            .buttonStyle(.glassProminent)
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
        case .connected where session.videoPaused:
            card {
                Image(systemName: "pause.circle")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Riflo.brand)
                Text(L10n.s("Görüntü durdu")).font(.headline)
                Text(L10n.s("Bağlantı ve ses sürüyor. Uygulamaya dönünce görüntü devam eder."))
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        case .connected where !session.hasVideo:
            card {
                ProgressView()
                Text(L10n.s("Görüntü bekleniyor…")).font(.headline)
                Button(L10n.s("Vazgeç"), action: onClose).buttonStyle(.glass)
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
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let session: RemoteSession
    // izleme modu görünür olsun: kullanıcı neden tıklamaların gitmediğini anlamalı

    private var color: Color {
        guard let rtt = session.stats.rttMs else { return .secondary }
        return rtt < 40 ? Riflo.online : (rtt < 100 ? Riflo.warning : Riflo.danger)
    }

    @State private var showDetail = false

    var body: some View {
        let _ = appLanguage
        Button { showDetail.toggle() } label: {
            HStack(spacing: 6) {
                if session.viewOnly {
                    Image(systemName: "eye").font(.caption2.weight(.bold)).foregroundStyle(Riflo.warning)
                }
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text)
                    .font(.caption.monospacedDigit())
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(session.hasVideo ? "riflo-video-frames" : "riflo-stats")
        .help(L10n.s("Bağlantı detayları"))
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
        if let rtt = stats.rttMs { lines.append(String(format: L10n.s("Ağ gecikmesi %.1f ms"), rtt)) }
        if let latency = stats.latencyMs { lines.append(String(format: "Ekran gecikmesi %.1f ms", latency)) }
        return lines.joined(separator: "\n")
    }
}

/// Dosya aktarımı bildirimi — alttan kayan cam şerit. Her aktarım kendi satırında
/// ilerler; eşzamanlı aktarımlar üst üste listelenir (en fazla üç satır + doluluk sayacı).
struct TransferToast: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let session: RemoteSession

    private static let maxRows = 3

    var body: some View {
        let _ = appLanguage
        if !session.transfers.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(session.transfers.prefix(Self.maxRows)) { item in
                    row(item, marked: item.id == session.transfers.first?.id)
                }
                if session.transfers.count > Self.maxRows {
                    Text(L10n.f("+%d aktarım", session.transfers.count - Self.maxRows))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(minWidth: 240, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func row(_ item: RemoteSession.TransferItem, marked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                transferMark(item)
                Text(item.text).font(.callout.weight(.medium)).lineLimit(1)
                    .if(marked) { $0.accessibilityIdentifier("riflo-transfer-progress") }
            }
            if item.status == .active, let fraction = item.fraction {
                Capsule()
                    .fill(.white.opacity(0.16))
                    .frame(width: 240, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(Riflo.brand)
                            .frame(width: max(4, 240 * fraction), height: 4)
                    }
                    .clipShape(Capsule())
                    .accessibilityLabel(L10n.s("Aktarım ilerlemesi"))
                    .accessibilityValue(L10n.f("%d yüzde", Int((fraction * 100).rounded())))
            }
        }
    }

    @ViewBuilder private func transferMark(_ item: RemoteSession.TransferItem) -> some View {
        switch item.status {
        case .active:
            ProgressView().controlSize(.small)
        case .success:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Riflo.online)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(Riflo.danger)
        case .cancelled:
            Image(systemName: "minus.circle.fill").foregroundStyle(Riflo.warning)
        }
    }
}

private extension View {
    @ViewBuilder func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition { transform(self) } else { self }
    }
}

/// Sistem kısayolları menüsü — karşı cihazın platformuna göre.
struct ShortcutsMenu: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let session: RemoteSession
    let onTypeText: () -> Void
    /// iOS panel idle timer reset — menu item taps live outside the panel hierarchy
    var onInteract: () -> Void = {}

    var body: some View {
        let _ = appLanguage
        Menu {
            Section(session.device.platform == .windows ? L10n.s("Windows kısayolları") : L10n.s("Mac kısayolları")) {
                ForEach(session.shortcuts) { shortcut in
                    Button(shortcut.title, systemImage: shortcut.symbol) { session.send(shortcut); onInteract() }
                }
            }
            Divider()
            Button("\(L10n.s("Metin gönder…"))", systemImage: "text.cursor") { onTypeText(); onInteract() }
        } label: {
            Image(systemName: "command")
        }
        .accessibilityLabel(L10n.s("Kısayollar"))
        .accessibilityIdentifier("riflo-shortcuts-menu")
    }
}

/// Uzun metni ya da parolayı tuş vuruşu olarak gönderir.
struct TypeTextSheet: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var pressReturn = false
    @FocusState private var focused: Bool

    var body: some View {
        let _ = appLanguage
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.s("Metin gönder")).font(.system(.title2, design: .rounded).weight(.bold))
            Text(L10n.s("Yazdığınız metin, imlecin bulunduğu yere tuş tuş yazılır. Parola alanlarında da çalışır."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(L10n.s("Metin"), text: $text, axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            Toggle(L10n.s("Sonunda Enter'a bas"), isOn: $pressReturn)
            HStack {
                Spacer()
                Button("\(L10n.s("Vazgeç"))", role: .cancel) { dismiss() }.buttonStyle(.glass)
                Button("\(L10n.s("Gönder"))") {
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

/// Görüntü kalitesi — menüye gömülü değil; oturum açıkken tek dokunuş.
struct QualitySwitch: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    @Bindable var session: RemoteSession
    var embedded = false
    var onPick: () -> Void = {}

    var body: some View {
        let _ = appLanguage
        HStack(spacing: 2) {
            ForEach(RemoteSession.Quality.allCases) { item in
                let on = session.quality == item
                Button {
                    session.quality = item
                    onPick()
                } label: {
                    Text(item.label)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: embedded ? nil : .infinity, minHeight: embedded ? 28 : 44)
                        .padding(.horizontal, embedded ? 8 : 2)
                        .foregroundStyle(on ? Color.white : Color.white.opacity(0.72))
                }
                .buttonStyle(.plain)
                .background { if on { Capsule().fill(Riflo.brand) } }
                .accessibilityLabel(item.label)
                .accessibilityHint(item.hint)
                .accessibilityAddTraits(on ? .isSelected : AccessibilityTraits())
            }
        }
        .padding(embedded ? 2 : 3)
        .modifier(QualityChrome(embedded: embedded))
        .help(session.quality.hint)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.s("Görüntü kalitesi"))
        .overlay(alignment: .bottom) {
            if !embedded {
                Text(session.quality.hint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .offset(y: 22)
            }
        }
        .padding(.bottom, embedded ? 0 : 18)
        .animation(.snappy(duration: 0.18), value: session.quality)
    }
}

private struct QualityChrome: ViewModifier {
    var embedded: Bool
    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content.glassEffect(.regular, in: Capsule())
        }
    }
}

/// Çok ekranlı oturumda araç çubuğuna gömülen kompakt ekran seçici.
/// macOS'ta görünür; iOS alan tasarrufu için seçimi seçenekler menüsünde tutar.
struct MonitorSegments: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    @Bindable var session: RemoteSession

    var body: some View {
        let _ = appLanguage
        HStack(spacing: 2) {
            if session.device.platform != .windows {
                segment(id: 255, title: L10n.s("Tümü"), detail: L10n.s("Tümü"))
            }
            ForEach(session.monitors, id: \.monitor_id) { monitor in
                segment(
                    id: monitor.monitor_id,
                    title: "\(Int(monitor.monitor_id) + 1)",
                    detail: L10n.f("Ekran %d · %d×%d", Int(monitor.monitor_id) + 1, monitor.width, monitor.height)
                )
            }
        }
        .padding(2)
    }

    private func segment(id: UInt8, title: String, detail: String) -> some View {
        let on = session.activeMonitor == id
        return Button {
            session.selectMonitor(id)
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(minHeight: 28)
                .foregroundStyle(on ? Color.white : Color.white.opacity(0.72))
                .background { if on { Capsule().fill(Riflo.brand) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(detail)
        .accessibilityAddTraits(on ? .isSelected : AccessibilityTraits())
        .help(detail)
    }
}

/// Viewport kontrol menüsü — fit / 1:1 ve merkez-focal continuous zoom.
/// Sayısal değer zoom çarpanıdır (%100 varsayılan); semboller ve oranlar
/// dil-bağımsız olduğu için bu küçük kontrol yeni l10n anahtarı eklemez.
struct ViewportMenu: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let viewport: SessionViewport
    /// iOS panel idle timer reset — menu item taps live outside the panel hierarchy
    var onInteract: () -> Void = {}

    var body: some View {
        let _ = appLanguage
        Menu {
            Button(L10n.s("Ekrana sığdır"), systemImage: "arrow.down.right.and.arrow.up.left") {
                viewport.setMode(.fit)
                onInteract()
            }
            Button("1:1 / 100%", systemImage: "rectangle") {
                viewport.setMode(.actualSize)
                onInteract()
            }
            Divider()
            Button("+", systemImage: "plus.magnifyingglass") {
                viewport.zoomStep(1.25)
                onInteract()
            }
            Button("\(viewport.zoomPercent)%", systemImage: "arrow.counterclockwise") {
                viewport.resetZoom()
                onInteract()
            }
            Button("−", systemImage: "minus.magnifyingglass") {
                viewport.zoomStep(0.8)
                onInteract()
            }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "magnifyingglass")
                Text("\(viewport.zoomPercent)%")
                    .font(.caption2.monospacedDigit())
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
        }
        .accessibilityLabel("Zoom")
        .accessibilityIdentifier("riflo-viewport-menu")
    }
}

/// Ekran ve oturum seçenekleri. Kalite ayrı durur; burada yalnızca ekran, ses ve izleme kalır.
struct SessionOptionsMenu: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    @Bindable var session: RemoteSession
    /// iOS panel idle timer reset — menu item taps live outside the panel hierarchy
    var onInteract: () -> Void = {}
    /// macOS çok ekran seçimini araç çubuğunda gösterir; iOS'ta menüde kalır.
    var showsMonitorPicker = true

    var body: some View {
        let _ = appLanguage
        Menu {
            if showsMonitorPicker && session.monitors.count > 1 {
                Picker(L10n.s("Ekran"), selection: Binding(get: { session.activeMonitor }, set: { session.selectMonitor($0); onInteract() })) {
                    if session.device.platform != .windows {
                        Text(L10n.s("Tümü")).tag(UInt8(255))
                    }
                    ForEach(session.monitors, id: \.monitor_id) { monitor in
                        Text(L10n.f("Ekran %d · %d×%d", monitor.monitor_id + 1, monitor.width, monitor.height)).tag(monitor.monitor_id)
                    }
                }
            }
            Toggle(L10n.s("Sesi kapat"), isOn: Binding(get: { session.audioMuted }, set: { session.audioMuted = $0; onInteract() }))
            Toggle(L10n.s("Yalnızca izle (kontrol etme)"), isOn: Binding(get: { session.viewOnly }, set: { session.viewOnly = $0; onInteract() }))
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .accessibilityLabel(L10n.s("Oturum seçenekleri"))
        .accessibilityIdentifier("riflo-quality-menu")
    }
}

func isUserCancellation(_ error: Error) -> Bool {
    let ns = error as NSError
    return ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError
}

extension View {
    /// Gelen dosya teklifi — kullanıcı açıkça kabul etmeden hiçbir şey yazılmaz.
    func fileOfferAlert(_ session: RemoteSession) -> some View {
        alert("\(L10n.s("Dosya alınsın mı?"))", isPresented: Binding(
            get: { session.incomingOffer != nil },
            // butonlar kararı kendisi verir; kapanış sırası kabulü reddetmesin
            set: { _ in }
        )) {
            Button("\(L10n.s("Kabul"))") { session.acceptIncomingOffer() }
            Button("\(L10n.s("Reddet"))", role: .cancel) { session.rejectIncomingOffer() }
        } message: {
            if let offer = session.incomingOffer {
                Text(L10n.f("%@ \"%@\" dosyasını gönderiyor (%@).", session.device.displayName, offer.name, ByteCountFormatter.string(fromByteCount: Int64(offer.size), countStyle: .file)))
            }
        }
    }
}

/// Bağlantı kalitesi detay paneli — telemetri ızgarası.
struct ConnectionDetailPanel: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let session: RemoteSession

    var body: some View {
        let _ = appLanguage
        let stats = session.stats
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.s("Bağlantı"))
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                GridRow {
                    Text(L10n.s("Yol")).foregroundStyle(.secondary)
                    Text(session.path).font(.system(.body, design: .monospaced))
                }
                GridRow {
                    Text("Codec").foregroundStyle(.secondary)
                    Text(stats.codec).font(.system(.body, design: .monospaced))
                }
                if stats.videoSize.width > 0 {
                    GridRow {
                        Text(L10n.s("Çözünürlük")).foregroundStyle(.secondary)
                        Text("\(Int(stats.videoSize.width))×\(Int(stats.videoSize.height))")
                            .font(.system(.body, design: .monospaced))
                    }
                }
                GridRow {
                    Text(L10n.s("Kare hızı")).foregroundStyle(.secondary)
                    Text("\(stats.fps) fps").font(.system(.body, design: .monospaced))
                }
                if let rtt = stats.rttMs {
                    GridRow {
                        Text(L10n.s("Ağ gecikmesi")).foregroundStyle(.secondary)
                        Text(String(format: "%.1f ms", rtt)).font(.system(.body, design: .monospaced))
                    }
                }
                if let latency = stats.latencyMs {
                    GridRow {
                        Text(L10n.s("Ekran gecikmesi")).foregroundStyle(.secondary)
                        Text(String(format: "%.1f ms", latency)).font(.system(.body, design: .monospaced))
                    }
                }
                GridRow {
                    Text(L10n.s("Kalite")).foregroundStyle(.secondary)
                    Text(session.quality.label).font(.system(.body, design: .monospaced))
                }
                if session.receivingAudio {
                    GridRow {
                        Text(L10n.s("Ses")).foregroundStyle(.secondary)
                        Text(L10n.s("Açık")).font(.system(.body, design: .monospaced))
                    }
                }
            }
        }
        .frame(minWidth: 240)
    }
}

/// Oturum içi sohbet paneli — iki platformda aynı.
public struct ChatMessageItem: Identifiable {
    public let id: UUID
    public let text: String
    public let fromMe: Bool
    public init(id: UUID = UUID(), text: String, fromMe: Bool) {
        self.id = id
        self.text = text
        self.fromMe = fromMe
    }
}

/// Sohbet paneli — veri kaynağından bağımsız; client RemoteSession'a, host kendi store'una bağlar.
public struct ChatPanel: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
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

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        let _ = appLanguage
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if messages.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.title2)
                                    .foregroundStyle(Riflo.brand)
                                Text(L10n.s("Karşı tarafla yazışın")).font(.headline)
                                Text(L10n.s("Mesajlar uçtan uca şifreli gider."))
                                    .font(.callout).foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 36)
                            .padding(.horizontal, 24)
                        }
                        ForEach(messages) { message in
                            HStack(alignment: .bottom, spacing: 0) {
                                if message.fromMe { Spacer(minLength: 48) }
                                Text(message.text)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .foregroundStyle(.white)
                                    .background {
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .fill(message.fromMe ? AnyShapeStyle(Riflo.brand) : AnyShapeStyle(Color.white.opacity(0.10)))
                                            .overlay {
                                                if !message.fromMe {
                                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                                        .strokeBorder(.white.opacity(0.08))
                                                }
                                            }
                                    }
                                if !message.fromMe { Spacer(minLength: 48) }
                            }
                            .id(message.id)
                        }
                    }
                    .padding(14)
                    .animation(.snappy(duration: 0.22), value: messages.count)
                }
                .rifloHideScrollLine()
                .onChange(of: messages.count) {
                    onAppearAction()
                    if let last = messages.last {
                        withAnimation(.snappy(duration: 0.22)) { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .onAppear {
                    if let last = messages.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            HStack(spacing: 8) {
                TextField(L10n.s("Mesaj"), text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.white.opacity(0.08), in: Capsule())
                    #if os(iOS)
                    .textInputAutocapitalization(.sentences)
                    .submitLabel(.send)
                    #endif
                    .onSubmit(send)
                    .accessibilityIdentifier("riflo-chat-input")
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.body.weight(.bold))
                        .foregroundStyle(canSend ? Color.white : Color.white.opacity(0.35))
                        .frame(width: 44, height: 44)
                        .background(canSend ? AnyShapeStyle(Riflo.brand) : AnyShapeStyle(Color.white.opacity(0.10)), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel(L10n.s("Gönder"))
                .accessibilityIdentifier("riflo-chat-send")
            }
            .padding(12)
        }
        .frame(minWidth: 320, minHeight: 360)
        .onAppear {
            onAppearAction()
            focused = true
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onSend(text)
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
