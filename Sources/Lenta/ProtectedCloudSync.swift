import Darwin
import Foundation
import LentaCore

/// Neither a Drive file name nor a device name can grant access. The store
/// retains the locally confirmed identity and the write gate survives restarts.
@MainActor final class ProtectedCloudSync {
    static let restoredHistoryKey = "protected-history-archive-imports"
    static let activatedHistoryKey = "protected-history-activated"
    struct Peer: Identifiable {
        let device: CloudTrustV2.Device
        let fingerprint: String?
        let request: Data?
        var id: Data { device.id }
    }

    struct ViewState {
        let group: UUID
        let trusted: [CloudTrustV2.Device]
        let candidates: [Peer]
        let pending: Int
        let confirmed: Int
        let waitingFor: [CloudTrustV2.Device]
    }

    /// Bind the initial snapshot to the explicit group selection before
    /// fencing v1. A restart must not move this cutoff past offline edits.
    private struct Activation: Codable, Equatable {
        let location: String
        let group: UUID
        let device: String
        let clock: UInt64
        let preferences: SharedPreferences
    }

    static func activationPending(trust: CloudTrustV2, store: any SecretStore) throws -> Bool {
        try store.get("activating-" + trust.name) != nil
    }

    static func activate(trust: CloudTrustV2, gate: CloudPublicationGate, store: any SecretStore,
                         group: UUID?, device: String, clock: UInt64, preferences: SharedPreferences) throws {
        let key = "activating-" + trust.name
        let current = try trust.currentStatus()
        let plan: Activation
        if let bytes = try store.get(key) {
            plan = try JSONDecoder().decode(Activation.self, from: bytes)
            guard plan.location == trust.name, plan.device == device, group == nil || group == plan.group,
                  current == nil || (current?.group == plan.group && current?.own.historyDeviceID == device)
            else { throw CloudTrustV2.Failure.stale }
        } else {
            guard let group, current == nil else { throw CloudTrustV2.Failure.stale }
            guard try !gate.hasPendingWrite() else { throw CloudPublicationGate.Failure.unknownOutcome }
            try preferences.validate()
            plan = Activation(location: trust.name, group: group, device: device, clock: clock, preferences: preferences)
            try store.set(try encode(plan), account: key)
        }
        try flush(key, in: store)
        try gate.acknowledge(gate.blockLegacyWrites())
        let status = try current ?? trust.switchGroup(to: plan.group, replacing: nil, historyDeviceID: device)
        try flush(trust.name, in: store)
        let history = "protected-history-start-" + status.scope
        let settings = "protected-preferences-" + status.scope
        let baseline = try encode(plan.clock)
        if let bytes = try store.get(history) {
            guard bytes == baseline else { throw CloudTrustV2.Failure.stale }
        } else { try store.set(baseline, account: history) }
        try flush(history, in: store)
        let initial = try ProtectedPreferenceState(author: author(for: status.own), initial: plan.preferences)
        if let bytes = try store.get(settings) {
            guard try JSONDecoder().decode(ProtectedPreferenceState.self, from: bytes) == initial
            else { throw CloudTrustV2.Failure.stale }
        } else { try store.set(try encode(initial), account: settings) }
        try flush(settings, in: store)
        if try store.get(activatedHistoryKey) == nil { try store.set(Data([1]), account: activatedHistoryKey) }
        try flush(activatedHistoryKey, in: store)
        try store.remove(key)
        try flush(settings, in: store) // Persist the directory entry removal before new edits.
    }

    // Only the production disk store needs a durability barrier. Test stores
    // inject interruption at each atomic replacement.
    private static func flush(_ record: String, in store: any SecretStore) throws {
        guard let local = store as? LocalSecretStore else { return }
        let root = Darwin.open(local.directory.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard root >= 0 else { throw PrivateFile.failure }
        defer { close(root) }
        let fd = openat(root, record + ".secret", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw PrivateFile.failure }
        defer { close(fd) }
        try PrivateFile.secure(fd)
        for descriptor in [fd, root] {
            while fsync(descriptor) != 0 { if errno != EINTR { throw PrivateFile.failure } }
        }
    }

    private struct Transition: Codable {
        enum Change: Codable {
            case approve(CloudTrustV2.Device, Data, Data)
            case revoke(CloudTrustV2.Device)
            case acknowledge(CloudTrustV2.Removal)
        }
        let scope: String
        let generation: UInt64
        let change: Change
    }

    private let trust: CloudTrustV2
    private let gate: CloudPublicationGate
    private let transport: ProtectedDriveTransport
    private let store: any SecretStore
    private let active: @MainActor () -> Bool

    init(drive: GoogleDriveProvider, trust: CloudTrustV2, gate: CloudPublicationGate, store: any SecretStore,
         active: @escaping @MainActor () -> Bool) throws {
        self.trust = trust
        self.gate = gate
        self.store = store
        self.active = active
        transport = try ProtectedDriveTransport(drive: drive, trust: trust, store: store, isEnabled: active)
    }

    private func check() throws {
        guard active(), !Task.isCancelled else { throw CancellationError() }
    }

    private func closeLegacy() throws {
        try check()
        try gate.acknowledge(gate.blockLegacyWrites())
    }

    /// There is no await from this fence through to the local key change.
    /// Earlier HTTP requests must have a definite outcome before it opens.
    private func fenceCurrentGeneration() throws {
        try closeLegacy()
        let status = try trust.status()
        try gate.acknowledge(gate.blockWrites(through: status.generation, scope: status.scope))
    }

    private func persistAndApply(_ change: Transition.Change) throws {
        try resumeTransition()
        let current = try trust.status()
        let key = "protected-transition-" + current.scope
        let transition = Transition(scope: current.scope, generation: current.generation, change: change)
        try store.set(try Self.encode(transition), account: key)
        try resumeTransition()
    }

    private func resumeTransition() throws {
        try check()
        let current = try trust.status()
        let key = "protected-transition-" + current.scope
        guard let bytes = try store.get(key) else { return }
        let transition = try JSONDecoder().decode(Transition.self, from: bytes)
        guard transition.scope == current.scope, transition.generation < UInt64.max,
              current.generation == transition.generation || current.generation == transition.generation + 1
        else { throw CloudTrustV2.Failure.stale }
        if current.generation == transition.generation {
            try fenceCurrentGeneration()
            switch transition.change {
            case let .approve(device, request, fingerprint):
                _ = try trust.approve(device, request: request, confirmedFingerprint: fingerprint)
            case let .revoke(device):
                _ = try trust.removeHere(device, writersQuiesced: { try !self.gate.hasPendingWrite() })
            case let .acknowledge(removal):
                _ = try trust.acknowledge(removal, confirmedTarget: removal.target,
                    writersQuiesced: { try !self.gate.hasPendingWrite() })
            }
        }
        let committed = try trust.status()
        guard committed.generation == transition.generation + 1 else { throw CloudTrustV2.Failure.stale }
        switch transition.change {
        case let .approve(device, _, _):
            guard committed.trusted.contains(device) else { throw CloudTrustV2.Failure.stale }
        case let .revoke(device):
            guard try trust.issuedRemovals().contains(where: { $0.target == device })
            else { throw CloudTrustV2.Failure.stale }
        case let .acknowledge(removal):
            guard try !trust.checkRemoval(removal, from: removal.issuer) else { throw CloudTrustV2.Failure.stale }
        }
        try store.remove(key)
    }

    func approve(_ peer: Peer) async throws {
        try check()
        try await transport.reconcile()
        try resumeTransition()
        if try trust.status().trusted.contains(peer.device) { return }
        guard let request = peer.request else { throw CloudTrustV2.Failure.pending }
        let pairing = try trust.pairing(with: peer.device)
        guard peer.fingerprint == Self.fingerprint(pairing.fingerprint) else { throw CloudTrustV2.Failure.stale }
        try trust.checkApproval(peer.device, request: request, confirmedFingerprint: pairing.fingerprint)
        _ = try await transport.prove(to: peer.device)
        try await transport.reconcile()
        try persistAndApply(.approve(peer.device, request, pairing.fingerprint))
    }

    func remove(_ device: CloudTrustV2.Device) async throws {
        try check()
        try await transport.reconcile()
        try resumeTransition()
        if try trust.issuedRemovals().contains(where: { $0.target == device }) { return }
        try trust.checkLocalRemoval(device)
        try persistAndApply(.revoke(device))
    }

    func synchronizeControls() async throws -> ViewState {
        try check()
        try await transport.reconcile()
        try resumeTransition()
        try closeLegacy()
        try await transport.advertise()
        try check()
        let incoming = try await transport.list(.removal)
        let existingReceipts = try await transport.list(.receipt)
        for object in incoming {
            try check()
            let current = try trust.status()
            guard object.sender != current.own, current.trusted.contains(object.sender) else { continue }
            guard let bytes = try await addressed(object) else { continue }
            let removal = try JSONDecoder().decode(CloudTrustV2.Removal.self, from: bytes)
            guard removal.operation == object.id else { throw HistoryError.identityCollision }
            let changed = try trust.checkRemoval(removal, from: object.sender)
            if changed { try persistAndApply(.acknowledge(removal)) }
            let receipt = try trust.acknowledge(removal, confirmedTarget: removal.target,
                writersQuiesced: { try !self.gate.hasPendingWrite() })
            if !existingReceipts.contains(where: { $0.id == object.id && $0.sender == current.own }) {
                try await transport.write(try Self.encode(receipt), id: object.id, kind: .receipt)
            }
            try check()
        }

        let current = try trust.status()
        let removals = try trust.issuedRemovals()
        var pending = 0, confirmed = 0
        var waitingFor: [Data: CloudTrustV2.Device] = [:]
        for removal in removals {
            try check()
            if !incoming.contains(where: {
                $0.sender == current.own && $0.id == removal.operation && $0.generation == current.generation
            }) {
                try await transport.write(try removal.encoded, id: removal.operation, kind: .removal)
            }
            let key = "protected-receipts-" + current.scope + "-" + removal.operation.uuidString
            let saved = try store.get(key).map { try JSONDecoder().decode([CloudTrustV2.Receipt].self, from: $0) } ?? []
            var receipts = saved
            for entry in existingReceipts where entry.id == removal.operation {
                guard let bytes = try await addressed(entry) else { continue }
                let receipt = try JSONDecoder().decode(CloudTrustV2.Receipt.self, from: bytes)
                guard receipt.sender == entry.sender else { throw HistoryError.identityCollision }
                if !receipts.contains(where: { $0.sender == receipt.sender }) { receipts.append(receipt) }
            }
            let coverage = try trust.coverage(of: removal, receipts: receipts)
            if receipts.count != saved.count { try store.set(try Self.encode(receipts), account: key) }
            pending += coverage.pending.count
            confirmed += coverage.confirmed.count
            for device in coverage.pending { waitingFor[device.id] = device }
        }

        var candidates: [Data: Peer] = [:]
        for offer in try await transport.offers() {
            try check()
            guard offer.sender != current.own, !current.trusted.contains(offer.sender) else { continue }
            do {
                let pairing = try trust.pairing(with: offer.sender)
                if let request = offer.request {
                    try trust.checkApproval(offer.sender, request: request, confirmedFingerprint: pairing.fingerprint)
                    candidates[offer.sender.id] = Peer(device: offer.sender,
                        fingerprint: Self.fingerprint(pairing.fingerprint), request: request)
                } else if candidates[offer.sender.id] == nil {
                    candidates[offer.sender.id] = Peer(device: offer.sender,
                        fingerprint: Self.fingerprint(pairing.fingerprint), request: nil)
                }
            } catch CloudTrustV2.Failure.duplicate {
                // In particular, never advertise a request to a retired key.
                continue
            }
        }
        return ViewState(group: current.group, trusted: current.trusted,
                         candidates: candidates.values.sorted { $0.id.lexicographicallyPrecedes($1.id) },
                         pending: pending, confirmed: confirmed,
                         waitingFor: waitingFor.values.sorted { $0.id.lexicographicallyPrecedes($1.id) })
    }

    func prove(to peer: Peer) async throws {
        try check()
        try await transport.reconcile()
        try resumeTransition()
        _ = try await transport.prove(to: peer.device)
    }

    /// Reading an authenticated snapshot never acknowledges a write.
    func listSettingsBackups() async throws -> [SettingsBackupRecord] {
        try await ProtectedCloudBackups(transport: transport).listSettings()
    }

    func readSettingsBackup(_ record: SettingsBackupRecord) async throws -> ProtectedCloudBackups.SettingsCopy {
        try await ProtectedCloudBackups(transport: transport).readSettings(record)
    }

    func listArchives() async throws -> [CloudArchiveCopy] {
        try await ProtectedCloudBackups(transport: transport).listArchives()
    }

    func downloadArchive(_ copy: CloudArchiveCopy, to file: URL) async throws {
        try await ProtectedCloudBackups(transport: transport).downloadArchive(copy, to: file)
    }

    static func availableCopies<T>(_ legacy: [T], stillActive: () -> Bool, warning: (String) -> Void,
                                   protectedCopies: () async throws -> [T]) async throws -> [T] {
        guard stillActive(), !Task.isCancelled else { throw CancellationError() }
        do {
            let copies = try await protectedCopies()
            guard stillActive(), !Task.isCancelled else { throw CancellationError() }
            return legacy + copies
        } catch {
            guard stillActive(), !Task.isCancelled, !(error is CancellationError) else { throw CancellationError() }
            guard !legacy.isEmpty else { throw error }
            warning(L10n.tr("Не удалось прочитать «{0}»: {1}", arguments: [
                L10n.tr("Защищённая синхронизация"), error.localizedDescription]))
            return legacy
        }
    }

    func backups() throws -> ProtectedCloudBackups {
        try closeLegacy()
        return ProtectedCloudBackups(transport: transport)
    }

    func seedPreferences(model: AppModel) throws {
        let current = try trust.status()
        let key = "protected-preferences-" + current.scope
        guard try store.get(key) == nil else { return }
        let state = try ProtectedPreferenceState(author: Self.author(for: current.own),
                                                  initial: SharedPreferences(model: model))
        try store.set(try Self.encode(state), account: key)
    }

    func settingsProjection(model: AppModel) throws -> SettingsSnapshot {
        try savedPreferences(model: model).backupProjection()
    }

    func ownedPreferences(model: AppModel) throws -> ProtectedPreferenceState.Payload? {
        var state = try savedPreferences(model: model)
        let current = SharedPreferences(model: model)
        if try store.get("protected-settings-import-pending") != nil {
            try state.rebase(from: current, replacingStagedImport: true)
        }
        if state.pendingApply == nil { try state.capture(from: current) }
        return state.payload
    }

    private func savedPreferences(model: AppModel) throws -> ProtectedPreferenceState {
        try seedPreferences(model: model)
        let current = try trust.status()
        let key = "protected-preferences-" + current.scope
        guard let bytes = try store.get(key) else { throw HistoryError.corruptRecord }
        let state = try JSONDecoder().decode(ProtectedPreferenceState.self, from: bytes)
        guard state.author == Self.author(for: current.own) else { throw HistoryError.identityCollision }
        return state
    }

    func synchronizeHistory(_ session: HistorySession, sharedCollections: Set<String> = []) async throws -> SyncReport {
        try check()
        let objects = try await transport.list(.history)
        let current = try trust.status()
        var downloaded = 0, uploaded = 0
        for object in objects where !object.applied && object.sender != current.own {
            guard let bytes = try await addressed(object) else { continue }
            let operation = try JSONDecoder().decode(HistoryOperation.self, from: bytes)
            try Self.validate(operation, id: object.id, sender: object.sender)
            try await session.importAuthenticatedOperation(operation)
            try check()
            try transport.markApplied(object)
            downloaded += 1
        }
        try check()
        guard !current.trusted.isEmpty else {
            let waiting = try ownedHistory(session, sharedCollections: sharedCollections).count
            return SyncReport(downloaded: downloaded, uploaded: 0, pending: waiting, journalCount: objects.count)
        }
        var uploadedIDs = Set(objects.lazy.filter {
            $0.sender == current.own && $0.generation == current.generation
        }.map(\.id))
        // A receiving Mac must never re-encrypt an operation from another
        // source for a recipient that the original source may have removed.
        let pending = try ownedHistory(session, sharedCollections: sharedCollections).filter {
            !uploadedIDs.contains($0.id)
        }.sorted {
            $0.stamp == $1.stamp ? $0.id < $1.id : $0.stamp < $1.stamp
        }
        if pending.isEmpty {
            // Nothing can commit between the queue scan and this checkpoint.
            try check()
            guard try trust.status().generation == current.generation else { throw CloudTrustV2.Failure.stale }
            return SyncReport(downloaded: downloaded, uploaded: 0, pending: 0, journalCount: objects.count)
        }
        for operation in pending.prefix(20) {
            try check()
            guard try trust.status().generation == current.generation else { throw CloudTrustV2.Failure.stale }
            // A purge arriving during an upload may remove the captured snapshot.
            guard session.replica.operations[operation.id] == operation else { continue }
            try await transport.write(try Self.encode(operation), id: operation.id, kind: .history)
            uploadedIDs.insert(operation.id)
            uploaded += 1
        }
        try check()
        guard try trust.status().generation == current.generation else { throw CloudTrustV2.Failure.stale }
        // Edits and purges can commit while Drive is accepting a batch.
        let remaining = try ownedHistory(session, sharedCollections: sharedCollections).lazy.filter {
            !uploadedIDs.contains($0.id)
        }.count
        return SyncReport(downloaded: downloaded, uploaded: uploaded, pending: remaining,
                          journalCount: objects.count)
    }

    func seedHistory(at clock: UInt64) throws {
        let key = "protected-history-start-" + (try trust.status().scope)
        if try store.get(key) == nil { try store.set(try Self.encode(clock), account: key) }
        if try store.get(Self.activatedHistoryKey) == nil { try store.set(Data([1]), account: Self.activatedHistoryKey) }
    }

    func ownedHistory(_ session: HistorySession, sharedCollections: Set<String>) throws -> [HistoryOperation] {
        let current = try trust.status()
        guard let writer = current.own.historyDeviceID, writer == session.replica.device,
              let marker = try store.get("protected-history-start-" + current.scope)
        else { throw HistoryError.invalidOperation }
        let baseline = try JSONDecoder().decode(UInt64.self, from: marker)
        let excluded = try Self.restoredHistory(in: store)
        return session.replica.operations.values.filter {
            guard $0.stamp.device == writer && $0.stamp.counter > baseline && !excluded.contains($0.id) else { return false }
            if case .collection(let id) = $0.change { return id.isEmpty || sharedCollections.contains(id) }
            return true
        }
    }

    static func restoredHistory(in store: any SecretStore) throws -> Set<UUID> {
        guard let data = try store.get(restoredHistoryKey) else { return [] }
        return try JSONDecoder().decode(Set<UUID>.self, from: data)
    }

    private struct Publication: Codable {
        let id: UUID
        let bytes: Data
    }

    private func publish(_ bytes: Data, station: String, kind: ProtectedDriveTransport.Kind,
                         in objects: [ProtectedDriveTransport.Object],
                         equivalent: (Data) throws -> Bool) async throws {
        try check()
        let current = try trust.status()
        guard !current.trusted.isEmpty else { return }
        let account = "protected-" + station + "-" + current.scope
        let existing = try store.get(account).map { try JSONDecoder().decode(Publication.self, from: $0) }
        let publication: Publication
        if let existing, try equivalent(existing.bytes) {
            publication = existing
        } else {
            publication = Publication(id: UUID(), bytes: bytes)
            try store.set(try Self.encode(publication), account: account)
        }
        guard !objects.contains(where: {
            $0.sender == current.own && $0.id == publication.id && $0.generation == current.generation
        }) else { return }
        try await transport.write(publication.bytes, id: publication.id, kind: kind)
    }

    func synchronizeCatalog(device: String,
                            currentCatalog: () -> CollectionCatalog,
                            install: (CollectionCatalog) throws -> Void) async throws {
        let objects = try await transport.list(.collections)
        try check()
        let own = try trust.status().own
        guard device == own.historyDeviceID else { throw HistoryError.invalidOperation }
        for object in objects where !object.applied && object.sender != own {
            guard let source = object.sender.historyDeviceID,
                  let bytes = try await addressed(object) else { continue }
            let snapshot = try JSONDecoder().decode(CollectionCatalog.self, from: bytes)
            try snapshot.validateSource(source)
            let previous = currentCatalog()
            var updated = previous
            try updated.mergeSource(snapshot, from: source, includeAppearance: false)
            if updated != previous { try install(updated) }
            try transport.markApplied(object)
        }
        let ownSnapshot = try currentCatalog().sourceSnapshot(for: device, includeAppearance: false)
        guard ownSnapshot.clock > 0 else { return }
        try await publish(try ownSnapshot.canonicalSourceData(for: device), station: "catalog", kind: .collections, in: objects) {
            try JSONDecoder().decode(CollectionCatalog.self, from: $0) == ownSnapshot
        }
    }

    func synchronizePreferences(model: AppModel) async throws {
        let current = try trust.status()
        let key = "protected-preferences-" + current.scope
        let author = Self.author(for: current.own)
        var state = try store.get(key).map { try JSONDecoder().decode(ProtectedPreferenceState.self, from: $0) }
            ?? ProtectedPreferenceState(author: author, initial: SharedPreferences(model: model))
        guard state.author == author else { throw HistoryError.identityCollision }
        func install() throws {
            try store.set(try Self.encode(state), account: key)
            if let pending = state.pendingApply {
                try pending.apply(to: model)
                try state.didApply(SharedPreferences(model: model))
                try store.set(try Self.encode(state), account: key)
            }
        }
        if try store.get("protected-settings-import-pending") != nil {
            try state.rebase(from: SharedPreferences(model: model), replacingStagedImport: true)
            try store.set(try Self.encode(state), account: key)
            try store.remove("protected-settings-import-pending")
        }
        try install()
        try state.capture(from: SharedPreferences(model: model))
        try install()
        let objects = try await transport.list(.settings)
        for object in objects where !object.applied && object.sender != current.own {
            guard let bytes = try await addressed(object) else { continue }
            // A user could have changed a setting during the cloud request.
            try state.capture(from: SharedPreferences(model: model))
            let payload = try JSONDecoder().decode(ProtectedPreferenceState.Payload.self, from: bytes)
            try state.merge(payload, from: Self.author(for: object.sender))
            try install()
            try transport.markApplied(object)
        }
        guard let payload = state.payload else { return }
        try await publish(try Self.encode(payload), station: "settings", kind: .settings, in: objects) {
            try JSONDecoder().decode(ProtectedPreferenceState.Payload.self, from: $0) == payload
        }
    }

    static func author(for device: CloudTrustV2.Device) -> UUID {
        let bytes = [UInt8](device.id.prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func validate(_ operation: HistoryOperation, id: UUID, sender: CloudTrustV2.Device) throws {
        guard operation.id == id, sender.historyDeviceID == operation.stamp.device else {
            throw HistoryError.identityCollision
        }
        try OperationCodec.validate(operation)
    }

    func addressed(_ object: ProtectedDriveTransport.Object) async throws -> Data? {
        try check()
        let data = try await transport.readIfAddressed(object)
        try check()
        return data
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func fingerprint(_ bytes: Data) -> String {
        String(bytes.map { String(format: "%02X", $0) }.joined().prefix(24))
    }
}
