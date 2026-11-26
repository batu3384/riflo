import SwiftUI

/// Ana ekran: cihazlarım ve yakındakiler. Tek dokunuşla bağlan; eşleşmemiş
/// cihaz için kod sorulur, ardından oturum hemen açılır.
public struct LibraryView: View {
    @Bindable var directory: DeviceDirectory
    let onOpen: (RemoteSession) -> Void
    @State private var query = ""
    @State private var pairing: Device?
    @State private var connectById = false

    public init(directory: DeviceDirectory, onOpen: @escaping (RemoteSession) -> Void) {
        self.directory = directory
        self.onOpen = onOpen
    }

    private var filtered: [Device] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return directory.devices }
        return directory.devices.filter { $0.displayName.localizedCaseInsensitiveContains(trimmed) }
    }

    private var columns: [GridItem] {
        #if os(macOS)
        [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 20)]
        #else
        [GridItem(.adaptive(minimum: 158, maximum: 260), spacing: 14)]
        #endif
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                switch directory.status {
                case .starting:
                    StartingView()
                case .failed(let message):
                    ContentUnavailableView("Riflo başlatılamadı", systemImage: "exclamationmark.triangle", description: Text(message))
                case .ready:
                    if directory.devices.isEmpty {
                        EmptyLibrary()
                    } else {
                        let paired = filtered.filter(\.isPaired)
                        let nearby = filtered.filter { !$0.isPaired }
                        // yakında bulunan yeni cihazlar az sayıdadır ve hemen eylem ister: üstte
                        if !nearby.isEmpty {
                            section("Yakındaki cihazlar", detail: "Eşleşmek için dokunun", devices: nearby)
                        }
                        if !paired.isEmpty {
                            section("Cihazlarım", detail: "\(paired.count)", devices: paired)
                        }
                        if paired.isEmpty && nearby.isEmpty {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 20)
        }
        .searchable(text: $query, prompt: "Cihaz ara")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    connectById = true
                } label: {
                    Label("Kimlikle bağlan", systemImage: "link")
                }
                .help("Ağda görünmeyen bir cihaza kimliğiyle bağlan")
            }
        }
        .sheet(item: $pairing) { device in
            PairingSheet(directory: directory, device: device) { paired in
                pairing = nil
                if let session = directory.connect(paired) { onOpen(session) }
            }
        }
        .sheet(isPresented: $connectById) {
            ConnectByIdSheet { peerId in
                connectById = false
                if let session = directory.connect(peerId: peerId) { onOpen(session) }
            }
        }
    }

    private var horizontalPadding: CGFloat {
        #if os(macOS)
        28
        #else
        16
        #endif
    }

    private func section(_ title: String, detail: String?, devices: [Device]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: title, detail: detail)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(devices) { device in
                    DeviceCard(device: device, session: directory.sessions[device.id]) {
                        open(device)
                    }
                    .contextMenu { menu(for: device) }
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for device: Device) -> some View {
        if device.isPaired {
            Button("Bağlan", systemImage: "play.display") { open(device) }
            if device.canWake && !device.isOnline {
                Button("Uyandır", systemImage: "power") { directory.wake(device) }
            }
            Divider()
            Button("Cihazı unut", systemImage: "trash", role: .destructive) { directory.forget(device) }
        } else {
            Button("Eşleş", systemImage: "link.badge.plus") { pairing = device }
        }
    }

    private func open(_ device: Device) {
        guard device.isPaired else {
            pairing = device
            return
        }
        if let session = directory.connect(device) { onOpen(session) }
    }
}

struct DeviceCard: View {
    let device: Device
    let session: RemoteSession?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                DevicePreview(device: device)
                    .overlay(alignment: .topTrailing) {
                        if session?.isAlive == true {
                            Label("Açık", systemImage: "dot.radiowaves.left.and.right")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .glassEffect(.regular.tint(Riflo.accent.opacity(0.5)), in: .capsule)
                                .padding(8)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if hovering {
                            Text(device.isPaired ? "Bağlan" : "Eşleş")
                                .font(.callout.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .glassEffect(.regular.tint(Riflo.accent).interactive(), in: .capsule)
                                .foregroundStyle(.white)
                                .padding(10)
                                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        }
                    }
                HStack(spacing: 10) {
                    Image(systemName: device.symbol)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(device.displayName)
                                .font(.headline)
                                .lineLimit(1)
                            StatusDot(online: device.isOnline)
                        }
                        Text(device.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if !device.isPaired {
                        Image(systemName: "link.badge.plus")
                            .foregroundStyle(Riflo.accent)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
            }
            .background(.background.secondary)
            .clipShape(RoundedRectangle(cornerRadius: Riflo.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Riflo.cardRadius, style: .continuous)
                    .strokeBorder(.primary.opacity(hovering ? 0.18 : 0.07), lineWidth: 1)
            }
            .shadow(color: .black.opacity(hovering ? 0.16 : 0.06), radius: hovering ? 14 : 6, y: hovering ? 6 : 2)
            .scaleEffect(hovering ? 1.015 : 1)
            .contentShape(RoundedRectangle(cornerRadius: Riflo.cardRadius))
        }
        .buttonStyle(.plain)
        .onHover { value in withAnimation(.snappy(duration: 0.18)) { hovering = value } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(device.displayName)
        .accessibilityValue(device.statusText)
        .accessibilityHint(device.isPaired ? "Bağlanır" : "Eşleştirme kodu sorar")
        .accessibilityIdentifier("device-\(device.id)")
    }
}

/// Kimlik anahtar zincirinden yüklenirken. macOS izin penceresi başka bir pencerenin
/// arkasında kalabildiği için bekleme uzarsa ne yapılacağı söylenir.
private struct StartingView: View {
    @State private var slow = false
    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Riflo hazırlanıyor…").foregroundStyle(.secondary)
            if slow {
                Text("Cihaz kimliği anahtar zincirinden okunuyor. Bir izin penceresi açıldıysa \"Her Zaman İzin Ver\"i seçin.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 280)
        .task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation { slow = true }
        }
    }
}

private struct EmptyLibrary: View {
    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(Riflo.accent)
                .symbolEffect(.variableColor.iterative, options: .repeating)
            VStack(spacing: 6) {
                Text("Cihaz aranıyor").font(.title2.weight(.semibold))
                Text("Kontrol etmek istediğiniz bilgisayarda Riflo'yu açın ve uzaktan erişimi etkinleştirin. Aynı ağdaysa burada kendiliğinden görünür.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 420)
            }
            VStack(alignment: .leading, spacing: 10) {
                Step(number: 1, text: "Kontrol edilecek Mac'te: Riflo › Bu Mac › Uzaktan erişim")
                Step(number: 2, text: "Orada \"Yeni cihaz ekle\" ile kodu gösterin")
                Step(number: 3, text: "Burada cihaza dokunup kodu girin")
            }
            .padding(18)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(maxWidth: .infinity, minHeight: 360)
    }

    private struct Step: View {
        let number: Int
        let text: String
        var body: some View {
            HStack(spacing: 12) {
                Text("\(number)")
                    .font(.callout.weight(.bold))
                    .frame(width: 26, height: 26)
                    .background(Riflo.accent.opacity(0.15), in: Circle())
                    .foregroundStyle(Riflo.accent)
                Text(text).font(.callout)
            }
        }
    }
}
