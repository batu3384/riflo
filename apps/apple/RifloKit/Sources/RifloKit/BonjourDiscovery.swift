#if os(iOS)
import Darwin
import Foundation
import Network
import RifloCore

/// iOS keşfi Apple Bonjour (NWBrowser) ile yapılır. Rust tarafındaki mDNS ham
/// multicast soketi kullanır; iOS buna yalnızca Apple onaylı `multicast`
/// entitlement'ıyla izin verir, gerçek iPhone'da hiçbir cihaz görünmezdi.
///
/// Adres, host adının mDNSResponder üzerinden çözülmesiyle (`getaddrinfo`) alınır.
/// Aynı çözümleme 20 sn'de bir canlılık kontrolü olarak tekrarlanır: kapatılan ya da
/// uykuya geçen cihaz "goodbye" göndermese de adres kaydı düşünce listeden çıkar.
final class BonjourDiscovery: @unchecked Sendable {
    private struct Service {
        let peerId: String
        let host: String
        let fields: [String: String]
        var online = false
        var failures = 0
    }

    private let queue = DispatchQueue(label: "riflo.bonjour")
    private let resolver = DispatchQueue(label: "riflo.bonjour.resolve", attributes: .concurrent)
    private var browser: NWBrowser?
    private var services: [String: Service] = [:]
    private var timer: DispatchSourceTimer?
    private var pathMonitor: NWPathMonitor?
    private var onEvent: @Sendable (DiscoveryEvent) -> Void = { _ in }

    func start(onEvent: @escaping @Sendable (DiscoveryEvent) -> Void) {
        // ağ değişimi (Wi-Fi↔Ethernet, VPN, uyanma): tarayıcıyı sıfırdan kur,
        // yoksa eski arayüzden gelen bayat kayıtlar cihazları yanlış gösterir
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            self?.queue.async { [weak self] in self?.restartBrowser() }
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
        queue.async { [self] in
            self.onEvent = onEvent
            startBrowser()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 20, repeating: 20)
            timer.setEventHandler { [weak self] in self?.revalidate() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        queue.async { [self] in
            browser?.cancel()
            browser = nil
            timer?.cancel()
            timer = nil
        }
    }

    private func restartBrowser() {
        browser?.cancel()
        browser = nil
        startBrowser()
    }

    private func startBrowser() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_riflo._udp", domain: nil), using: .udp)
        browser.browseResultsChangedHandler = { [weak self] _, changes in
            for change in changes { self?.handle(change) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            // ağ kesintisinde tarayıcı ölür; birkaç saniye sonra yeniden kurulur
            guard case .failed = state else { return }
            self?.queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.browser === browser else { return }
                browser.cancel()
                self.startBrowser()
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    private func handle(_ change: NWBrowser.Result.Change) {
        switch change {
        case .added(let result), .changed(_, let result, _):
            guard case .service(let name, _, _, _) = result.endpoint,
                  case .bonjour(let txt) = result.metadata else { return }
            let fields = txt.dictionary
            guard fields["v"] == "1", let peerId = fields["id"], !peerId.isEmpty else { return }
            // mdns-sd host adı servis örneğiyle aynıdır: "<örnek>.local."
            var service = Service(peerId: peerId, host: "\(name).local", fields: fields)
            service.online = services[name]?.online ?? false
            services[name] = service
            resolve(name)
        case .removed(let result):
            guard case .service(let name, _, _, _) = result.endpoint,
                  let service = services.removeValue(forKey: name) else { return }
            if service.online { onEvent(.lost(peerId: service.peerId)) }
        default:
            break
        }
    }

    private func revalidate() {
        for name in services.keys { resolve(name) }
    }

    private func resolve(_ name: String) {
        guard let host = services[name]?.host else { return }
        resolver.async { [weak self] in
            let address = Self.lookupIPv4(host)
            self?.queue.async { self?.finish(name, address: address) }
        }
    }

    private func finish(_ name: String, address: String?) {
        guard var service = services[name] else { return }
        guard let address else {
            // tek bir zaman aşımı (Wi-Fi uyanması vb.) cihazı listeden düşürmesin
            service.failures += 1
            services[name] = service
            if service.online, service.failures >= 2 {
                service.online = false
                services[name] = service
                onEvent(.lost(peerId: service.peerId))
            }
            return
        }
        service.online = true
        service.failures = 0
        services[name] = service
        let fields = service.fields
        let device = DiscoveredDevice(
            peerId: service.peerId,
            name: fields["name"] ?? "",
            ip: address,
            port: fields["p4"].flatMap(UInt16.init) ?? 0,
            macHex: fields["mac"].flatMap { $0.count == 12 ? $0 : nil },
            platform: fields["os"]
        )
        if let mac = device.macHex { RifloHostHandle.cacheWolMac(peerId: device.peerId, macHex: mac) }
        guard device.port != 0 else { return }
        onEvent(.found(device))
    }

    /// LAN IPv4 adresi; döngü (127.x) adresleri atlanır.
    private static func lookupIPv4(_ host: String) -> String? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(result) }
        for pointer in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let addr = pointer.pointee.ai_addr else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, pointer.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: buffer)
            if !text.hasPrefix("127.") { return text }
        }
        return nil
    }
}
#endif
