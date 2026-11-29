import SwiftUI
import UniformTypeIdentifiers

/// Uzak makinenin klasörü. Klasöre girilir, dosya indirilir, seçilen klasöre yüklenir.
public struct FileBrowser: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    @Bindable var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false

    public init(session: RemoteSession) {
        self.session = session
    }

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            Group {
                if let error = session.remoteListError, session.remoteFiles.isEmpty {
                    ContentUnavailableView("\(L10n.s("Klasör açılamadı"))", systemImage: "folder.badge.questionmark", description: Text(error))
                } else {
                    List(session.remoteFiles) { file in
                        Button {
                            if file.isDirectory {
                                session.openRemote(file)
                            } else {
                                session.downloadRemote(file)
                            }
                        } label: {
                            HStack {
                                Image(systemName: file.isDirectory ? "folder.fill" : "doc")
                                    .foregroundStyle(file.isDirectory ? Riflo.accent : .secondary)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name)
                                    if !file.isDirectory {
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if file.isDirectory {
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(session.remoteFolderTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    HStack {
                        if session.canLeaveRemoteFolder {
                            Button("\(L10n.s("Yukarı"))", systemImage: "chevron.up") { session.leaveRemoteFolder() }
                        }
                        Button("\(L10n.s("Kapat"))") { dismiss() }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("\(L10n.s("Yükle"))", systemImage: "square.and.arrow.up") { importing = true }
                        .disabled(session.remotePath.isEmpty)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                urls.forEach(session.uploadIntoRemote)
            }
        }
        .onAppear { session.refreshRemote() }
    }
}
