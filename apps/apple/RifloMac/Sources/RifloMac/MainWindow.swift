import RifloKit
import SwiftUI

/// Ana pencere: solda bölümler, sağda içerik. Varsayılan bölüm "Cihazlar".
struct MainWindow: View {
    let model: AppModel
    @State private var section: Section = .devices
    /// Görünen sayfa. Seçim anında değişmez; kısa kararma bitince takılmadan değişir.
    @State private var page: Section = .devices
    @State private var pageShown = true
    @State private var pageToken = 0
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sidebarSelection

    enum Section: Hashable {
        case devices, thisMac, settings

        var title: String {
            switch self {
            case .devices: "Cihazlar"
            case .thisMac: "Bu Mac"
            case .settings: "Ayarlar"
            }
        }

        var symbol: String {
            switch self {
            case .devices: "rectangle.on.rectangle"
            case .thisMac: "macmini"
            case .settings: "gearshape"
            }
        }

        var shortcut: KeyEquivalent {
            switch self {
            case .devices: "1"
            case .thisMac: "2"
            case .settings: "3"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 228, max: 268)
        } detail: {
            ZStack {
                AmbientBackground()
                pageContent
                    .opacity(pageShown ? 1 : 0.42)
                    .offset(y: pageShown ? 0 : 8)
            }
            .toolbarBackground(.hidden, for: .windowToolbar)
            .rifloHideScrollLine()
        }
        .navigationSplitViewStyle(.balanced)
        .preferredColorScheme(.dark)
        .background(WindowChrome())
        .onAppear { model.start() }
        .onReceive(NotificationCenter.default.publisher(for: .rifloShowThisMac)) { _ in reveal(.thisMac) }
        .onReceive(NotificationCenter.default.publisher(for: .rifloOpenSession)) { note in
            if let id = note.object as? String { openWindow(id: "session", value: id) }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                BrandMark(size: 36)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Riflo").font(.system(.headline, design: .rounded).weight(.bold))
                    Text(model.host.running ? "Bu Mac paylaşımda" : "Uzaktan masaüstü")
                        .font(.caption2).foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 12)

            ForEach([Section.devices, .thisMac, .settings], id: \.self) { item in
                sidebarButton(item)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            ZStack {
                Color(red: 0.07, green: 0.09, blue: 0.12)
                LinearGradient(colors: [Riflo.accent.opacity(0.16), .clear], startPoint: .top, endPoint: .center)
            }
            .ignoresSafeArea()
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.16), value: section)
    }

    private func sidebarButton(_ item: Section) -> some View {
        let selected = section == item
        return Button { reveal(item) } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "\(item.symbol).fill" : item.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 22)
                    .symbolEffect(.bounce, value: selected)
                    .foregroundStyle(selected ? AnyShapeStyle(Riflo.brand) : AnyShapeStyle(.secondary))
                Text(item.title)
                    .font(.callout.weight(selected ? .semibold : .medium))
                Spacer(minLength: 0)
                if item == .thisMac {
                    Circle()
                        .fill(model.host.activeSessions > 0 ? Riflo.warning : (model.host.running ? Riflo.online : Color.white.opacity(0.22)))
                        .frame(width: 7, height: 7)
                        .shadow(color: model.host.running ? Riflo.online.opacity(0.7) : .clear, radius: 4)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .foregroundStyle(selected ? Color.white : Color.white.opacity(0.78))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(item.shortcut, modifiers: .command)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Riflo.accent.opacity(0.22))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                LinearGradient(colors: [Riflo.accent.opacity(0.85), Riflo.cyan.opacity(0.28)], startPoint: .leading, endPoint: .trailing),
                                lineWidth: 1
                            )
                    }
                    .matchedGeometryEffect(id: "sidebar-selection", in: sidebarSelection)
            }
        }
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Seçim kapsülü hemen kayar. Sayfa, tek karede değişir; iki ağır ekran aynı anda çizilmez.
    private func reveal(_ next: Section) {
        let changed = section != next
        section = next
        guard changed || page != next || !pageShown else { return }
        guard !reduceMotion else {
            page = next
            pageShown = true
            return
        }
        pageToken += 1
        let token = pageToken
        let dim = pageShown
        if dim { withAnimation(.easeOut(duration: 0.08)) { pageShown = false } }
        Task { @MainActor in
            if dim { try? await Task.sleep(for: .milliseconds(90)) }
            guard token == pageToken else { return }
            page = next
            try? await Task.sleep(for: .milliseconds(16))
            guard token == pageToken else { return }
            withAnimation(.easeOut(duration: 0.22)) { pageShown = true }
        }
    }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case .devices:
            LibraryView(
                directory: model.directory,
                banner: model.host.running ? nil : AnyView(SharingPrompt(host: model.host)),
                showsBackdrop: false
            ) { session in
                openWindow(id: "session", value: session.id)
            }
        case .thisMac:
            ThisMacView(host: model.host, showsBackdrop: false)
        case .settings:
            VStack(alignment: .leading, spacing: 0) {
                Text("Ayarlar")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .padding(.leading, 28)
                    .padding(.top, 26)
                ClientSettingsForm(directory: model.directory, showsBackdrop: false)
            }
        }
    }
}

/// Pencere ve bölünmüş sütunların kaydırınca çizdiği başlık ayırıcısını kapatır.
private struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ChromeView(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) {
        (view as? ChromeView)?.apply()
    }

    private final class ChromeView: NSView {
        private var silenced = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            if !silenced {
                window.titlebarSeparatorStyle = .none
                window.titlebarAppearsTransparent = true
                if let root = window.contentViewController {
                    WindowChrome.silence(root)
                    silenced = true
                }
            }
            if let content = window.contentView {
                WindowChrome.hideScrollers(content)
            }
        }
    }

    private static func silence(_ controller: NSViewController) {
        if let split = controller as? NSSplitViewController {
            for item in split.splitViewItems {
                item.titlebarSeparatorStyle = .none
            }
        }
        controller.children.forEach(silence)
    }

    /// Sistem “kaydırma çubuklarını her zaman göster” ayarı SwiftUI gizlemesini yok sayıyor.
    /// Çubuk çizilmez; parmak ve tekerlek kaydırması scroll view'da kalır.
    private static func hideScrollers(_ view: NSView) {
        if let scroll = view as? NSScrollView {
            if !(scroll.verticalScroller is HiddenScroller) {
                scroll.verticalScroller = HiddenScroller()
            }
            if !(scroll.horizontalScroller is HiddenScroller) {
                scroll.horizontalScroller = HiddenScroller()
            }
            var insets = scroll.scrollerInsets
            if insets.right > -1 || insets.bottom > -1 {
                insets.right = -32
                insets.bottom = -32
                scroll.scrollerInsets = insets
            }
        }
        view.subviews.forEach(hideScrollers)
    }
}

/// Genişliği sıfır, çizimi yok. Kaydırma jesti scroll view'da kalır.
private final class HiddenScroller: NSScroller {
    override static func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 0 }
    override func draw(_ dirtyRect: NSRect) {}
}

/// Uzaktan erişim kapalıyken: iPhone'un bu Mac'i bulabilmesi için tek tık.
private struct SharingPrompt: View {
    let host: HostService

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "iphone.and.arrow.forward")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Riflo.brand)
                .frame(width: 52, height: 52)
                .glassEffect(.regular, in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                Text("Bu Mac'i iPhone'dan kontrol edin").font(.headline)
                Text("Uzaktan erişim kapalı — iPhone ve diğer cihazlar bu Mac'i göremez. Açtığınızda yalnızca eşleştirdiğiniz cihazlar bağlanabilir.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Uzaktan erişimi aç") {
                host.setEnabled(true)
                NotificationCenter.default.post(name: .rifloShowThisMac, object: nil)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("riflo-enable-sharing")
        }
        .padding(18)
        .glassEffect(.regular.tint(Riflo.accent.opacity(0.18)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

extension Notification.Name {
    static let rifloShowThisMac = Notification.Name("riflo.showThisMac")
    static let rifloOpenSession = Notification.Name("riflo.openSession")
}
