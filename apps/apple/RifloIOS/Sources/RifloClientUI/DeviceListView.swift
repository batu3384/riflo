#if os(iOS)
import RifloCore
import SwiftUI

/// LAN'daki host cihazları listeleyen ana ekran — spec'in compact bar gereksinimine uygun.
public struct DeviceListView: View {
    @ObservedObject var controller: ClientSessionController
    @State private var pinTarget: DiscoveredDevice?
    @State private var pinDigits = ""
    @State private var pairFailed = false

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
                            pairFailed = false
                            pinDigits = ""
                            pinTarget = device
                        } label: {
                            Label(device.name, systemImage: "desktopcomputer")
                        }
                    }
                }
            }
            .alert("Eşleştirme PIN'i", isPresented: Binding(
                get: { pinTarget != nil },
                set: { if !$0 { pinTarget = nil } }
            )) {
                TextField("6 haneli PIN", text: $pinDigits)
                    .keyboardType(.numberPad)
                Button("Bağlan") {
                    guard let device = pinTarget else { return }
                    let pin = pinDigits
                    pinTarget = nil
                    controller.pair(to: device, pin: pin) { ok in
                        // trust önceden kurulmuşsa pair PIN single-use yüzünden fail edebilir —
                        // connect yine de denenir: trusted peer'da başarır, değilse hata ekranı
                        pairFailed = !ok
                        controller.connect(to: device)
                    }
                }
                .disabled(pinDigits.count != 6)
                Button("Vazgeç", role: .cancel) { pinTarget = nil }
            } message: {
                Text(pairFailed
                    ? "Eşleştirme başarısız — host ekranındaki PIN'i kontrol edin"
                    : "Host ekranında gösterilen PIN'i girin")
            }
            .navigationTitle("Riflo")
            .navigationDestination(isPresented: .constant(controller.state == .connected)) {
                SessionView(controller: controller)
            }
        }
        .onAppear {
            controller.startDiscovery()
            controller.startNetworkMonitoring()
        }
    }
}
#endif
