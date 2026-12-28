import Foundation

/// One snapshot per device in a folder chosen by the user. A peer never writes
/// another device's file. Local notification, proxy and privacy settings stay local.
struct DeviceSnapshot: Codable {
    let deviceID: UUID
    let revision: UUID
    let payload: BackupBundle

    init(deviceID: UUID, bundle: BackupBundle) {
        self.deviceID = deviceID
        revision = UUID()
        var data = bundle
        data.settings = [:]
        payload = data
    }

    func localizing(to settings: [String: String]) -> BackupBundle {
        var incoming = payload
        incoming.settings = settings
        incoming.settings.removeValue(forKey: BackupBundle.legacyKey)
        return incoming
    }

    func encoded() throws -> Data {
        try payload.validate()
        guard payload.settings.isEmpty else { throw StoreError.invalidRecord }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ bytes: Data) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: bytes)
        guard value.payload.settings.isEmpty else { throw StoreError.invalidRecord }
        try value.payload.validate()
        return value
    }

    func changes(from local: BackupBundle) -> SnapshotChanges {
        let current = Dictionary(uniqueKeysWithValues: local.holdings.map { ($0.id, $0) })
        let incoming = Dictionary(uniqueKeysWithValues: payload.holdings.map { ($0.id, $0) })
        let localTrades = Set((local.trades ?? []).map(\.id))
        let otherTrades = Set((payload.trades ?? []).map(\.id))
        let shared = Set(current.keys).intersection(incoming.keys)
        return SnapshotChanges(
            added: Set(incoming.keys).subtracting(current.keys).count,
            localOnly: Set(current.keys).subtracting(incoming.keys).count,
            changed: shared.filter { current[$0] != incoming[$0] }.count,
            newTrades: otherTrades.subtracting(localTrades).count,
            localTrades: localTrades.subtracting(otherTrades).count)
    }
}

struct SnapshotChanges: Equatable {
    let added: Int
    let localOnly: Int
    let changed: Int
    let newTrades: Int
    let localTrades: Int
}

/// File IO is isolated from UI and database work. Only the dedicated subfolder
/// is scanned. A malformed peer file cannot silently replace a valid snapshot.
actor SyncFolder {
    let folder: URL
    let deviceID: UUID
    init(directory: URL, deviceID: UUID) {
        folder = directory.appendingPathComponent("PanBar-Sync", isDirectory: true)
        self.deviceID = deviceID
    }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".panbar") }

    func publish(_ bundle: BackupBundle) throws {
        let packet = DeviceSnapshot(deviceID: deviceID, bundle: bundle)
        let bytes = try packet.encoded()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try bytes.write(to: file(deviceID), options: .atomic)
    }

    func peers() throws -> [DeviceSnapshot] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return [] }
        let urls = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let ids = urls.filter { $0.pathExtension == "panbar" }.compactMap {
            UUID(uuidString: $0.deletingPathExtension().lastPathComponent)
        }.filter { $0 != deviceID }
        return try ids.map { try read($0) }.sorted { $0.payload.exportedAt > $1.payload.exportedAt }
    }

    func read(_ id: UUID, expecting revision: UUID? = nil) throws -> DeviceSnapshot {
        let url = file(id)
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 64 * 1024 * 1024 else {
            throw StoreError.invalidRecord
        }
        let snapshot = try DeviceSnapshot.decode(Data(contentsOf: url))
        guard snapshot.deviceID == id, revision == nil || snapshot.revision == revision else { throw StoreError.changed }
        return snapshot
    }
}
