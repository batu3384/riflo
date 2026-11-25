#if os(iOS)
import SwiftUI

/// LAN'daki host cihazları listeleyen ana ekran — spec'in compact bar gereksinimine uygun.
public struct DeviceListView: View {
    @ObservedObject var controller: ClientSessionController

    public init(controller: ClientSessionController) {
        self.controller = controller
    }

    public var body: some View {
        NavigationStack {
            Group {
                if controller.devices.isEmpty {
                    ContentUnavailableView(
                        "Cihaz aranıyor",
                        systemImage: "bonjour",
                        description: Text("Aynı ağda bir Riflo host açın")
                    )
                } else {
                    List(controller.devices, id: \.peerId) { device in
                        Button {
                            controller.connect(to: device)
                        } label: {
                            Label(device.name, systemImage: "desktopcomputer")
                        }
                    }
                }
            }
            .navigationTitle("Riflo")
            .navigationDestination(isPresented: .constant(controller.state == .connected)) {
                SessionView(controller: controller)
            }
        }
        .onAppear { controller.startDiscovery() }
    }
}
#endif
