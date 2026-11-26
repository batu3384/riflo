import RifloKit
import SwiftUI

/// Ana pencere: solda bölümler, sağda içerik. Varsayılan bölüm "Cihazlar".
struct MainWindow: View {
    let model: AppModel
    @State private var section: Section? = .devices
    @State private var query = ""
    @Environment(\.openWindow) private var openWindow

    enum Section: Hashable {
        case devices, thisMac, settings
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                HStack(spacing: 10) {
                    BrandMark(size: 30)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Riflo").font(.system(.headline, design: .rounded).weight(.bold))
                        Text(model.host.running ? "Bu Mac paylaşımda" : "Uzaktan masaüstü")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)
                .selectionDisabled()
                Label("Cihazlar", systemImage: "rectangle.on.rectangle").tag(Section.devices)
                Label {
                    HStack {
                        Text("Bu Mac")
                        Spacer()
                        Circle()
                            .fill(model.host.activeSessions > 0 ? Riflo.warning : (model.host.running ? Riflo.online : .clear))
                            .frame(width: 7, height: 7)
                    }
                } icon: {
                    Image(systemName: "macmini")
                }
                .tag(Section.thisMac)
                Label("Ayarlar", systemImage: "gearshape").tag(Section.settings)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            switch section ?? .devices {
            case .devices:
                LibraryView(
                    directory: model.directory, query: $query,
                    banner: model.host.running ? nil : AnyView(SharingPrompt(host: model.host))
                ) { session in
                    openWindow(id: "session", value: session.id)
                }
                .searchable(text: $query, placement: .toolbar, prompt: "Cihaz ara")
                .navigationTitle("")
            case .thisMac:
                ThisMacView(host: model.host)
            case .settings:
                ClientSettingsForm(directory: model.directory)
                    .navigationTitle("Ayarlar")
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { model.start() }
        .onReceive(NotificationCenter.default.publisher(for: .rifloShowThisMac)) { _ in section = .thisMac }
        .onReceive(NotificationCenter.default.publisher(for: .rifloOpenSession)) { note in
            if let id = note.object as? String { openWindow(id: "session", value: id) }
        }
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
