import RifloKit
import SwiftUI

/// Ana pencere: solda bölümler, sağda içerik. Varsayılan bölüm "Cihazlar".
struct MainWindow: View {
    let model: AppModel
    // dil değişiminde sidebar ve alt ağacın tazelenmesi için body'de okunur
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    @State private var section: Section = .devices
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sidebarSelection
    @State private var hoveredSection: Section?

    enum Section: Hashable {
        case devices, thisMac, settings

        var title: String {
            switch self {
            case .devices: L10n.s("Cihazlar")
            case .thisMac: L10n.s("Bu Mac")
            case .settings: L10n.s("Ayarlar")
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
        let _ = appLanguage
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 228, max: 268)
        } detail: {
            ZStack {
                AmbientBackground()
                pageContent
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
                Text("Riflo").font(.system(.headline, design: .rounded).weight(.bold))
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
            LinearGradient(
                stops: [.init(color: Riflo.workspacePanelTop, location: 0),
                        .init(color: Riflo.workspaceRail, location: 0.32)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.16), value: section)
    }

    private func sidebarButton(_ item: Section) -> some View {
        let selected = section == item
        return Button { reveal(item) } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 22)
                    .foregroundStyle(selected ? AnyShapeStyle(Riflo.brand) : AnyShapeStyle(.secondary))
                Text(item.title)
                    .font(.callout.weight(selected ? .semibold : .medium))
                Spacer(minLength: 0)
                if item == .thisMac {
                    Circle()
                        .fill(model.host.activeSessions > 0 ? Riflo.warning : (model.host.running ? Riflo.online : Color.white.opacity(0.22)))
                        .frame(width: 7, height: 7)
                        .shadow(color: model.host.activeSessions > 0 ? Riflo.warning.opacity(0.7) : (model.host.running ? Riflo.online.opacity(0.7) : .clear), radius: 4)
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
        .onHover { hovering in
            if hovering { hoveredSection = item }
            else if hoveredSection == item { hoveredSection = nil }
        }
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
            } else if hoveredSection == item {
                RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.07))
            }
        }
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Seçim kapsülü kayar. İçerik tek karede değişir; iki sayfa aynı anda çizilmez.
    private func reveal(_ next: Section) {
        section = next
    }

    @ViewBuilder private var pageContent: some View {
        switch section {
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
            ClientSettingsForm(directory: model.directory, showsBackdrop: false, showsTitle: true)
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

        override func layout() {
            super.layout()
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
                WindowChrome.muteScrollers(content)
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

    /// Yerleşimden sonra oluşan kaydırma alanlarının çubuğunu kapatır.
    private static func muteScrollers(_ view: NSView) {
        if let scroll = view as? NSScrollView {
            var changed = false
            if scroll.scrollerStyle != .overlay {
                scroll.scrollerStyle = .overlay
                changed = true
            }
            if !scroll.autohidesScrollers {
                scroll.autohidesScrollers = true
                changed = true
            }
            if scroll.hasVerticalScroller {
                scroll.hasVerticalScroller = false
                changed = true
            }
            if scroll.hasHorizontalScroller {
                scroll.hasHorizontalScroller = false
                changed = true
            }
            if changed { scroll.tile() }
        }
        view.subviews.forEach(muteScrollers)
    }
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
                Text(L10n.s("Bu Mac'i iPhone'dan kontrol edin")).font(.headline)
                Text(L10n.s("Uzaktan erişim kapalı — iPhone ve diğer cihazlar bu Mac'i göremez. Açtığınızda yalnızca eşleştirdiğiniz cihazlar bağlanabilir."))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("\(L10n.s("Uzaktan erişimi aç"))") {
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
