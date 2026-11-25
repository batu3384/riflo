import SwiftUI
import RifloClientUI

@main
struct RifloIOSApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// ClientSessionController init throws olduğu için iki aşamalı kurulum —
/// başarısız olursa (Metal/FFI yok) hata ekranı gösterilir.
struct RootView: View {
    @State private var controller: ClientSessionController?
    @State private var initError: String?

    var body: some View {
        Group {
            if let controller {
                DeviceListView(controller: controller)
            } else if let initError {
                ContentUnavailableView(
                    "Başlatılamadı",
                    systemImage: "exclamationmark.triangle",
                    description: Text(initError)
                )
            } else {
                ProgressView()
            }
        }
        .onAppear {
            guard controller == nil, initError == nil else { return }
            do {
                controller = try ClientSessionController()
            } catch {
                // String(describing:) CustomStringConvertible üzerinden case adını verir —
                // localizedDescription NSError bridge'e düşer ve sadece ordinal gösterir
                initError = String(describing: error)
            }
        }
    }
}
