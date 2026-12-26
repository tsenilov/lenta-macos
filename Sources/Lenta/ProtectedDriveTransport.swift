import CryptoKit
import Foundation
import LentaCore

/// Drive names are routing hints. Only an authenticated v2 envelope establishes
/// the source of a history mutation, control message or settings snapshot.
@MainActor final class ProtectedDriveTransport {
    typealias Device = CloudTrustV2.Device
    typealias Intent = CloudPublicationGate.Intent

    enum Failure: Error, Equatable { case unconfirmed, alreadyApplied }

    enum Kind: String, Codable {
        case history, collections, settings, backup, archiveIndex, archivePart, removal, receipt, pairing

        var limit: Int {
            switch self {
            case .history, .backup, .archivePart: return OperationCodec.maximumBytes
            case .archiveIndex: return 8_000_000
            case .collections, .settings: return 1_100_000
            case .removal, .receipt: return 256_000
            case .pairing: return 400_000
            }
        }

        var maximumObjects: Int {
            switch self {
            case .history, .archivePart: return 30_000
            case .pairing: return 512
            default: return 2048
            }
        }
    }

    struct Object {
        let sender: Device
        let id: UUID
        let kind: Kind
        let generation: UInt64
        let applied: Bool
        fileprivate let remote: RemoteObject
    }

    /// The caller treats an advertisement as untrusted until both devices
    /// compare the fingerprint and validate the addressed proof locally.
    struct PairingOffer: Codable {
        let sender: Device
        let recipient: Data?
        let request: Data?
    }

    final class Publication {
        let intent: Intent
        var dispatched = false
        var rejected = false
        init(intent: Intent) { self.intent = intent }
    }

    private struct Outgoing: Codable {
        let intent: Intent
        let kind: Kind
        let payloadDigest: String
    }

    private let drive: GoogleDriveProvider
    private let trust: CloudTrustV2
    private let store: any SecretStore
    private let enabled: @MainActor () -> Bool
    private let account: String
    private let authorization: UUID
    private let scope: String
    private let prefix: String
    private var writing = false
    private var verified: [String: RemoteObject] = [:]
    private var pendingName: String { "protected-pending-" + scope }

    init(drive: GoogleDriveProvider, trust: CloudTrustV2, store: any SecretStore,
         isEnabled: @escaping @MainActor () -> Bool) throws {
        guard let account = drive.protectedAccount, drive.location.valid,
              trust.matches(account: account, folder: drive.location.folderID) else { throw HistoryError.invalidOperation }
        let status = try trust.status()
        self.drive = drive
        self.trust = trust
        self.store = store
        self.account = account
        self.authorization = drive.protectedGeneration
        self.scope = status.scope
        self.prefix = status.prefix
        self.enabled = isEnabled
    }

    var writersQuiesced: Bool {
        guard !writing else { return false }
        do { return try store.get(pendingName) == nil && !drive.protectedGate().hasPendingWrite() }
        catch { return false }
    }

    private func current() throws -> CloudTrustV2.Status {
        try Task.checkCancellation()
        guard enabled(), drive.protectedGeneration == authorization, drive.protectedAccount == account else {
            throw CancellationError()
        }
        let status = try trust.status()
        guard status.scope == scope else { throw CancellationError() }
        return status
    }

    private func active(_ generation: UInt64) -> @MainActor () -> Bool {
        { [self] in (try? current().generation) == generation }
    }

    private func name(_ kind: Kind, _ sender: Device, _ generation: UInt64, _ id: UUID) -> String {
        let senderID = sender.id.map { String(format: "%02x", $0) }.joined()
        return "\(prefix)\(kind.rawValue)-\(senderID)-\(generation)-\(id.uuidString).bin"
    }

    private func parse(_ remote: RemoteObject, kind: Kind) throws -> (sender: String, generation: UInt64, id: UUID) {
        let base = prefix + kind.rawValue + "-"
        guard remote.name.hasPrefix(base), remote.name.hasSuffix(".bin"), remote.name.utf8.count <= 250 else {
            throw HistoryError.corruptRecord
        }
        let components = remote.name.dropFirst(base.count).dropLast(4).split(
            separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
        guard components.count == 3, components[0].utf8.count == 64,
              components[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let generation = UInt64(components[1]), generation > 0, String(generation) == components[1],
              let id = UUID(uuidString: String(components[2])), id.uuidString == components[2] else {
            throw HistoryError.corruptRecord
        }
        return (String(components[0]), generation, id)
    }

    private func inventory(_ kind: Kind, generation: UInt64) async throws -> [RemoteObject] {
        try await drive.protectedObjects(prefix: prefix + kind.rawValue + "-", limit: kind.maximumObjects,
                                         maximumBytes: kind.limit, enabled: active(generation))
    }

    // One history operation remains one operation after re-encryption for a
    // newly paired recipient. Keep that identity across all sending generations.
    private func appliedName(_ kind: Kind, _ sender: Device, _ id: UUID) -> String {
        "protected-applied-" + CloudVault.identity(Data(name(kind, sender, 0, id).utf8))
    }

    func list(_ kind: Kind) async throws -> [Object] {
        guard kind != .pairing else { throw HistoryError.invalidOperation }
        let status = try current()
        let rows = try await inventory(kind, generation: status.generation)
        let sources = [status.own] + status.trusted
        var devices: [String: Device] = [:]
        for device in sources { devices[device.id.map { String(format: "%02x", $0) }.joined()] = device }
        return try rows.compactMap { row in
            let key = try parse(row, kind: kind)
            guard let sender = devices[key.sender] else { return nil }
            // The coordinator counts our own rows as delivered without
            // downloading their contents. Require the exact receipt issued
            // after a verified read-back, never a filename alone.
            let applied: Bool
            if sender == status.own {
                guard let receipt = try sentReceipt(row.name), receipt.kind == kind,
                      receipt.intent.generation == key.generation, receipt.intent.id == row.id,
                      receipt.intent.sha256 == row.sha256 else { throw HistoryError.identityCollision }
                applied = false
            } else {
                applied = try store.get(appliedName(kind, sender, key.id)) != nil
            }
            return Object(sender: sender, id: key.id, kind: kind, generation: key.generation, applied: applied, remote: row)
        }
    }

    func readIfAddressed(_ object: Object) async throws -> Data? {
        do { return try await read(object) }
        catch CloudTrustV2.Failure.notAddressed { return nil }
        catch Failure.alreadyApplied { return nil }
    }

    func read(_ object: Object) async throws -> Data {
        let status = try current()
        let key = appliedName(object.kind, object.sender, object.id)
        guard try store.get(key) == nil else { throw Failure.alreadyApplied }
        guard object.remote.name == name(object.kind, object.sender, object.generation, object.id),
              let purpose = CloudTrustV2.Purpose(rawValue: object.kind.rawValue) else { throw HistoryError.invalidOperation }
        let data = try await drive.protectedRead(object.remote, limit: object.kind.limit, enabled: active(status.generation))
        let clear = try trust.open(data, objectID: object.id, purpose: purpose, expectedSender: object.sender,
                                   expectedGeneration: object.generation)
        try validate(clear, sender: object.sender, id: object.id, kind: object.kind)
        guard try store.get(key) == nil else { throw Failure.alreadyApplied }
        verified[key] = object.remote
        return clear
    }

    /// Call only after the operation is durably applied by its owning journal.
    /// A crash before that point must not permanently skip an unread record.
    func markApplied(_ object: Object) throws {
        _ = try current()
        let key = appliedName(object.kind, object.sender, object.id)
        guard verified[key] == object.remote else { throw HistoryError.invalidOperation }
        try store.set(Data([2]), account: key)
        verified.removeValue(forKey: key)
    }

    private func validate(_ data: Data, sender: Device, id: UUID, kind: Kind) throws {
        switch kind {
        case .history:
            let operation = try JSONDecoder().decode(HistoryOperation.self, from: data)
            guard operation.id == id, operation.stamp.device == sender.historyDeviceID else {
                throw HistoryError.identityCollision
            }
            try OperationCodec.validate(operation)
        case .removal:
            let removal = try JSONDecoder().decode(CloudTrustV2.Removal.self, from: data)
            guard removal.issuer == sender, removal.operation == id else { throw HistoryError.identityCollision }
        case .receipt:
            let receipt = try JSONDecoder().decode(CloudTrustV2.Receipt.self, from: data)
            guard receipt.sender == sender else { throw HistoryError.identityCollision }
        case .pairing: throw HistoryError.invalidOperation
        case .collections, .settings, .backup, .archiveIndex, .archivePart: break
        }
    }

    func write(_ data: Data, id: UUID, kind: Kind) async throws {
        guard let purpose = CloudTrustV2.Purpose(rawValue: kind.rawValue) else { throw HistoryError.invalidOperation }
        guard data.count <= kind.limit else { throw HistoryError.oversizedRecord }
        let status = try current()
        try validate(data, sender: status.own, id: id, kind: kind)
        let draft = try trust.prepare(data, objectID: id, purpose: purpose)
        var wire = Data()
        try trust.commit(draft) { wire = $0 }
        try await upload(wire, id: id, kind: kind, status: status, digest: CloudVault.identity(data))
    }

    private func sentName(_ name: String) -> String { "protected-sent-" + CloudVault.identity(Data(name.utf8)) }

    private func sentReceipt(_ name: String) throws -> Outgoing? {
        guard let bytes = try store.get(sentName(name)) else { return nil }
        let receipt = try JSONDecoder().decode(Outgoing.self, from: bytes)
        guard receipt.intent.name == name, receipt.intent.scope == scope else { throw HistoryError.identityCollision }
        return receipt
    }

    private func upload(_ wire: Data, id: UUID, kind: Kind, status: CloudTrustV2.Status, digest: String) async throws {
        guard wire.count <= kind.limit else { throw HistoryError.oversizedRecord }
        guard !writing, try store.get(pendingName) == nil else { throw Failure.unconfirmed }
        writing = true
        defer { writing = false }
        let file = name(kind, status.own, status.generation, id)
        if let sent = try sentReceipt(file) {
            guard sent.payloadDigest == digest else { throw HistoryError.identityCollision }
            return
        }
        let allowed = active(status.generation)
        let driveID = try await drive.reserveProtectedID(enabled: allowed)
        guard allowed(), try store.get(pendingName) == nil, try store.get(sentName(file)) == nil else {
            throw Failure.unconfirmed
        }
        let intent = Intent(id: driveID, name: file, sha256: CloudVault.identity(wire),
                            generation: status.generation, scope: scope)
        let transfer = Publication(intent: intent)
        let pending = Outgoing(intent: intent, kind: kind, payloadDigest: digest)
        let reservation = try JSONEncoder().encode(pending)
        try store.set(reservation, account: pendingName)
        do {
            try await drive.protectedUpload(transfer, data: wire) { [self] in
                allowed() && (try? store.get(pendingName)) == reservation
            }
        } catch {
            if !transfer.dispatched || transfer.rejected, try store.get(pendingName) == reservation {
                try store.remove(pendingName)
            }
            throw error
        }
        try await confirm(pending)
    }

    private func confirm(_ pending: Outgoing, recovering: Bool = false) async throws {
        let intent = pending.intent
        guard intent.scope == scope, intent.name.hasPrefix(prefix + pending.kind.rawValue + "-") else {
            throw HistoryError.identityCollision
        }
        let found = try await drive.protectedVerify(intent, limit: pending.kind.limit, recovering: recovering,
                                                    enabled: active(intent.generation))
        guard let saved = try store.get(pendingName),
              try JSONDecoder().decode(Outgoing.self, from: saved).intent == intent else { throw Failure.unconfirmed }
        if found {
            try store.set(saved, account: sentName(intent.name))
        } else {
            guard recovering, try current().generation == intent.generation,
                  try !drive.protectedGate().hasPendingWrite(), try store.get(sentName(intent.name)) == nil
            else { throw Failure.unconfirmed }
        }
        try store.remove(pendingName)
    }

    /// A crash before dispatch may leave just the initial local reservation.
    /// No missing file can settle an outstanding write. Never replay a POST.
    func reconcile() async throws {
        _ = try current()
        guard !writing else { throw HistoryError.syncInProgress }
        guard let bytes = try store.get(pendingName) else { return }
        writing = true
        defer { writing = false }
        try await confirm(JSONDecoder().decode(Outgoing.self, from: bytes), recovering: true)
    }

    private func offerID(_ sender: Device, recipient: Data?) -> UUID {
        let hash = SHA256.hash(data: sender.id + (recipient ?? Data()))
        return hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    // A discovery hint only. Use the existing scope and offer validation without
    // touching the real profile, fencing legacy writes or publishing a probe.
    static func hasAdvertisement(group: UUID, drive: GoogleDriveProvider,
                                 isEnabled: @escaping @MainActor () -> Bool) async throws -> Bool {
        guard isEnabled(), let account = drive.protectedAccount else { throw CancellationError() }
        let scratch = MemorySecretStore()
        let preview = try CloudTrustV2(account: account, folder: drive.location.folderID, store: scratch)
        _ = try preview.switchGroup(to: group, replacing: nil)
        let reader = try ProtectedDriveTransport(drive: drive, trust: preview, store: scratch, isEnabled: isEnabled)
        let offers = try await reader.offers()
        _ = try reader.current()
        return offers.contains { $0.recipient == nil && $0.request == nil }
    }

    func advertise() async throws {
        let status = try current()
        let offer = PairingOffer(sender: status.own, recipient: nil, request: nil)
        let id = offerID(status.own, recipient: nil)
        try await upload(JSONEncoder().encode(offer), id: id, kind: .pairing, status: status, digest: id.uuidString)
    }

    func prove(to recipient: Device) async throws -> Data {
        let status = try current()
        let pairing = try trust.pairing(with: recipient)
        let offer = PairingOffer(sender: status.own, recipient: recipient.id, request: pairing.request)
        let id = offerID(status.own, recipient: recipient.id)
        try await upload(JSONEncoder().encode(offer), id: id, kind: .pairing, status: status,
                         digest: CloudVault.identity(pairing.fingerprint))
        return pairing.fingerprint
    }

    func offers() async throws -> [PairingOffer] {
        let status = try current()
        let objects = try await inventory(.pairing, generation: status.generation)
        var offers: [String: (version: UInt64, offer: PairingOffer)] = [:]
        let own = status.own.id.map { String(format: "%02x", $0) }.joined()
        for object in objects {
            let key = try parse(object, kind: .pairing)
            guard key.sender != own else { continue }
            let data = try await drive.protectedRead(object, limit: Kind.pairing.limit, enabled: active(status.generation))
            let offer = try JSONDecoder().decode(PairingOffer.self, from: data)
            try offer.sender.validate()
            guard name(.pairing, offer.sender, key.generation, key.id) == object.name,
                  key.id == offerID(offer.sender, recipient: offer.recipient),
                  (offer.recipient == nil) == (offer.request == nil) else { throw HistoryError.identityCollision }
            if let recipient = offer.recipient, recipient != status.own.id { continue }
            if let request = offer.request, !(146...250_000).contains(request.count) { throw HistoryError.invalidOperation }
            if let existing = offers[key.sender] {
                if existing.offer.request != nil && offer.request == nil { continue }
                if (existing.offer.request == nil) == (offer.request == nil), existing.version >= key.generation { continue }
            }
            offers[key.sender] = (key.generation, offer)
        }
        return offers.keys.sorted().compactMap { offers[$0]?.offer }
    }
}
