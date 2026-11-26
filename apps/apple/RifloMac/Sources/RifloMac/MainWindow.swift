import RifloKit
import SwiftUI

/// Ana pencere: solda bölümler, sağda içerik. Varsayılan bölüm "Cihazlar".
struct MainWindow: View {
    let model: AppModel
    @State private var section: Section? = .devices
    @Environment(\.openWindow) private var openWindow

    enum Section: Hashable {
        case devices, thisMac, settings
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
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
                LibraryView(directory: model.directory) { session in
                    openWindow(id: "session", value: session.id)
                }
                .navigationTitle("Cihazlar")
            case .thisMac:
                ThisMacView(host: model.host)
            case .settings:
                ClientSettingsForm(directory: model.directory)
                    .navigationTitle("Ayarlar")
            }
        }
        .onAppear { model.start() }
        .onReceive(NotificationCenter.default.publisher(for: .rifloShowThisMac)) { _ in section = .thisMac }
        .onReceive(NotificationCenter.default.publisher(for: .rifloOpenSession)) { note in
            if let id = note.object as? String { openWindow(id: "session", value: id) }
        }
    }
}

extension Notification.Name {
    static let rifloShowThisMac = Notification.Name("riflo.showThisMac")
    static let rifloOpenSession = Notification.Name("riflo.openSession")
}
