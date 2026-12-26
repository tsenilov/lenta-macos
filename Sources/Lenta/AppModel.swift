import AppKit
import Combine
import CryptoKit
import LentaCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class AppModel: ObservableObject {
    @Published var interfaceLanguage = UserDefaults.standard.string(forKey: L10n.preferenceKey) ?? "system" {
        didSet {
            guard interfaceLanguage == "system" || L10n.Language(rawValue: interfaceLanguage) != nil else { return }
            UserDefaults.standard.set(interfaceLanguage, forKey: L10n.preferenceKey)
        }
    }
    @Published var sidebarCollapsed = UserDefaults.standard.bool(forKey: "sidebar.collapsed") {
        didSet { UserDefaults.standard.set(sidebarCollapsed, forKey: "sidebar.collapsed") }
    }
    static func clampedSidebarWidth(_ value: Double) -> Double { value.isFinite ? min(360,max(176,value)) : 216 }
    @Published private(set) var sidebarWidth = AppModel.clampedSidebarWidth(UserDefaults.standard.object(forKey:"sidebar.width") as? Double ?? 216)
    func setSidebarWidth(_ value: Double, persist: Bool = true) {
        let next = Self.clampedSidebarWidth(value)
        if next != sidebarWidth { sidebarWidth = next }
        if persist { UserDefaults.standard.set(next,forKey:"sidebar.width") }
    }
    var hotCornerChanged: (() -> Void)?
    @Published var hotCorner = HotCorner(rawValue: UserDefaults.standard.string(forKey: "hotCorner") ?? "") ?? .off {
        didSet {
            UserDefaults.standard.set(hotCorner.rawValue, forKey: "hotCorner")
            hotCornerChanged?()
        }
    }
    @Published var cornerDelay = [200, 400, 800].first { $0 == UserDefaults.standard.integer(forKey: "cornerDelay") } ?? 400 {
        didSet {
            UserDefaults.standard.set(cornerDelay, forKey: "cornerDelay")
            hotCornerChanged?()
        }
    }
    @Published var cornerOption = UserDefaults.standard.bool(forKey: "cornerOption") {
        didSet {
            UserDefaults.standard.set(cornerOption, forKey: "cornerOption")
            hotCornerChanged?()
        }
    }
    var panelSizeChanged: (() -> Void)?
    static func defaultPanelPercent(for height: CGFloat) -> Double { min(50, max(25, 313 / max(1, Double(height)) * 100)) }
    @Published var panelPercent = min(50, max(25, (UserDefaults.standard.object(forKey: "panelPercent") as? Double) ?? AppModel.defaultPanelPercent(for: NSScreen.main?.visibleFrame.height ?? 900))) {
        didSet { UserDefaults.standard.set(panelPercent, forKey: "panelPercent"); panelSizeChanged?() }
    }
    var panelHeightFraction: Double { min(50, max(25, panelPercent)) / 100 }
    func resetPanelSize(visibleHeight: CGFloat? = nil) {
        panelPercent = Self.defaultPanelPercent(for: visibleHeight ?? NSScreen.main?.visibleFrame.height ?? 900)
    }
    @Published var deviceName = UserDefaults.standard.string(forKey: "deviceName") ?? Host.current().localizedName ?? L10n.tr("Мой Mac")
    @Published private(set) var historyOrder: [UUID] = []
    @Published private(set) var sectionOrders: [String: [UUID]] = [:]
    @Published private(set) var chronologicalSections: Set<String> = []
    @Published var orderCollectionsByName = UserDefaults.standard.bool(forKey: "collections.byName") {
        didSet { UserDefaults.standard.set(orderCollectionsByName, forKey: "collections.byName") }
    }
    private(set) var catalogRevision = 0
    @Published private(set) var collectionCatalog = CollectionCatalog() {
        didSet {
            catalogRevision += 1
            // Pins can change without a journal revision.
            cleanHistory = nil
            if case .collection(let id) = sectionSearch, collectionCatalog.isRemoved(id) {
                leaveMissingSection()
                return
            }
            guard let previous = smartCollection(in: section, catalog: oldValue), previous != selectedRule else { return }
            if selectedRule == nil {
                openSection("История")
            } else {
                // Sync or restore may edit the rule while a refinement is in flight.
                refreshTextSearch()
                resetResultSelection()
            }
        }
    }
    // The catalog still carries appearance for compatibility with earlier clients.
    // A Mac that opts out keeps its own theme even while its collections sync.
    @Published private(set) var sharesSettings = true
    @Published private(set) var settingsSyncError: String?
    @Published private var independentTheme: LentaTheme?
    private var settingsGeneration = UUID()
    private var settingsObservation: AnyCancellable?
    private var preferencesChanged = false
    private var settingsDefaults: UserDefaults = .standard
    var theme: LentaTheme {
        get { independentTheme ?? collectionCatalog.theme }
        set {
            do { try applySharedTheme(newValue) }
            catch { self.error = error.localizedDescription }
        }
    }

    func applySharedTheme(_ value: LentaTheme) throws {
        if !sharesSettings {
            independentTheme = value
            settingsDefaults.set(value.rawValue, forKey: "settings.localTheme")
        } else if collectionCatalog.theme != value {
            var updated = collectionCatalog
            try updated.setTheme(value, device: deviceID)
            try saveCatalog(updated)
        }
    }

    func setSharesSettings(_ enabled: Bool) {
        guard enabled != sharesSettings else { return }
        if enabled {
            // Rejoining must pull first, even if a private edit was made while offline.
            do { try secrets.remove(PreferenceSync.checkpoint) }
            catch { settingsSyncError = error.localizedDescription; return }
            independentTheme = nil
        } else {
            independentTheme = theme
            settingsDefaults.set(theme.rawValue, forKey: "settings.localTheme")
        }
        sharesSettings = enabled
        settingsDefaults.set(enabled, forKey: "settings.shared")
        settingsSyncError = nil
        settingsGeneration = UUID()
        preferencesChanged = enabled
        if enabled && canUseGoogleDrive { scheduleSync(after: 0.5) }
    }
    @Published private(set) var knownDevices: [SyncDevice] = []
    var deviceID: String { emptyReplica.device }
    static func deviceSection(_ id: String) -> String { "device:" + id }
    @Published private(set) var hiddenDeviceIDs: Set<String> = []
    var otherDevices: [SyncDevice] { allOtherDevices.filter { !hiddenDeviceIDs.contains($0.id) } }
    var allOtherDevices: [SyncDevice] {
        var devices = Dictionary(knownDevices.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for (origin, records) in library.devices where origin != deviceID && devices[origin] == nil {
            if let content = records.first?.content { devices[origin] = SyncDevice(id:origin,name:content.value.deviceName) }
        }
        return devices.values.filter { $0.id != deviceID }.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func historyCount(on device: String) -> Int { library.devices[device]?.count ?? 0 }
    var historySidebarCount: Int { historyCount(on: deviceID) }
    @Published private(set) var dismissedDeliveries: Set<UUID> = []
    @Published var keepDuplicates = false {
        didSet { settingsDefaults.set(keepDuplicates, forKey: "history.keepDuplicates") }
    }
    private(set) var editingRuleStamp: Stamp?
    private(set) var newRuleID: UUID?
    @Published var editingRule: SmartCollection? {
        didSet {
            if editingRule?.id != newRuleID { newRuleID = nil }
            editingRuleStamp = editingRule.flatMap { collectionCatalog.organization?.smartCollectionStamp(id: $0.id) }
        }
    }
    func beginSmartCollection(name: String = "") {
        let rule = selectedRule
        let draft = SmartCollection(name: name, query: rule?.query ?? (searchAllWords ? "" : query), filter: rule?.filter ?? filter)
        newRuleID = draft.id
        editingRule = draft
    }
    @Published var editingCollectionName = false
    @Published var retentionDays = UserDefaults.standard.integer(forKey: "retentionDays") {
        didSet { UserDefaults.standard.set(retentionDays, forKey: "retentionDays"); requestPruneHistory() }
    }
    @Published var cleanupStatus: String?
    struct DeviceStorage: Identifiable { let id: String; let name: String; let count: Int; let bytes: Int; let lastSeen: Date?; let hidden: Bool }
    var deviceStorage: [DeviceStorage] {
        ([SyncDevice(id:deviceID,name:deviceName,lastSeen:lastSyncedAt)] + allOtherDevices).map { device in
            let records = library.devices[device.id] ?? []
            return DeviceStorage(id: device.id, name: device.name, count: records.count, bytes: library.bytesByDevice[device.id] ?? 0,lastSeen:device.lastSeen,hidden:hiddenDeviceIDs.contains(device.id))
        }
    }
    private lazy var localTrash = LocalTrash(directory: localDirectory.appendingPathComponent("Trash"))
    @Published private(set) var trashRevision = 0
    var historyLimitGB: Int {
        let value = settingsDefaults.integer(forKey: "local.historyLimitGB")
        return [5, 10, 20].contains(value) ? value : 0
    }
    func setHistoryLimit(_ value: Int) {
        guard [0, 5, 10, 20].contains(value) else { return }
        objectWillChange.send()
        settingsDefaults.set(value, forKey: "local.historyLimitGB")
        requestPruneHistory()
    }
    func canClean(_ clip: Clip) -> Bool {
        HistoryStorage.eligible(clip, device: deviceID, pinned: isPinned)
    }
    func retentionImpact(days: Int, now: Date = Date()) -> Int {
        guard days > 0, retentionDays == 0 || days < retentionDays else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        return (library.devices[deviceID] ?? []).filter { canClean($0) && $0.lastUsed < cutoff }.count
    }

    // Only cache an empty result. Failed or partial purges must be retried,
    // and journal compaction and trash expiry still run on cache hits.
    private var cleanHistory: (revision: Int, days: Int, limit: Int, oldest: Date?)?
    func needsHistoryPruneScan(before cutoff: Date) -> Bool {
        guard let cleanHistory, cleanHistory.revision == revision,
              cleanHistory.days == retentionDays, cleanHistory.limit == historyLimitGB else { return true }
        return cleanHistory.oldest.map { $0 < cutoff } ?? false
    }

    private func historyPruneCandidates(_ session: HistorySession, before cutoff: Date?) -> Set<UUID> {
        if let cutoff, !needsHistoryPruneScan(before: cutoff) { return [] }
        var ids = session.localClipIDsAwaitingPurge()
        var remaining = [Clip]()
        var oldest: Date?
        let limit = historyLimitGB * 1_000_000_000
        for clip in session.replica.clips.values where clip.content?.stamp.device == deviceID {
            if clip.deleted { ids.insert(clip.id); continue }
            guard canClean(clip) else { continue }
            if let cutoff, retentionDays == 0 || clip.lastUsed >= cutoff {
                if retentionDays != 0 { oldest = min(oldest ?? clip.lastUsed, clip.lastUsed) }
                if limit > 0 { remaining.append(clip) }
            } else { ids.insert(clip.id) }
        }
        ids.formUnion(HistoryStorage.overflow(remaining, limit: limit))
        if cutoff != nil && ids.isEmpty {
            cleanHistory = (revision, retentionDays, historyLimitGB, oldest)
        }
        return ids
    }

    private func trashCipher() throws -> Vault {
        guard !temporaryStorage, secrets is LocalSecretStore else { throw HistoryError.invalidOperation }
        let account = "trash-key-v1"
        if let key = try secrets.get(account) { return try Vault(rawKey: key) }
        let key = try Vault.randomKey()
        try secrets.set(key, account: account)
        return try Vault(rawKey: key)
    }
    func trashItems(now: Date = Date()) async throws -> [TrashItem] {
        let items = try await localTrash.scan(now: now, cipher: trashCipher()).items
        return items.filter { item in
            guard let id = item.originalID else { return true }
            return replica.clips[id]?.deleted != false
        }
    }
    func discardTrash(_ items: [TrashItem]) {
        enqueueEdit { [weak self] in
            guard let self else { return }
            defer { self.trashRevision += 1 }
            for item in items { try await self.localTrash.remove(item) }
        }
    }
    func restoreTrash(_ item: TrashItem) {
        enqueueEdit { [weak self] in
            guard let self, let session = self.session else { return }
            let record = try await self.localTrash.load(item, cipher: self.trashCipher())
            let clip = record.clip
            guard self.session === session, var content = clip.content?.value else { return }
            // Deletion wins forever for the old ID. Start a new retention period.
            let id = record.restoredID
            if let existing = session.replica.clips[id] {
                // A failed metadata write or unlink can be retried without duplicating the payload.
                guard !existing.deleted, existing.content?.value.fingerprint == content.fingerprint else {
                    throw HistoryError.invalidOperation
                }
            } else {
                content.copiedAt = Date()
                content.deviceName = self.deviceName
                try await session.changeAsync(.insert(content), clipID: id)
            }
            if let title = clip.title?.value { try await session.changeAsync(.title(title), clipID: id) }
            if clip.isFavorite { try await session.changeAsync(.favorite(true), clipID: id) }
            if let name = clip.collection?.value, !name.isEmpty, !self.collectionCatalog.isRemoved(name) {
                try await session.changeAsync(.collection(name), clipID: id)
            }
            if record.pinned { try self.setPinned(id, true) }
            try await self.localTrash.remove(item)
            self.trashRevision += 1
        }
    }
    @discardableResult private func moveToTrash(_ id: UUID, session: HistorySession, preservingSaved: Bool,
                                                       stillValid: () -> Bool = { true }) async throws -> Bool {
        guard stillValid(), let clip = session.replica.clips[id], !clip.deleted, clip.content != nil,
              !preservingSaved || canClean(clip) else { return false }
        if temporaryStorage {
            // The temporary session never writes clipboard contents to disk.
            return try await session.purgeAsync(id, preservingSaved: preservingSaved, lastUsedBefore: nil) {
                self.temporaryStorage && self.session === session && stillValid()
            }
        }
        let pinned = isPinned(id)
        let item = try await localTrash.save(clip, pinned: pinned, cipher: trashCipher())
        do {
            // Validate after acquiring the writer. A concurrent sync may have
            // changed metadata while the encrypted recovery copy was written.
            guard try await session.purgeAsync(id, preservingSaved: preservingSaved, lastUsedBefore: nil, isCurrent: {
                guard self.session === session, stillValid(), let latest = session.replica.clips[id], !latest.deleted,
                      latest.content?.stamp == clip.content?.stamp, latest.favorite?.stamp == clip.favorite?.stamp,
                      latest.collection?.stamp == clip.collection?.stamp, latest.title?.stamp == clip.title?.stamp,
                      latest.touched?.stamp == clip.touched?.stamp, self.isPinned(id) == pinned else { return false }
                return !preservingSaved || self.canClean(latest)
            }) else {
                try await localTrash.remove(item)
                return false
            }
            trashRevision += 1
            return true
        } catch {
            if session.replica.clips[id]?.deleted != true { try await localTrash.remove(item) }
            trashRevision += 1
            throw error
        }
    }
    func mergeDuplicates(_ group: HistoryStorage.DuplicateGroup) {
        guard let session, !temporaryStorage else { return }
        enqueueEdit { [weak self] in
            guard let self else { return }
            var checkedRevision = self.catalogRevision
            var sent = self.collectionCatalog.organization?.deliveredIDs ?? []
            for copy in group.copies {
                // Check both identities again after waiting for the journal writer.
                // Sync, rename or pin may have changed either side since confirmation.
                _ = try await self.moveToTrash(copy.id, session: session, preservingSaved: true) {
                    guard self.session === session, !self.temporaryStorage, copy.id != group.id,
                          let keeper = session.replica.clips[group.id], group.keeper.matches(keeper),
                          let candidate = session.replica.clips[copy.id], copy.matches(candidate),
                          self.canClean(candidate), candidate.title?.value.isEmpty ?? true else { return false }
                    // The background scan verified the bytes. A new payload
                    // always changes the content stamp checked above.
                    if checkedRevision != self.catalogRevision {
                        checkedRevision = self.catalogRevision
                        sent = self.collectionCatalog.organization?.deliveredIDs ?? []
                    }
                    return !sent.contains(copy.id)
                }
            }
        }
    }

    func eraseStorageSelection(_ ids: Set<UUID>) {
        guard let session, !temporaryStorage else { return }
        let confirmed = ids.filter { session.replica.clips[$0].map(canClean) == true }
        enqueueEdit { [weak self] in
            guard let self else { return }
            for id in confirmed {
                guard self.session === session, let clip = session.replica.clips[id], self.canClean(clip) else { continue }
                _ = try await session.purgeAsync(id, preservingSaved: true, lastUsedBefore: nil) {
                    self.session === session && !self.isPinned(id)
                }
            }
        }
    }
    func pruneHistory(all: Bool = false, now: Date = Date()) {
        guard all || !auth.connected, let session, !temporaryStorage else { return }
        let cutoff = now.addingTimeInterval(-Double(max(0, retentionDays)) * 86400)
        let expired = historyPruneCandidates(session, before: all ? nil : cutoff)
        do {
            try session.compact()
            for id in expired { try session.purge(id) }
            if !expired.isEmpty { cleanupStatus = L10n.tr("Удалено записей: {0}. Избранное и коллекции сохранены.", arguments: [String(describing: expired.count)]); revision += 1 }
        } catch { self.error = L10n.tr("Очистка не завершена: {0}", arguments: [String(describing: error.localizedDescription)]) }
    }
    private var openingSection = false
    // The toolbar holds only transient criteria. A smart section contributes
    // an independent saved predicate, including when the toolbar is empty.
    @Published var query = "" {
        didSet {
            guard !openingSection, query != oldValue else { return }
            if searchAllWords { searchAllWords = false }
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sectionSearch = nil }
            if isGlobalSearch { previousSearch = nil }
            refreshTextSearch()
            resetResultSelection()
        }
    }
    @Published private(set) var searchAllWords = false
    var canSearchAllWords: Bool {
        !searching && !searchAllWords && clips.isEmpty && !TextSearch.wordTerms(query).isEmpty
    }
    func setSearchAllWords(_ enabled: Bool) {
        guard searchAllWords != enabled, !enabled || canSearchAllWords else { return }
        searchAllWords = enabled
        refreshTextSearch()
        resetResultSelection()
    }
    func highlightQuery(for clip: Clip) -> String {
        searchAllWords ? currentTextSearch.highlight(in: clip) : effectiveSearchQuery
    }

    @Published private(set) var previousSearch: String?
    func restoreSearch() {
        guard selectedRule == nil, let previousSearch else { return }
        query = previousSearch
    }
    func cancelPanelSelectionOrSearch() -> Bool {
        if cancelMarkedSelection() { return true }
        guard selectedRule != nil, !query.isEmpty else { return false }
        query = ""
        return true
    }
    func openSection(_ name: String) {
        openingSection = true
        defer { openingSection = false }
        if isGlobalSearch { previousSearch = query }
        sectionSearch = nil
        let clearFilter = section.hasPrefix("device:@smart/") || name == Self.inbox || name == Self.frequent || smartCollection(in: name) != nil
        section = name
        searchAllWords = false
        query = ""
        if clearFilter { filter = ClipFilter() }
        refreshTextSearch()
        resetResultSelection()
    }
    @Published var section = "История" { didSet { if section != oldValue { marked = [] } } }
    private enum SearchSelection { case literal, converted, needsSelection }
    private var searchSelection: SearchSelection?
    @Published var selected: UUID? {
        didSet {
            if selected != nil { searchSelection = layoutAlternative == nil ? .literal : .converted }
        }
    }
    private let recordingDefaults: UserDefaults
    @Published var pauseUntil: Date? {
        didSet { if pauseUntil != oldValue { updateCaptureTimer() } }
    }
    @Published var paused = true {
        didSet {
            guard paused != oldValue else { return }
            if paused { invalidateCaptures() }
            updateCaptureTimer()
        }
    }
    @Published private(set) var clipboardAccessDenied = false
    @Published var status = L10n.tr("Локально · синхронизация отключена")
    @Published var syncSummary = L10n.tr("Ожидаем обмена")
    @Published var syncFailed = false {
        didSet { if syncFailed { historyUploadState = .idle } }
    }
    enum HistoryUploadState: Equatable {
        case idle, pending(Int), awaitingPeer(Int)
    }
    @Published private(set) var historyUploadState: HistoryUploadState = .idle
    var pendingSummary: String? {
        switch historyUploadState {
        case .idle: return nil
        case .pending(let count): return L10n.tr("Ожидают отправки: {0}", arguments: [String(count)])
        case .awaitingPeer(0): return L10n.tr("Ждём второй Mac")
        case .awaitingPeer(let count):
            return L10n.tr("Ждём второй Mac") + " · " + L10n.tr("Ожидают отправки: {0}", arguments: [String(count)])
        }
    }
    @Published var lastSyncedAt: Date?
    // Another action can replace the banner while synchronization awaits Drive.
    private var showingSyncError = false
    @Published var error: String? { didSet { showingSyncError = false } }
    @Published var fatalError: String? {
        didSet {
            if fatalError != oldValue {
                spotlightIndex.reconcile()
                updateCaptureTimer()
            }
        }
    }
    @Published var syncing = false
    @Published private(set) var revision = 0 {
        didSet {
            if needsUsagePruning {
                needsUsagePruning = false
                if pasteUsage.prune(replica.clips) { savePasteUsage() }
            }
            historySearchIndex = HistorySearchIndex()
            cachedSearch = nil
            if hasTextSearch || selectedRule?.smartFilter.usesDomains == true { refreshTextSearch(historyChanged: true) }
        }
    }
    private var ocrScheduleTask: Task<Void,Never>?
    private func scheduleOCRUpdate() {
        guard textIndex.enabled, ocrScheduleTask == nil else { return }
        ocrScheduleTask = Task { [weak self] in
            await Task.yield()
            guard let self else { return }; self.ocrScheduleTask = nil
            if self.textIndex.enabled { self.textIndex.schedule(self.library.visible) }
        }
    }
    // Retain only the most recent rule's decisions, never the URLs themselves.
    // Time-dependent rules bypass this cache so their boundaries stay exact.
    private var domainRule: SmartFilter?
    private var domainMatches: [UUID: (Stamp, Bool)] = [:]

    private func matchesDomainRule(_ clip: Clip, rule: SmartFilter, now: Date) -> Bool {
        guard let stamp = clip.content?.stamp else { return false }
        if let cached = domainMatches[clip.id], stamp == cached.0 { return cached.1 }
        let matched = rule.matches(clip, now: now)
        if domainMatches.count < 50_000 { domainMatches[clip.id] = (stamp, matched) }
        return matched
    }

    private var cachedLibrary: LibrarySnapshot?
    private var cachedSearch: (section: String, query: String, filter: ClipFilter, order: [UUID], chronological: Bool, timeBucket: Int, result: [Clip])?
    @Published private(set) var searching = false
    private var textMatches: [Clip]?
    private var alternateMatches: [Clip]?
    private(set) var layoutAlternative: String?
    var effectiveSearchQuery: String {
        if let layoutAlternative { return layoutAlternative }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? (selectedRule?.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : term
    }
    // A cached text index is independent of collection rules. Filter its results
    // afterwards so an identical query in a different collection stays correct.
    private var backgroundRule: SmartFilter?
    private var imagesIndexedDuringSearch = Set<UUID>()
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = UUID()

    private var historySearchIndex = HistorySearchIndex()
    private var historySearchIndexScope: QuickSearch.Scope?

    struct TextSearch: Sendable {
        let query: String
        let recognized: [UUID: LocalTextIndex.Entry]
        var ruleQuery = ""
        var words: [String] = []

        // Limit extra work per record for pasted paragraphs. Never drop a term.
        nonisolated static func wordTerms(_ query: String) -> [String] {
            guard query.utf8.count <= 1024 else { return [] }
            let terms = query.split(whereSeparator: { $0.isWhitespace })
            return (2...16).contains(terms.count) ? terms.map(String.init) : []
        }

        func highlight(in clip: Clip) -> String {
            guard !words.isEmpty else { return query.isEmpty ? ruleQuery : query }
            // The search already verified every term. Prefer one that cannot
            // come from the title or source, without scanning large bodies again.
            let name = clip.title?.value ?? "", source = clip.content?.value.source ?? ""
            return words.first { !name.localizedStandardContains($0) && !source.localizedStandardContains($0) }
                ?? words.first ?? ""
        }

        func alternate() -> Self? {
            guard words.isEmpty, let replacement = SearchLayout.alternative(for: query) else { return nil }
            return Self(query: replacement, recognized: recognized, ruleQuery: ruleQuery)
        }

        func recognizedText(_ clip: Clip) -> String? {
            guard let entry = recognized[clip.id], entry.fingerprint == clip.content?.value.fingerprint else { return nil }
            return entry.text
        }

        func matches(_ clip: Clip) -> Bool {
            guard let content = clip.content?.value else { return false }
            func contains(_ term: String) -> Bool {
                if term.isEmpty || clip.title?.value.localizedStandardContains(term) == true ||
                    content.source.localizedStandardContains(term) || content.containsText(term) { return true }
                return recognizedText(clip)?.localizedStandardContains(term) == true
            }
            return contains(ruleQuery) && (words.isEmpty ? contains(query) : words.allSatisfy(contains))
        }
    }

    // Domain-only rules can reject records before sorting a cold history.
    // These results must never populate the index keyed only by text.
    nonisolated static func matchingRule(_ input: HistorySearchIndex.Input, rule: SmartFilter, now: Date) throws -> [Clip] {
        func matches(_ clip: Clip) throws -> Bool {
            try Task.checkCancellation()
            return rule.matches(clip, now: now)
        }
        switch input {
        case .cold(let replica): return try replica.visible(matching: matches)
        case .ordered(let records): return try records.filter(matches)
        }
    }

    private var currentTextSearch: TextSearch {
        TextSearch(query: query.trimmingCharacters(in: .whitespacesAndNewlines),
                   recognized: textIndex.enabled ? textIndex.entries : [:],
                   ruleQuery: selectedRule?.query.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                   words: searchAllWords ? TextSearch.wordTerms(query) : [])
    }
    private var hasTextSearch: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            selectedRule?.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    private var needsBackgroundSearch: Bool {
        if replica.clips.count >= 256 { return true }
        // Keep synchronous search for small libraries only. Avoid decoding representations here.
        var budget = 512 * 1024
        for clip in replica.clips.values where !clip.deleted {
            guard let content = clip.content?.value else { continue }
            budget -= content.text.utf8.count + (content.representations["public.utf8-plain-text"]?.count ?? 0)
            budget -= content.representations["public.url"]?.count ?? 0
            budget -= content.source.utf8.count + (clip.title?.value.utf8.count ?? 0)
            if textIndex.enabled, let entry = textIndex.entries[clip.id], entry.fingerprint == content.fingerprint {
                budget -= entry.text.utf8.count
            }
            for item in content.additionalItems ?? [] {
                budget -= item.representations["public.url"]?.count ?? 0
                budget -= (item.text?.utf8.count ?? 0) + (item.representations["public.utf8-plain-text"]?.count ?? 0)
            }
            if budget <= 0 { return true }
        }
        return false
    }

    private func refreshTextSearch(historyChanged: Bool = false) {
        cachedSearch = nil
        let rule = selectedRule?.smartFilter
        let background = (hasTextSearch || rule?.usesDomains == true) && needsBackgroundSearch
        // Writes during debounce are included in the snapshot. Writes during
        // the scan are picked up by one follow-up after publishing its results.
        if historyChanged && background && searchTask != nil { return }
        imagesIndexedDuringSearch.removeAll()
        searchTask?.cancel()
        searchTask = nil
        let generation = UUID()
        searchGeneration = generation
        backgroundRule = background ? rule : nil
        if !historyChanged || !background {
            textMatches = nil
            alternateMatches = nil
            layoutAlternative = nil
        }
        guard background else {
            if searching { searching = false }
            return
        }
        if !searching { searching = true }
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            do { try await Task.sleep(nanoseconds: 75_000_000) } catch { return }
            guard let inputs = await self?.searchInputs(generation: generation) else { return }
            do {
                var index = inputs.index
                let now = Date()
                func collect(_ text: TextSearch) throws -> [Clip] {
                    if text.query.isEmpty, text.ruleQuery.isEmpty, let saved = inputs.saved {
                        return try AppModel.matchingRule(inputs.records, rule: saved, now: now)
                    }
                    let scope: ((Clip) -> Bool)?
                    if let sectionScope = inputs.sectionScope {
                        scope = { sectionScope.contains($0, filter: nil, now: now) }
                    } else {
                        scope = nil
                    }
                    let hits = try index.search(inputs.records, query: text.query, rule: text.ruleQuery, allWords: !text.words.isEmpty,
                                                scope: scope, recognized: text.recognizedText, matches: text.matches)
                    guard let saved = inputs.saved, saved.active else { return hits }
                    return try hits.filter { clip in
                        try Task.checkCancellation()
                        return saved.matches(clip, now: now)
                    }
                }
                let matches = try collect(inputs.search)
                var alternative: [Clip]?
                if let alternate = inputs.search.alternate(),
                   !matches.contains(where: { inputs.temporary.matches($0, now: now) }) {
                    alternative = try collect(alternate)
                }
                try Task.checkCancellation()
                await self?.finishTextSearch(matches, alternative: alternative, generation: generation, temporary: inputs.temporary,
                                             snapshotRevision: inputs.revision, index: index, indexScope: inputs.indexScope)
            } catch { return }
        }
    }

    private struct SearchInputs: Sendable {
        let search: TextSearch
        let records: HistorySearchIndex.Input
        let revision: Int
        let index: HistorySearchIndex
        let saved: SmartFilter?
        let temporary: ClipFilter
        let sectionScope: QuickSearch.Scope?
        let indexScope: QuickSearch.Scope?
    }

    // Taking the snapshot after debounce avoids copying the replica on each intervening write.
    private func searchInputs(generation: UUID) -> SearchInputs? {
        guard generation == searchGeneration else { return nil }
        // Earlier OCR completions are already part of this snapshot.
        imagesIndexedDuringSearch.removeAll()
        var indexScope: QuickSearch.Scope?
        let input: HistorySearchIndex.Input
        if let library = cachedLibrary {
            let candidates = sectionSearch?.candidates(in: library) ?? library.visible
            if candidates.count < library.visible.count { indexScope = sectionSearch }
            input = .ordered(candidates)
        } else {
            input = .cold(replica)
        }
        var index = historySearchIndex
        if indexScope != historySearchIndexScope { index.discardResults() }
        return SearchInputs(search: currentTextSearch, records: input, revision: revision, index: index,
                            saved: backgroundRule, temporary: filter, sectionScope: sectionSearch, indexScope: indexScope)
    }

    private func finishTextSearch(_ matches: [Clip], alternative: [Clip]?, generation: UUID, temporary: ClipFilter,
                                  snapshotRevision: Int, index: HistorySearchIndex, indexScope: QuickSearch.Scope?) {
        guard searchGeneration == generation else { return }
        textMatches = matches
        alternateMatches = alternative
        // A touched card may have moved. Never insert into the old order
        // using a new timestamp. The follow-up scan includes the new index.
        if snapshotRevision == revision {
            if imagesIndexedDuringSearch.isEmpty {
                historySearchIndex = index
                historySearchIndexScope = indexScope
            }
            for id in imagesIndexedDuringSearch { includeRecognizedImage(id) }
        }
        imagesIndexedDuringSearch.removeAll()
        searchTask = nil
        cachedSearch = nil
        if snapshotRevision != revision || (temporary != filter && alternative == nil &&
            currentTextSearch.alternate() != nil && !matches.contains(where: { filter.matches($0) })) {
            refreshTextSearch(historyChanged: true)
            objectWillChange.send()
        } else {
            searching = false
        }
        reconcileSearchSelection()
    }

    private func reconcileSearchSelection() {
        // A background scan hides converted matches until it has ruled out
        // literal ones. Only reconcile marks against a completed result set.
        guard !searching else { return }
        let visible = clips
        if searchSelection == .needsSelection {
            if !marked.isEmpty { marked = [] }
            if selected != nil { selected = nil }
            return
        }
        if !marked.isEmpty { marked.formIntersection(visible.map(\.id)) }
        if !visible.contains(where: { $0.id == selected }) { selected = visible.first?.id }
    }

    // Recognition only adds matches. Keep the current query, selection and any
    // in-flight search alive, even if OCR finishes faster than a full scan.
    private func includeRecognizedImage(_ id: UUID) {
        guard textMatches != nil, let clip = replica.clips[id], !clip.deleted,
              let content = clip.content?.value, textIndex.enabled, let entry = textIndex.entries[id],
              entry.fingerprint == content.fingerprint else { return }
        let search = currentTextSearch
        guard sectionSearch?.contains(clip, filter: nil, now: Date()) != false,
              backgroundRule?.matches(clip) != false else { return }
        // A new literal hit always takes precedence over converted text.
        // Keep both sets separate so a late image never mixes the two.
        if let alternate = search.alternate(),
           (entry.text.localizedStandardContains(alternate.query) ||
            (!alternate.ruleQuery.isEmpty && entry.text.localizedStandardContains(alternate.ruleQuery))),
           alternate.matches(clip) {
            if let existing = alternateMatches {
                let position = LibrarySnapshot.position(clip, in: existing)
                if position == existing.count || existing[position].id != id {
                    alternateMatches?.insert(clip, at: position)
                    cachedSearch = nil
                }
            }
        }
        let hitQuery = !search.query.isEmpty && entry.text.localizedStandardContains(search.query)
        let hitRule = !search.ruleQuery.isEmpty && entry.text.localizedStandardContains(search.ruleQuery)
        if !search.words.isEmpty {
            guard hitRule || search.words.contains(where: { entry.text.localizedStandardContains($0) }) else { return }
            // Evaluate the whole predicate, including terms split across metadata and OCR.
            checkLateMatch(clip) { search.matches(clip) }
            return
        }
        guard hitQuery || hitRule else { return }
        let other = hitQuery ? search.ruleQuery : search.query
        if other.isEmpty || (hitQuery && hitRule) || content.source.localizedStandardContains(other) ||
            clip.title?.value.localizedStandardContains(other) == true {
            insertSearchMatch(clip)
            return
        }
        // Only a mixed OCR/text match needs to inspect large representations.
        checkLateMatch(clip) { content.containsText(other) }
    }

    private func checkLateMatch(_ clip: Clip, check: @escaping @Sendable () -> Bool) {
        let generation = searchGeneration, id = clip.id
        Task { [weak self] in
            let matches = await Task.detached(priority: .userInitiated) { check() }.value
            guard matches, let self, self.searchGeneration == generation,
                  let current = self.replica.clips[id], !current.deleted,
                  current.content?.stamp == clip.content?.stamp, current.title?.stamp == clip.title?.stamp else { return }
            self.insertSearchMatch(current)
            if self.selected == nil || self.layoutAlternative != nil { self.reconcileSearchSelection() }
            self.objectWillChange.send()
        }
    }

    private func insertSearchMatch(_ clip: Clip) {
        guard let matches = textMatches else { return }
        let id = clip.id
        let position = LibrarySnapshot.position(clip, in: matches)
        guard position == matches.count || matches[position].id != id else { return }
        textMatches?.insert(clip, at: position)
        cachedSearch = nil
    }

    private(set) var indexResetRevision = 0
    private func indexChanged(_ change: LocalTextIndex.Change) {
        historySearchIndex = HistorySearchIndex()
        switch change {
        case .reset, .coverage:
            if case .reset = change { spotlightIndex.reconcile() }
            indexResetRevision += 1
            refreshTextSearch()
            if hasTextSearch && !searching { reconcileSearchSelection() }
        case .indexed(let id):
            spotlightIndex.reconcile(id: id)
            if searching {
                imagesIndexedDuringSearch.insert(id)
            } else if textMatches != nil {
                includeRecognizedImage(id)
                if selected == nil || layoutAlternative != nil { reconcileSearchSelection() }
            } else if hasTextSearch {
                cachedSearch = nil
                reconcileSearchSelection()
            }
        }
        objectWillChange.send()
    }

    var library: LibrarySnapshot {
        if let cachedLibrary { return cachedLibrary }
        let value = LibrarySnapshot(replica: replica); cachedLibrary = value; return value
    }
    @Published var filter = ClipFilter() {
        didSet {
            guard !openingSection, filter != oldValue else { return }
            resetResultSelection()
            if clips.isEmpty, !searching, alternateMatches == nil, currentTextSearch.alternate() != nil,
               needsBackgroundSearch {
                refreshTextSearch(historyChanged: true)
            }
        }
    }
    func resetResultSelection() {
        if !marked.isEmpty { marked = [] }
        searchSelection = nil
        selected = clips.first?.id
    }
    @discardableResult func cancelMarkedSelection() -> Bool {
        guard !marked.isEmpty else { return false }
        let focus = focusedClip?.id
        marked = []
        selected = searchSelection == .needsSelection ? nil : (focus ?? clips.first?.id)
        return true
    }
    @Published var marked: Set<UUID> = []
    @Published private var pasteSequence = HistoryPasteSequence() {
        didSet {
            if paused && (pasteSequence.selectionID == nil) != (oldValue.selectionID == nil) {
                updateCaptureTimer()
            }
        }
    }
    private var selectionPasteboardVersion = 0
    var sequenceStarted: Bool { pasteSequence.started }
    var sequenceRemaining: Int { pasteSequence.remaining }
    var sequenceTotal: Int { pasteSequence.total }
    var sequenceSelectionID: UUID? { pasteSequence.selectionID }
    var nextSequenceClip: Clip? { pasteSequence.next.flatMap { replica.clips[$0.clipID] } }
    var nextMarkedCardID: UUID? { sequenceSelectionID == nil ? nil : nextSequenceClip?.id }
    func startMarkedSequence() {
        let cards = markedClips
        guard cards.count >= 2 else { return }
        guard cards.count <= PasteQueue.maximumCount else {
            error = L10n.tr("Для вставки по одной выберите не более {0} карточек.", arguments: [String(PasteQueue.maximumCount)])
            return
        }
        if pasteSequence.startSelection(cards.map(\.id)) {
            selectionPasteboardVersion = pasteboard.changeCount
            prunePasteSequence()
        }
    }

    // Capture can commit a new external copy and reset the selection while
    // the hotkey handler is suspended. Only a fresh command can paste it.
    func sequenceRequestIsCurrent(selectionID: UUID?, changeCount: Int) -> Bool {
        guard selectionID == sequenceSelectionID else { return false }
        return selectionID == nil || (!captureInProgress && changeCount == selectionPasteboardVersion &&
                                      pasteboard.changeCount == changeCount)
    }

    func prepareNextSequenceEntry() -> PasteQueue.Entry? {
        let records = replica.clips
        let history = pasteSequence.started ? [] : Array((library.devices[deviceID] ?? []).prefix(PasteQueue.maximumCount)).map(\.id)
        pasteSequence.prepareForDelivery(historyNewestFirst:history) { records[$0].map { !$0.deleted && $0.content != nil } ?? false }
        return pasteSequence.next
    }
    func finishSequenceEntry(_ id: UUID) { pasteSequence.finish(entryID:id) }
    func restartPasteSequence() { pasteSequence.restart() }
    private func observedExternalCopy(_ id: UUID) { pasteSequence.observedCopy(id) }
    private func prunePasteSequence() {
        guard pasteSequence.started else { return }
        let records = replica.clips
        pasteSequence.prepare(historyNewestFirst:[]) { records[$0].map { !$0.deleted && $0.content != nil } ?? false }
    }
    var focusedClip: Clip? {
        let candidates = marked.isEmpty ? clips : markedClips
        guard searchSelection != .needsSelection else { return nil }
        return candidates.first { $0.id == selected } ?? candidates.first
    }
    var clipsForSelectedPaste: [Clip] {
        let visible = marked.isEmpty ? clips : markedClips
        guard searchSelection != .needsSelection else { return [] }
        if !marked.isEmpty { return visible }
        if let clip = visible.first(where: { $0.id == selected }) { return [clip] }
        return searching ? [] : Array(visible.prefix(1))
    }
    var displayedShortcutIDs: [UUID] = []
    func clipForShortcut(at index: Int) -> Clip? {
        guard displayedShortcutIDs.indices.contains(index) else { return nil }
        let visible = clips
        guard visible.indices.contains(index), visible[index].id == displayedShortcutIDs[index] else { return nil }
        return visible[index]
    }
    func focusCard(_ id: UUID) {
        if !marked.isEmpty && !marked.contains(id) { marked = [] }
        selected = id
    }
    func clipsForDrag(_ anchor: Clip) -> [Clip] { marked.contains(anchor.id) ? markedClips : [anchor] }
    var markedClips: [Clip] { marked.isEmpty ? [] : clips.filter { marked.contains($0.id) } }
    var filterSources: [(id: String, name: String)] { library.sources.map { (id: $0.key, name: $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    func selectCard(_ id: UUID, modifiers: NSEvent.ModifierFlags = []) {
        if modifiers.contains(.shift), let anchor = focusedClip?.id {
            let ids = clips.map(\.id)
            if let start = ids.firstIndex(of: anchor), let end = ids.firstIndex(of: id) { marked.formUnion(ids[min(start, end)...max(start, end)]) }
        } else if modifiers.contains(.command) {
            if marked.isEmpty, let selected { marked.insert(selected) }
            if marked.remove(id) != nil {
                // Keep a surviving focus, otherwise use the first remaining card in display order.
                selected = marked.isEmpty ? id : focusedClip?.id
                return
            }
            marked.insert(id)
        } else if !marked.isEmpty { marked = [] }
        if selected != id || searchSelection == .needsSelection { selected = id }
    }
    func toggleCardMark(_ id: UUID) {
        // Explicit marking starts with only the requested card, regardless of focus.
        if marked.isEmpty {
            marked = [id]
            selected = id
        } else { selectCard(id, modifiers: .command) }
    }
    func markAll() {
        marked = Set(clips.map(\.id))
        selected = focusedClip?.id ?? clips.first?.id
    }
    func changeMarked(_ change: Change, confirmedIDs: [UUID]? = nil) {
        let ids = confirmedIDs ?? markedClips.map(\.id)
        guard !ids.isEmpty, fatalError == nil, let session else { return }
        do {
            let canonical = try canonicalChange(change)
            for id in ids where session.replica.clips[id]?.deleted == false {
                try session.change(canonical, clipID: id)
            }
            marked.subtract(ids)
        } catch { self.error = L10n.tr("Массовое действие остановлено. Уже сохранённые изменения остаются, выделение сохранено: ") + error.localizedDescription }
    }
    // Local to this Mac. A preference change must also cancel in-flight
    // reads and discard startup copies accepted under the previous policy.
    @Published var skipClipboardSecrets = true {
        didSet {
            guard skipClipboardSecrets != oldValue else { return }
            invalidateCaptures()
            settingsDefaults.set(skipClipboardSecrets, forKey: "privacy.skipClipboardSecrets")
        }
    }
    @Published var excludedApps = "" {
        didSet {
            guard excludedApps != oldValue else { return }
            if oldValue.isEmpty { captureSource.applicationActivated() }
            invalidateCaptures()
        }
    }
    @Published private(set) var driveLocation = DriveLocation.hidden
    @Published private(set) var sharedFolderNeedsConsent = false
    @Published private(set) var pairingReview: PairingReview?
    @Published private(set) var deviceTrustNotice: String?
    @Published private(set) var protectedSyncState: ProtectedCloudSync.ViewState?
    @Published private(set) var journalWarning: String?
    private var syncDelay: TimeInterval = 20
    private var wakeAndClockObservation: AnyCancellable?
    @Published var pendingDriveLocation: DriveLocation?
    @Published private(set) var changingDriveLocation = false
    var onboardingDriveFolder = false
    @Published var migrationStatus = ""
    @Published private(set) var committingDriveLocation = false
    private var migrationCancelled = false
    @Published var focusSearchRequest = 0
    @Published var automaticSettingsBackups = UserDefaults.standard.bool(forKey: "settings.backup.enabled") {
        didSet { UserDefaults.standard.set(automaticSettingsBackups, forKey: "settings.backup.enabled") }
    }
    @Published var lastSettingsBackup = UserDefaults.standard.object(forKey: "settings.backup.last") as? Date
    @Published var backupStatus = ""
    @Published private(set) var settingsCloudBusy = false
    @Published private(set) var archiveBusy = false
    private var drainingArchiveEdits = false
    @Published var archiveStatus = ""
    @Published var automaticArchiveBackups = UserDefaults.standard.bool(forKey:"archive.backup.enabled") { didSet { UserDefaults.standard.set(automaticArchiveBackups,forKey:"archive.backup.enabled") } }
    @Published var lastArchiveBackup = UserDefaults.standard.object(forKey:"archive.backup.last") as? Date
    private var lastArchiveAttempt = Date.distantPast
    private var lastBackupAttempt = Date.distantPast
    let textIndex: LocalTextIndex
    let spotlightIndex: SpotlightIndex
    private var spotlightObservation: AnyCancellable?
    var spotlightSupported: Bool { spotlightIndex.supported }
    var spotlightEnabled: Bool {
        get { spotlightIndex.enabled }
        set {
            guard !newValue || spotlightHistoryReady else { return }
            spotlightIndex.setEnabled(newValue)
        }
    }
    var spotlightScope: SpotlightScope {
        get { spotlightIndex.scope }
        set { spotlightIndex.setScope(newValue) }
    }
    var spotlightStatus: String? { spotlightIndex.status }
    var spotlightCanRetry: Bool { spotlightIndex.canRetry }
    func retrySpotlight() { spotlightIndex.retry() }

    // Only durable, currently authorized cards may be opened from Spotlight.
    // The system can deliver an identifier from a stale search result.
    var spotlightHistoryReady: Bool { session != nil && !temporaryStorage && fatalError == nil }
    func spotlightClip(id: UUID) -> Clip? {
        guard spotlightHistoryReady, let clip = replica.clips[id],
              spotlightIndex.allows(clip, deviceID: deviceID) else { return nil }
        return clip
    }
    let shortcuts = KeyboardShortcuts()
    var previewRequested: ((Clip, String) -> Void)?
    let mouse = MouseScrollController()
    let pastePermission = PastePermission()
    let updates: AppUpdateService
    let auth: GoogleOAuth
    @Published private(set) var reconnectingGoogleDrive = false {
        didSet { updateSyncTimer() }
    }
    private var authObservation: AnyCancellable?
    var googleRecoveryRequired: GoogleOAuth.RecoveryScope? {
        guard auth.connected else { return nil }
        if auth.accountRecoveryRequired { return .account }
        if driveLocation.folderID != nil && auth.folderRecoveryRequired { return .folder }
        return nil
    }
    var canUseGoogleDrive: Bool {
        auth.connected && googleRecoveryRequired == nil && !auth.signingIn && !reconnectingGoogleDrive
    }
    let pasteboard: NSPasteboard
    private let readClipboardAllowed: () -> Bool
    private var emptyReplica: Replica
    private var session: HistorySession? { didSet { prunePasteSequence() } }
    var replica: Replica { session?.replica ?? emptyReplica }
    private var historyKeys: HistoryKeys?
    private var rawKey: Data? { historyKeys?.journalKey }
    private let file: URL
    private var secrets: any SecretStore
    @Published private(set) var temporaryStorage = false
    @Published private(set) var storageWarning: String?
    private var localDirectory: URL { file.deletingLastPathComponent().appendingPathComponent("Local", isDirectory: true) }
    private var lastChange: Int
    private var captureSource = ClipboardSourceGate()
    private var activationObservation: AnyCancellable?
    private var syncTimer: Timer?
    var hasScheduledSync: Bool { syncTimer?.isValid == true }
    private var maintenanceTimer: Timer?
    var provider: (any SyncProvider)? {
        didSet { resetHistoryProgress() }
    }

    init(testDirectory: URL? = nil, pasteboard: NSPasteboard = .general, deviceID: String? = nil,
         testVersion: String? = nil, testTextIndex: LocalTextIndex? = nil, deferHistory: Bool = false,
         settingsDefaults suppliedDefaults: UserDefaults? = nil, updateChannelEnabled: Bool = true,
         testSpotlightIndex: SpotlightIndex? = nil, testClipboardAccess: (() -> Bool)? = nil) {
        // Isolated histories represent different Macs, even inside one XCTest process.
        // Reopening the same history must reuse only its own sharing and retention flags.
        let settingsDefaults = suppliedDefaults ?? testDirectory.flatMap {
            UserDefaults(suiteName: "org.lenta.fixture." + CloudVault.identity(Data($0.standardizedFileURL.path.utf8)))
        } ?? .standard
        self.settingsDefaults = settingsDefaults
        recordingDefaults = suppliedDefaults ?? .standard
        pauseUntil = recordingDefaults.object(forKey: "pauseUntil") as? Date
        let share = settingsDefaults.object(forKey: "settings.shared") as? Bool ?? true
        sharesSettings = share
        if !share {
            independentTheme = settingsDefaults.string(forKey: "settings.localTheme").flatMap(LentaTheme.init(rawValue:)) ?? .system
        }
        skipClipboardSecrets = settingsDefaults.object(forKey: "privacy.skipClipboardSecrets") as? Bool ?? true
        keepDuplicates = settingsDefaults.bool(forKey: "history.keepDuplicates")
        self.pasteboard = pasteboard; lastChange = pasteboard.changeCount
        readClipboardAllowed = testClipboardAccess ?? {
            if #available(macOS 15.4, *) { return pasteboard.accessBehavior != .alwaysDeny }
            return true
        }
        file = (testDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lenta", isDirectory: true)).appendingPathComponent("vault.bin")
        let defaults = UserDefaults.standard
        let device = deviceID ?? defaults.string(forKey: "deviceID") ?? UUID().uuidString
        if deviceID == nil { defaults.set(device, forKey: "deviceID") }
        emptyReplica = Replica(device: device)
        let store: any SecretStore
        do { store = try LocalSecretStore(directory: file.deletingLastPathComponent().appendingPathComponent("Local")) }
        catch { store = MemorySecretStore() }
        secrets = store
        updates = AppUpdateService(installedVersion: testDirectory == nil ? nil : testVersion,
                                   channelEnabled: updateChannelEnabled)
        auth = GoogleOAuth(loadSavedCredentials: testDirectory == nil, secrets: store)
        // Attach the persistent OCR index only after the history journal opens successfully.
        textIndex = testTextIndex ?? LocalTextIndex(store: MemorySecretStore())
        spotlightIndex = testSpotlightIndex ?? SpotlightIndex(defaults: settingsDefaults, supported: testDirectory == nil)
        spotlightIndex.snapshot = { [weak self] in
            guard let self, self.spotlightHistoryReady else { return nil }
            return SpotlightIndex.Snapshot(clips: self.replica.clips, deviceID: self.deviceID,
                recognized: self.textIndex.enabled ? self.textIndex.entries : [:])
        }
        spotlightIndex.checkpointStore = { [weak self] in
            guard let self, self.spotlightHistoryReady else { return nil }
            return self.secrets as? LocalSecretStore
        }
        spotlightObservation = spotlightIndex.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        textIndex.changed = { [weak self] change in self?.indexChanged(change) }
        updates.syncInProgress = { [weak self] in self?.syncing == true }
        updates.restartBlockReason = { [weak self] in
            guard let self, !self.temporaryStorage, self.fatalError == nil else {
                return L10n.tr("Дождитесь завершения обмена и проверьте локальное хранилище.")
            }
            if self.archiveBusy || self.changingDriveLocation || self.settingsCloudBusy {
                return L10n.tr("Дождитесь завершения другой операции с хранилищем.")
            }
            return nil
        }
        // A saved exclusion is a privacy choice, even on profiles predating the explicit marker.
        excludedApps = settingsDefaults.string(forKey: "excludedApps") ?? ""
        UserDefaults.standard.set(panelPercent, forKey: "panelPercent")
        if !deferHistory {
            loadStorage(interactive: false)
            loadLocalPreferences()
        }
        authObservation = auth.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            // Read the new connection and recovery state after @Published's willSet.
            Task { @MainActor [weak self] in self?.updateSyncTimer() }
        }
    }

    private func loadLocalPreferences() {
        if let data = try? secrets.get("dismissed-deliveries"), let ids = try? JSONDecoder().decode(Set<UUID>.self, from: data) {
            dismissedDeliveries = ids
        }
        if let data = try? secrets.get("devices"), let saved = try? JSONDecoder().decode([SyncDevice].self, from: data) {
            knownDevices = saved.filter(\.valid)
        }
        if let data = try? secrets.get("collections"), let saved = try? CollectionCatalog.decodeLegacyOrdering(from: data) { collectionCatalog = saved }
        if let data = try? secrets.get("hidden-devices"), let saved = try? JSONDecoder().decode(Set<String>.self,from:data), saved.count <= 1000 { hiddenDeviceIDs = saved }
        if let data = try? secrets.get("history-order"), let ids = try? JSONDecoder().decode([UUID].self, from: data) { historyOrder = ids }
        if let data = try? secrets.get("section-orders"), let saved = try? JSONDecoder().decode([String: [UUID]].self, from: data) { sectionOrders = saved }
        if let data = try? secrets.get("chronological-sections"), let saved = try? JSONDecoder().decode(Set<String>.self, from: data) { chronologicalSections = saved }
        if temporaryStorage || fatalError != nil { loadDriveLocation() }
    }

    private func loadDriveLocation() {
        let data = try? secrets.get("drive-location")
        let saved = data.flatMap { try? JSONDecoder().decode(DriveLocation.self, from: $0) }
        driveLocation = saved.flatMap { $0.valid ? $0 : nil } ?? .hidden
        provider = GoogleDriveProvider(auth: auth, location: driveLocation)
    }

    private func observe(_ session: HistorySession) {
        cachedLibrary = nil
        domainMatches.removeAll()
        textIndex.reconcile(with: session.replica)
        scheduleOCRUpdate()
        session.committed = { [weak self] previous, current in
            guard let self else { return }
            // Touching or moving a card does not change searchable fields.
            if previous?.content?.stamp != current.content?.stamp ||
                previous?.title?.stamp != current.title?.stamp ||
                previous?.isFavorite != current.isFavorite || previous?.deleted != current.deleted {
                self.spotlightIndex.reconcile(id: current.id)
            }
            if !current.deleted {
                let wasImage = previous?.deleted == false && previous?.content?.value.hasImages == true
                let isImage = current.content?.value.hasImages == true
                if wasImage != isImage || (isImage && previous?.content?.value.fingerprint != current.content?.value.fingerprint) {
                    // Reject a recognition already in flight before queueing the new image.
                    self.textIndex.removeRecord(current.id)
                    self.scheduleOCRUpdate()
                } else if isImage, self.textIndex.unindexedImageIDs.contains(current.id), previous?.lastUsed != current.lastUsed {
                    self.scheduleOCRUpdate()
                }
                return
            }
            self.domainMatches.removeValue(forKey: current.id)
            self.textIndex.removeRecord(current.id)
            if self.isPinned(current.id) && !self.temporaryStorage {
                do { try self.updateOrganization(.pin(current.id, false)) }
                catch { self.error = L10n.tr("Очистка не завершена: {0}", arguments: [error.localizedDescription]) }
            }
        }
        session.snapshotCommitted = { [weak self] record in
            self?.cachedSearch = nil
            self?.cachedLibrary?.apply(record)
            if record.unavailableForPaste {
                self?.needsUsagePruning = true
                self?.prunePasteSequence()
            }
        }
        session.editCleanupFailed = { [weak self] error in
            self?.error = L10n.tr("Очистка не завершена: {0}", arguments: [error.localizedDescription])
        }
        session.changed = { [weak self] in
            guard let self else { return }
            self.revision += 1
            if !self.syncing && self.syncDelay > 20 { self.scheduleSync(after: 20) }
        }
    }
    private var pendingEdit: Task<Void, Never>?
    private var pendingEditGeneration = 0
    private var captureInProgress = false
    private var acceptingEdits = true
    private func enqueueEdit(onRejected: (@MainActor () -> Void)? = nil,
                             _ action: @escaping @MainActor () async throws -> Void) {
        guard acceptingEdits else {
            if let onRejected { Task { @MainActor in onRejected() } }
            return
        }
        let previous = pendingEdit
        pendingEditGeneration += 1; let generation = pendingEditGeneration
        pendingEdit = Task { [weak self] in
            await previous?.value
            guard let self else { onRejected?(); return }
            defer { if self.pendingEditGeneration == generation { self.pendingEdit = nil } }
            while self.archiveBusy && !self.drainingArchiveEdits { try? await Task.sleep(nanoseconds: 10_000_000) }
            guard self.fatalError == nil else { onRejected?(); return }
            do { try await action() }
            catch { self.error = L10n.tr("Не удалось сохранить: {0}", arguments: [error.localizedDescription]) }
        }
    }
    func waitForPendingEdits() async {
        repeat {
            while let pending = pendingEdit { await pending.value }
            while captureInProgress || !startupCopies.isEmpty || startupWriter != nil { try? await Task.sleep(nanoseconds: 5_000_000) }
        } while pendingEdit != nil
        await session?.waitForWrites()
    }
    var hasPendingWrites: Bool { pendingEdit != nil || captureInProgress || !startupCopies.isEmpty || startupWriter != nil || session?.hasPendingWrites == true }
    func beginTermination() {
        acceptingEdits = false
        capturePhase = .stopped
        updateCaptureTimer()
        activationObservation = nil
        settingsObservation = nil
        settingsGeneration = UUID()
        captureSource.applicationActivated()
        wakeAndClockObservation = nil
        syncTimer?.invalidate(); syncTimer = nil
        maintenanceTimer?.invalidate(); maintenanceTimer = nil
    }
    func prepareForTermination() async {
        beginTermination()
        await waitForPendingEdits()
        await spotlightIndex.finish()
    }
    @discardableResult func changeAsync(_ change: Change, clip: UUID) async -> Bool {
        guard fatalError == nil, let session else { return false }
        do {
            let canonical = try canonicalChange(change)
            try await session.changeAsync(canonical, clipID: clip)
            return true
        } catch {
            self.error = L10n.tr("Не удалось сохранить запись: {0}", arguments: [error.localizedDescription]); paused = true; return false
        }
    }
    func requestChange(_ change: Change, clip: UUID) {
        enqueueEdit { [weak self] in
            guard let self, let session = self.session else { return }
            if case .delete = change { try await self.moveToTrash(clip, session: session, preservingSaved: false) }
            else { _ = await self.changeAsync(change, clip: clip) }
        }
    }
    enum PreviewSaveResult { case saved, sourceUnavailable, temporaryStorage, failed }

    func requestPreviewSave(_ text: String, from original: Clip,
                            completion: @escaping @MainActor (PreviewSaveResult) -> Void) {
        // Register before returning to AppKit so termination drains this edit too.
        enqueueEdit(onRejected: { completion(.failed) }) {
            guard !self.temporaryStorage else {
                completion(.temporaryStorage)
                return
            }
            // Validate after earlier edits, including a queued deletion of the source.
            guard let current = self.replica.clips[original.id], !current.deleted,
                  current.content?.stamp == original.content?.stamp,
                  current.content?.value.fingerprint == original.content?.value.fingerprint else {
                completion(.sourceUnavailable)
                return
            }
            let id = UUID()
            let content = CardText.content(text, device: self.deviceName)
            guard await self.changeAsync(.insert(content), clip: id),
                  let card = self.replica.clips[id], !card.deleted,
                  card.content?.value.text.utf8.elementsEqual(text.utf8) == true else {
                completion(.failed)
                return
            }
            completion(.saved)
        }
    }
    func requestToggleFavorite(_ id: UUID) {
        enqueueEdit { [weak self] in
            guard let self, let clip = self.replica.clips[id], !clip.deleted else { return }
            _ = await self.changeAsync(.favorite(!clip.isFavorite), clip: id)
        }
    }
    func requestChangeMarked(_ change: Change, confirmedIDs: [UUID]? = nil) {
        let ids = confirmedIDs ?? markedClips.map(\.id)
        enqueueEdit { [weak self] in
            guard let self, let session = self.session else { return }
            let canonical = try self.canonicalChange(change)
            for id in ids where session.replica.clips[id]?.deleted == false {
                if case .delete = canonical { try await self.moveToTrash(id, session: session, preservingSaved: false) }
                else { try await session.changeAsync(canonical, clipID: id) }
            }
            self.marked.subtract(ids)
        }
    }
    func pruneHistoryAsync(all: Bool = false, now: Date = Date(), confirmedIDs: Set<UUID>? = nil) async {
        do {
            if try await localTrash.scan(now: now).expired { trashRevision += 1 }
        }
        catch { self.error = L10n.tr("Очистка не завершена: {0}", arguments: [error.localizedDescription]) }
        // Connected replicas must receive remote favorites before automatic cleanup.
        guard all || !auth.connected, let session, !temporaryStorage else { return }
        await pruneHistoryAsync(session: session, all: all, now: now, confirmedIDs: confirmedIDs)
    }
    private func pruneHistoryAsync(session: HistorySession, all: Bool = false, now: Date = Date(), confirmedIDs: Set<UUID>? = nil) async {
        let cutoff = now.addingTimeInterval(-Double(max(0, retentionDays)) * 86400)
        let days = retentionDays, limit = historyLimitGB
        let candidates = historyPruneCandidates(session, before: all ? nil : cutoff)
        let ids = confirmedIDs.map { candidates.intersection($0) } ?? candidates
        let lastUse = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            session.replica.clips[id].map { (id, $0.lastUsed) }
        })
        do {
            try await session.compactAsync()
            var removed = 0
            for id in ids {
                guard self.session === session else { break }
                if let clip = session.replica.clips[id], !clip.deleted {
                    guard canClean(clip) else { continue }
                    if all && confirmedIDs != nil {
                        if try await moveToTrash(id, session: session, preservingSaved: true) { removed += 1 }
                        continue
                    }
                }
                let purged = try await session.purgeAsync(id, preservingSaved: true, lastUsedBefore: all ? nil : now) {
                    guard self.session === session else { return false }
                    guard let current = session.replica.clips[id], !current.deleted else { return true }
                    return self.canClean(current) && self.historyLimitGB == limit && self.retentionDays == days
                        && current.lastUsed == lastUse[id]
                }
                if purged { removed += 1 }
            }
            if !ids.isEmpty { cleanupStatus = L10n.tr("Удалено записей: {0}. Избранное и коллекции сохранены.", arguments: [String(removed)]) }
        } catch { self.error = L10n.tr("Очистка не завершена: {0}", arguments: [error.localizedDescription]) }
    }
    func requestPruneHistory(all: Bool = false) {
        guard all else {
            enqueueEdit { [weak self] in await self?.pruneHistoryAsync() }
            return
        }
        guard let session, !temporaryStorage else { return }
        let confirmed = historyPruneCandidates(session, before: nil)
        enqueueEdit { [weak self] in
            guard let self, self.session === session else { return }
            await self.pruneHistoryAsync(all: true, confirmedIDs: confirmed)
        }
    }
    func requestClearSection(_ name: String, delete: Bool) {
        if name == "История" { requestPruneHistory(all: true); return }
        // Capture the affected IDs at confirmation, before an asynchronous write.
        let ids = records(in: name).map(\.id), identity = collectionIdentity(name) ?? name
        if !delete && name != "Избранное" && !name.hasPrefix("device:") {
            guard let session else { return }
            enqueueEdit { [weak self] in
                guard let self else { return }
                for id in ids {
                    guard self.session === session else { return }
                    try await session.clearCollectionAsync(identity, clipID: id) { self.session === session }
                }
            }
            return
        }
        enqueueEdit { [weak self] in
            guard let self, let session = self.session else { return }
            guard !name.hasPrefix("device:") else { return }
            for id in ids { try await session.changeAsync(name == "Избранное" ? .favorite(false) : .collection(""), clipID: id) }
            if delete {
                var candidate = self.collectionCatalog
                try candidate.remove(identity, device: self.deviceID); try self.saveCatalog(candidate)
                if self.section == name { self.leaveMissingSection() }
            }
        }
    }
    @discardableResult func requestDrop(_ ids: [UUID], into name: String) -> Bool {
        let valid = Array(Set(ids)).filter { replica.clips[$0]?.content != nil && replica.clips[$0]?.deleted == false }
        guard !valid.isEmpty, fatalError == nil, session != nil, acceptingEdits else { return false }
        enqueueEdit { [weak self] in
            guard let self, let session = self.session else { return }
            if name != "История" && name != "Избранное", self.collectionIdentity(name) == nil { try self.createCollection(name, select: false) }
            let change: Change = name == "Избранное" ? .favorite(true) : .collection(name == "История" ? "" : self.collectionIdentity(name) ?? name)
            for id in valid { try await session.changeAsync(change, clipID: id) }
            self.status = name == "Избранное" ? L10n.tr("Добавлено в избранное") : L10n.tr("Коллекция обновлена")
        }
        return true
    }
    private var shouldStartPaused: Bool {
        pauseUntil != nil || !recordingDefaults.bool(forKey: "recordingEnabled")
    }

    private enum CapturePhase { case stopped, startup, running }
    private enum CaptureWakeup: Equatable { case poll, resume(Date) }
    private var capturePhase = CapturePhase.stopped
    private var captureWakeup: CaptureWakeup?
    private var captureTimer: Timer?
    private weak var initialSession: HistorySession?
    private var startupWriter: Task<Void, Never>?
    private var captureGeneration = UUID()
    private struct PendingCopy {
        let capture: RichClipboard.Capture
        let source: NSRunningApplication?
        let notices: [String]
        let copiedAt: Date
        let cost: Int
    }
    private var startupCopies: [PendingCopy] = []
    private var startupSkipped = 0

    private func invalidateCaptures() {
        captureGeneration = UUID()
        startupCopies.removeAll()
        startupSkipped = 0
    }

    private func observeActivations() {
        guard activationObservation == nil else { return }
        // Also catch switches away and back between two identical foreground samples.
        activationObservation = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] _ in self?.captureSource.applicationActivated() }
    }

    private func updateCaptureTimer(rescheduleTimedPause: Bool = false) {
        // A paused clipboard only needs polling while a manual paste queue
        // must notice replacement copies. A timed pause has its own deadline.
        let next: CaptureWakeup?
        if capturePhase == .stopped { next = nil }
        else if !paused || sequenceSelectionID != nil { next = .poll }
        else { next = fatalError == nil ? pauseUntil.map(CaptureWakeup.resume) : nil }
        if next == captureWakeup {
            guard rescheduleTimedPause, case .resume? = next else { return }
        }
        captureTimer?.invalidate()
        captureTimer = nil
        captureWakeup = next
        switch next {
        case .poll:
            captureTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollClipboard() }
            }
            captureTimer?.tolerance = 0.05
        case .resume(let deadline):
            let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.captureWakeup == .resume(deadline) else { return }
                    self.captureTimer = nil
                    self.captureWakeup = nil
                    _ = self.resumeIfNeeded()
                    if Date() < deadline { self.updateCaptureTimer() }
                }
            }
            captureTimer = timer
            RunLoop.main.add(timer, forMode: .default)
        case nil:
            break
        }
    }

    private func pollClipboard() {
        guard captureWakeup == .poll else { return }
        // Exclusions still sample the foreground on idle ticks. Without
        // rules, version and queue state are enough to skip the work.
        if excludedApps.isEmpty, pauseUntil == nil {
            let version = pasteboard.changeCount
            if version == lastChange,
               sequenceSelectionID == nil || version == selectionPasteboardVersion { return }
        }
        Task { @MainActor [weak self] in
            guard let self, self.captureWakeup == .poll else { return }
            await self.captureAsync(polling: true)
        }
    }

    func beginStartupObservation() {
        guard session == nil, capturePhase == .stopped, acceptingEdits else { return }
        observeActivations()
        paused = shouldStartPaused
        _ = resumeIfNeeded()
        // Establish a foreground baseline only for the unchanged launch clipboard.
        let foreground = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if pasteboard.changeCount == lastChange {
            _ = captureSource.shouldCapture(changeCount: lastChange, lastChange: &lastChange,
                                            foreground: foreground, excludedApps: excludedApps)
        }
        capturePhase = .startup
        updateCaptureTimer()
    }

    private func bufferCopy(_ copy: PendingCopy) {
        guard !copy.capture.items.isEmpty else { startupSkipped += copy.capture.skippedCount; return }
        // Retain the newest whole batches, bounded even for image-heavy launches.
        guard copy.cost <= OperationCodec.maximumRepresentationBytes else {
            startupSkipped += copy.capture.items.count + copy.capture.skippedCount
            return
        }
        var bytes = startupCopies.reduce(copy.cost) { $0 + $1.cost }
        while startupCopies.count >= 32 || bytes > OperationCodec.maximumRepresentationBytes {
            let removed = startupCopies.removeFirst()
            bytes -= removed.cost
            startupSkipped += removed.capture.items.count + removed.capture.skippedCount
        }
        startupCopies.append(copy)
    }

    private func finishStartupObservation() {
        capturePhase = .stopped
        updateCaptureTimer()
        initialSession = session
        guard let session, !paused, fatalError == nil else { invalidateCaptures(); return }
        if startupSkipped > 0 {
            reportCapture(.init(skippedCount: startupSkipped), notices: [])
            startupSkipped = 0
        }
        guard !startupCopies.isEmpty else { return }
        startupWriter = Task { @MainActor [self, captureGeneration] in
            defer { startupCopies.removeAll(); startupWriter = nil }
            while !startupCopies.isEmpty, self.session === session, self.captureGeneration == captureGeneration {
                await persistCopy(startupCopies.removeFirst())
            }
        }
    }

    /// The delegate waits here before registering hotkeys or accepting edits.
    func openInitialHistory() async {
        guard session == nil, !openingHistory else { return }
        beginStartupObservation()
        openingHistory = true
        defer {
            loadLocalPreferences()
            openingHistory = false
            finishStartupObservation()
        }
        do {
            let store = try LocalSecretStore(directory: localDirectory)
            let migration = try store.prepareJournal()
            let keys = try await migration.openAsync()
            let directory = localDirectory.appendingPathComponent(keys.journalName, isDirectory: true)
            let cipher = try Vault(rawKey: keys.journalKey)
            let ocr = textIndex.prepareStore(store)
            defer { ocr.cancel() }
            let result = try await HistorySession.open(device: emptyReplica.device, directory: directory, cipher: cipher)
            let snapshot = await ocr.value
            installHistory(result.session, store: store, keys: keys, library: result.library, ocr: snapshot)
        } catch {
            useTemporaryHistory(after: error)
        }
    }

    private var openingHistory = false

    func retryStorage() async -> Bool {
        repeat {
            guard acceptingEdits, !Task.isCancelled else { return false }
            await waitForPendingEdits()
        } while hasPendingWrites
        return acceptingEdits && !Task.isCancelled && loadStorage(interactive: true)
    }

    @discardableResult func loadStorage(interactive: Bool) -> Bool {
        guard !openingHistory else { return false }
        guard session == nil || temporaryStorage else { return true }
        // Keep this check and the snapshot of the temporary session on the same actor turn.
        guard !hasPendingWrites else { return false }
        do {
            let store = try LocalSecretStore(directory: localDirectory)
            let keys = try store.prepareJournal().open()
            let journalDirectory = localDirectory.appendingPathComponent(keys.journalName, isDirectory: true)
            let nextVault = try Vault(rawKey: keys.journalKey)
            let journal = try EncryptedFileJournal(directory: journalDirectory, cipher: nextVault)
            let loaded = try HistorySession(device: emptyReplica.device, journal: journal, cipher: nextVault)
            if temporaryStorage, let session {
                let saved = try store.get("collections").map { data in
                    try CollectionCatalog.decodeLegacyOrdering(from: data)
                } ?? CollectionCatalog()
                var merged = CollectionCatalog()
                try merged.merge(saved)
                // Retrying a journal import is safe by operation ID. Keep captured clips
                // on disk even if the independent collection metadata still needs attention.
                try loaded.importOperations(Array(session.replica.operations.values))
                do {
                    try merged.merge(collectionCatalog)
                    if merged != saved { try store.set(JSONEncoder().encode(merged), account: "collections") }
                } catch {
                    storageWarning = L10n.tr("История сохранена на диск. Коллекции не объединены. Новые записи пока останутся в памяти.") + " " + error.localizedDescription
                    self.error = storageWarning
                    status = L10n.tr("Временная история · до выхода из приложения")
                    return false
                }
                collectionCatalog = merged
                cachedSearch = nil
            }
            installHistory(loaded, store: store, keys: keys, library: nil)
            return true
        } catch {
            useTemporaryHistory(after: error)
            return false
        }
    }

    private func installHistory(_ loaded: HistorySession, store: LocalSecretStore, keys: HistoryKeys,
                                library: LibrarySnapshot?, ocr: LocalTextIndex.Snapshot? = nil) {
        let shouldPause = shouldStartPaused
        secrets = store
        // Recovery can replace an in-memory store. Bind the provider to the restored
        // folder before reloading credentials and allowing automatic synchronization.
        loadDriveLocation()
        auth.useSecretStore(store)
        textIndex.useStore(store, prepared: ocr)
        historyKeys = keys; session = loaded; temporaryStorage = false; storageWarning = nil
        observe(loaded)
        pasteUsage = (try? store.get(PasteUsage.account).map { try PasteUsage(data: $0) }) ?? PasteUsage()
        needsUsagePruning = true
        cachedLibrary = library
        fatalError = nil; error = nil
        paused = shouldPause
        status = L10n.tr("Локально · синхронизация отключена")
        revision += 1
        spotlightIndex.reconcile()
        updateSyncTimer()
    }

    private func useTemporaryHistory(after error: Error) {
        let shouldPause = shouldStartPaused
        storageWarning = L10n.tr("История временно хранится в памяти до выхода из Lenta. Локальный архив не изменён. ") + error.localizedDescription
        if session == nil {
            do {
                let key = try Vault.randomKey(), cipher = try Vault(rawKey: key)
                session = try HistorySession(device: emptyReplica.device, journal: MemoryJournal(), cipher: cipher)
                if let session { observe(session) }
                historyKeys = nil; temporaryStorage = true
                paused = shouldPause
            } catch { fatalError = error.localizedDescription; paused = true }
        }
        self.error = storageWarning
        status = L10n.tr("Временная история · до выхода из приложения")
        spotlightIndex.reconcile()
    }

    static let frequent = "device:@frequent"
    private var pasteUsage = PasteUsage()
    private var needsUsagePruning = false
    var frequentClips: [Clip] {
        let records = replica.clips
        return pasteUsage.frequent.compactMap { id in
            guard let clip = records[id], !clip.deleted, clip.content != nil else { return nil }
            return clip
        }
    }

    func recordPasted(_ ids: [UUID]) {
        let records = replica.clips
        let live = ids.filter { records[$0]?.deleted == false && records[$0]?.content != nil }
        guard !live.isEmpty else { return }
        objectWillChange.send()
        pasteUsage.record(live)
        cachedSearch = nil
        savePasteUsage()
    }

    func resetPasteUsage() {
        do { if !temporaryStorage { try secrets.remove(PasteUsage.account) } }
        catch { self.error = error.localizedDescription; return }
        objectWillChange.send()
        pasteUsage = PasteUsage()
        cachedSearch = nil
        if section == Self.frequent { openSection("История") }
    }

    private func savePasteUsage() {
        guard !temporaryStorage else { return }
        do {
            if let data = try pasteUsage.encoded { try secrets.set(data, account: PasteUsage.account) }
            else { try secrets.remove(PasteUsage.account) }
        } catch { self.error = error.localizedDescription }
    }

    func records(in section: String) -> [Clip] {
        if section == Self.frequent { return frequentClips }
        if section == Self.inbox { return inboxClips }
        if section.hasPrefix("device:@smart/") { return library.visible }
        if section == "История" { return library.devices[deviceID] ?? [] }
        if section == "Избранное" { return library.favorites }
        if section.hasPrefix("device:") { return library.devices[String(section.dropFirst(7))] ?? [] }
        let id = collectionIdentity(section) ?? section
        guard !collectionCatalog.isRemoved(id) else { return [] }
        return library.collections[id] ?? []
    }
    // A refinement belongs to the current query, never to the saved collection.
    // Keep the stable collection ID even if sync renames the sidebar item.
    @Published private(set) var sectionSearch: QuickSearch.Scope?
    var hasPanelSearch: Bool {
        !section.hasPrefix("device:@smart/") && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var isGlobalSearch: Bool { hasPanelSearch && sectionSearch == nil }
    var sectionSearchChoice: (scope: QuickSearch.Scope, name: String)? {
        guard hasPanelSearch, section != Self.inbox, section != Self.frequent else { return nil }
        if section == "Избранное" { return (.favorites, L10n.tr("Избранное")) }
        if section == "История" { return (.device(deviceID), L10n.tr("Этот Mac")) }
        if section.hasPrefix("device:") {
            let id = String(section.dropFirst(7))
            let name = id == deviceID ? L10n.tr("Этот Mac") : otherDevices.first { $0.id == id }?.name
            return (.device(id), name ?? L10n.tr("Область недоступна"))
        }
        // The last card in a legacy collection can disappear before its catalog arrives.
        if case .collection(let id) = sectionSearch {
            return (.collection(id), collectionIdentity(section) == id ? section : L10n.tr("Область недоступна"))
        }
        guard let id = collectionIdentity(section), !collectionCatalog.isRemoved(id) else { return nil }
        return (.collection(id), section)
    }
    func searchCurrentSection(_ enabled: Bool) {
        guard hasPanelSearch, enabled != (sectionSearch != nil) else { return }
        if enabled {
            guard let choice = sectionSearchChoice else { return }
            sectionSearch = choice.scope
        } else {
            sectionSearch = nil
        }
        refreshTextSearch()
        resetResultSelection()
    }
    private func leaveMissingSection() {
        if sectionSearch != nil {
            openSection("История")
        } else {
            section = "История"
            selected = clips.first?.id
        }
    }
    private var hasTimeFilter: Bool { filter.period != .all || (selectedRule?.filter.period ?? .all) != .all }
    var incompleteImageSearchNotice: String? {
        guard hasTextSearch, !textIndex.unindexedImageIDs.isEmpty else { return nil }
        let savedFilter = selectedRule?.smartFilter
        if sectionSearch != nil || filter.active || savedFilter?.active == true {
            let now = Date()
            let records = replica.clips
            guard textIndex.unindexedImageIDs.contains(where: { id in
                guard let clip = records[id], !clip.deleted else { return false }
                return sectionSearch?.contains(clip, filter: nil, now: now) != false &&
                    filter.matches(clip, now: now) && savedFilter?.matches(clip, now: now) != false
            }) else { return nil }
        }
        return L10n.tr("Поиск по изображениям пока неполон")
    }
    var canReorderCards: Bool { !hasPanelSearch && !section.hasPrefix("device:") }
    func savedOrder(in section: String) -> [UUID] { section == "История" ? historyOrder : sectionOrders[collectionIdentity(section) ?? section] ?? [] }
    func hasManualOrder(in section: String) -> Bool { !savedOrder(in: section).isEmpty }
    func orderedRecords(in section: String) -> [Clip] {
        let source = records(in: section)
        let order = savedOrder(in: section)
        guard !order.isEmpty, !chronologicalSections.contains(collectionIdentity(section) ?? section) else { return source }
        return LibrarySnapshot.manualOrder(source, saved: order)
    }
    var clips: [Clip] {
        let order = savedOrder(in: section), chronological = chronologicalSections.contains(collectionIdentity(section) ?? section)
        let timeBucket = hasTimeFilter ? Int(Date().timeIntervalSince1970 / 60) : 0
        if let cache = cachedSearch, cache.section == section, cache.query == query, cache.filter == filter, cache.order == order, cache.chronological == chronological, cache.timeBucket == timeBucket { return cache.result }
        let now = Date(), textSearch = hasTextSearch || backgroundRule != nil
        let matches: [Clip]
        if !textSearch {
            matches = orderedRecords(in: section)
        } else if searching {
            // Preserve the published order, but use live metadata for filters
            // and omit records whose searchable fields have changed.
            let records = replica.clips
            matches = (textMatches ?? []).compactMap { previous in
                guard let current = records[previous.id], !current.deleted,
                      current.content?.stamp == previous.content?.stamp,
                      current.title?.stamp == previous.title?.stamp,
                      sectionSearch?.contains(current, filter: nil, now: now) != false else { return nil }
                return current
            }
        } else if let textMatches {
            matches = textMatches
        } else {
            let search = currentTextSearch
            matches = library.visible.filter { sectionSearch?.contains($0, filter: nil, now: now) != false && search.matches($0) }
            textMatches = matches
        }
        let savedFilter = backgroundRule == nil ? selectedRule?.smartFilter : nil
        let cacheable = savedFilter.flatMap { $0.usesDomains && $0.period == .all ? $0 : nil }
        if domainRule != cacheable {
            domainRule = cacheable
            domainMatches.removeAll()
        }
        func scoped(_ rows: [Clip]) -> [Clip] {
            guard filter.active || savedFilter?.active == true else { return rows }
            return rows.filter { clip in
                guard filter.matches(clip, now: now) else { return false }
                if let cacheable { return matchesDomainRule(clip, rule: cacheable, now: now) }
                return savedFilter?.matches(clip, now: now) != false
            }
        }
        var result = scoped(matches)
        layoutAlternative = nil
        if result.isEmpty, textSearch, !searching, let alternate = currentTextSearch.alternate() {
            if alternateMatches == nil && !needsBackgroundSearch {
                alternateMatches = library.visible.filter { sectionSearch?.contains($0, filter: nil, now: now) != false && alternate.matches($0) }
            }
            if let alternateMatches {
                result = scoped(alternateMatches)
                if !result.isEmpty { layoutAlternative = alternate.query }
            }
        }
        // A late OCR hit or a history update can replace the entire result set
        // without any user input. Keep Return disabled until a card is chosen.
        if textSearch, !result.isEmpty, let searchSelection,
           searchSelection != (layoutAlternative == nil ? .literal : .converted) {
            self.searchSelection = .needsSelection
        }
        // A synced pin can only reorder cards in the filtered device history.
        if !textSearch, !result.isEmpty,
           section == "История" || (section.hasPrefix("device:") && !section.hasPrefix("device:@")),
           let ids = collectionCatalog.organization?.pinnedIDs, !ids.isEmpty {
            let pinIDs = Set(ids)
            var pinned = [UUID: Clip]()
            for card in result where pinIDs.contains(card.id) { pinned[card.id] = card }
            if !pinned.isEmpty {
                result = ids.compactMap { pinned[$0] } + result.filter { pinned[$0.id] == nil }
            }
        }
        cachedSearch = (section, self.query, filter, order, chronological, timeBucket, result)
        return result
    }
    var orderedHistory: [Clip] { orderedRecords(in: "История") }
    @discardableResult func moveCards(_ ids: [UUID], onto target: UUID) -> Bool {
        moveCards(ids, relativeTo: target, after: nil)
    }
    @discardableResult func moveCards(_ ids: [UUID], adjacentTo target: UUID, after: Bool) -> Bool {
        moveCards(ids, relativeTo: target, after: after)
    }
    private func moveCards(_ ids: [UUID], relativeTo target: UUID, after: Bool?) -> Bool {
        guard canReorderCards else { return false }
        if section == "История", isPinned(target) || ids.contains(where: isPinned) { return false }
        var pending = Set(ids)
        guard !pending.isEmpty, !pending.contains(target) else { return false }
        var moving: [UUID] = [], next: [UUID] = []
        var insertionIndex: Int?
        for clip in orderedRecords(in: section) {
            let id = clip.id
            if id == target {
                let insertAfter = after ?? !moving.isEmpty
                insertionIndex = next.count + (insertAfter ? 1 : 0)
            }
            if pending.remove(id) != nil { moving.append(id) }
            else { next.append(id) }
        }
        guard pending.isEmpty, let insertionIndex else { return false }
        next.insert(contentsOf: moving, at: insertionIndex)
        do {
            if section == "История" { try secrets.set(JSONEncoder().encode(next), account: "history-order"); historyOrder = next }
            else {
                var orders = sectionOrders; orders[collectionIdentity(section) ?? section] = next
                try secrets.set(JSONEncoder().encode(orders), account: "section-orders"); sectionOrders = orders
            }
            try setChronological(false, in: section)
            selected = moving.first; return true
        } catch { self.error = L10n.tr("Не удалось сохранить порядок: {0}", arguments: [String(describing: error.localizedDescription)]); return false }
    }
    func setChronological(_ enabled: Bool, in section: String) throws {
        var modes = chronologicalSections
        let key = collectionIdentity(section) ?? section
        if enabled { modes.insert(key) } else { modes.remove(key) }
        try secrets.set(JSONEncoder().encode(modes), account: "chronological-sections"); chronologicalSections = modes
    }
    func sortCardsByDate(in section: String) { do { try setChronological(true, in: section) } catch { self.error = error.localizedDescription } }
    func restoreManualOrder(in section: String) { do { try setChronological(false, in: section) } catch { self.error = error.localizedDescription } }
    func resetHistoryOrder() { sortCardsByDate(in: "История") }
    func clearSection(_ section: String) throws {
        guard let session else { return }
        if section == "История" { pruneHistory(all: true); return }
        guard !section.hasPrefix("device:") else { return }
        for clip in records(in: section) { try session.change(section == "Избранное" ? .favorite(false) : .collection(""), clipID: clip.id) }
    }
    func deleteCollection(_ name: String) throws {
        guard collections.contains(name) else { return }
        try clearSection(name)
        var candidate = collectionCatalog; try candidate.remove(collectionIdentity(name) ?? name, device: deviceID); try saveCatalog(candidate)
        if section == name { leaveMissingSection() }
    }
    func setDeviceHidden(_ id: String, hidden: Bool) throws {
        guard id != deviceID, !id.isEmpty, id.utf8.count <= 128 else { throw LentaError.message(L10n.tr("Этот Mac нельзя скрыть.")) }
        var next = hiddenDeviceIDs
        if hidden { next.insert(id) } else { next.remove(id) }
        guard next.count <= 1000 else { throw LentaError.message(L10n.tr("Слишком много скрытых устройств.")) }
        try secrets.set(JSONEncoder().encode(next),account:"hidden-devices"); hiddenDeviceIDs = next
        if hidden && section == Self.deviceSection(id) { leaveMissingSection() }
    }
    func saveDeviceName(_ input: String? = nil) throws {
        let name = (input ?? deviceName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { throw LentaError.message(L10n.tr("Укажите имя Mac: от 1 до 80 символов.")) }
        applyValidatedDeviceName(name)
    }
    private func applyValidatedDeviceName(_ name: String) {
        deviceName = name; UserDefaults.standard.set(name, forKey: "deviceName")
    }
    private var legacyCollections: [String] { library.collections.keys.sorted() }
    func collectionIdentity(_ name: String) -> String? {
        guard name != "История", name != "Избранное", !name.hasPrefix("device:") else { return nil }
        let names = collectionCatalog.resolvedNames(including: legacyCollections)
        return names.first(where: { $0.value == name })?.key ?? (names[name] != nil ? name : nil)
    }
    func collectionName(_ id: String) -> String { collectionCatalog.resolvedNames(including: legacyCollections)[id] ?? id }
    var collections: [String] {
        let legacy = legacyCollections
        let labels = collectionCatalog.resolvedNames(including: legacy)
        let names = collectionCatalog.names(including: legacy).map { labels[$0] ?? $0 }
        return orderCollectionsByName ? names.sorted { $0.localizedStandardCompare($1) == .orderedAscending } : names
    }
    func collectionColor(_ name: String) -> Color { CollectionColor.color(collectionCatalog.resolvedColors(including: legacyCollections)[collectionIdentity(name) ?? name] ?? 0) }
    func renameCollection(_ old: String, to input: String) throws {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = collectionIdentity(old), !name.isEmpty, name.utf8.count <= 512,
              !["История", "Избранное"].contains(name), !name.hasPrefix("device:") else { throw LentaError.message(L10n.tr("Укажите другое название коллекции.")) }
        guard (!collections.contains(name) || name == old) && !smartCollections.contains(where: { $0.name == name }) else { throw LentaError.message(L10n.tr("Коллекция с таким названием уже существует.")) }
        var candidate = collectionCatalog
        for oldID in legacyCollections where !candidate.isRemoved(oldID) { try candidate.create(oldID, device: deviceID) }
        try candidate.rename(id, to: name, device: deviceID); try saveCatalog(candidate)
        if section == old { section = collectionName(id) }
    }
    private func saveCatalog(_ value: CollectionCatalog, requirePersistence: Bool = false) throws {
        let changed = value != collectionCatalog
        guard changed || requirePersistence else { return }
        try secrets.set(JSONEncoder().encode(value), account:"collections")
        if changed {
            collectionCatalog = value; cachedSearch = nil
        }
    }
    func createCollection(_ input: String, select: Bool = true) throws {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !["История", "Избранное"].contains(name), !name.hasPrefix("device:") else { throw LentaError.message(L10n.tr("Выберите другое название коллекции.")) }
        guard !smartCollections.contains(where: { $0.name == name }) else {
            throw LentaError.message(L10n.tr("Коллекция с таким названием уже существует."))
        }
        if let id = collectionIdentity(name) {
            guard collectionName(id) == name else { throw LentaError.message(L10n.tr("Это прежнее имя коллекции «{0}». Выберите другое название.", arguments: [String(describing: collectionName(id))])) }
            if select { openSection(collectionName(id)) }; return
        }
        var candidate = collectionCatalog
        for old in legacyCollections where !candidate.isRemoved(old) { try candidate.create(old, device: deviceID) }
        try candidate.create(name, device: deviceID); try saveCatalog(candidate)
        if select { openSection(collectionName(name)) }
    }
    func moveCollection(_ name: String, onto target: String) -> Bool {
        let names = collections
        return moveCollection(name, adjacentTo: target, after: (names.firstIndex(of: name) ?? 0) < (names.firstIndex(of: target) ?? 0))
    }
    func moveCollection(_ name: String, adjacentTo target: String, after: Bool) -> Bool {
        do {
            var candidate = collectionCatalog
            for old in legacyCollections where !candidate.isRemoved(old) { try candidate.create(old, device: deviceID) }
            guard candidate.place(
                collectionIdentity(name) ?? name,
                adjacentTo: collectionIdentity(target) ?? target,
                after: after,
                device: deviceID,
                including: legacyCollections,
                displayed: collections.map { collectionIdentity($0) ?? $0 }
            ) else { return false }
            // Switching out of alphabetical mode requires a persisted manual order.
            try saveCatalog(candidate, requirePersistence: orderCollectionsByName)
            orderCollectionsByName = false
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    var favoriteCount: Int { library.favorites.count }

    func refreshTimedSearch() {
        guard hasTimeFilter else { return }
        if backgroundRule != nil { refreshTextSearch(historyChanged: true) }
        cachedSearch = nil
        // Expiration can remove an unselected row without changing focus or marks.
        if !searching { objectWillChange.send() }
        reconcileSearchSelection()
    }

    func start() {
        guard capturePhase != .running, acceptingEdits else { return }
        observeActivations()
        _ = resumeIfNeeded()
        spotlightIndex.start()
        requestPruneHistory()
        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshTimedSearch()
                await self?.pruneHistoryAsync()
                if let self, self.textIndex.needsRetry { self.textIndex.schedule(self.library.visible) }
                if let self, self.spotlightCanRetry { self.retrySpotlight() }
            }
        }
        maintenanceTimer?.tolerance = 10
        mouse.start()
        updates.start()
        capturePhase = .running
        updateCaptureTimer()
        wakeAndClockObservation = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemClockDidChange))
            .sink { [weak self] notice in
                let woke = notice.name == NSWorkspace.didWakeNotification
                Task { @MainActor in
                    guard let self else { return }
                    if !self.resumeIfNeeded() { self.updateCaptureTimer(rescheduleTimedPause: true) }
                    if woke && self.canUseGoogleDrive { await self.synchronize() }
                }
            }
        watchPreferences()
        scheduleSync(after: 20)
    }

    private func watchPreferences() {
        func changes<T>(_ values: Published<T>.Publisher) -> AnyPublisher<Void, Never> {
            values.dropFirst().map { _ in () }.eraseToAnyPublisher()
        }
        let streams = [
            changes($interfaceLanguage), changes($panelPercent), changes($sidebarWidth), changes($sidebarCollapsed),
            changes($hotCorner), changes($cornerDelay), changes($cornerOption), changes($excludedApps),
            changes($keepDuplicates), changes($orderCollectionsByName), changes(shortcuts.$custom), changes(updates.$automaticallyChecks),
            changes(mouse.$smooth), changes(mouse.$reverse), changes(mouse.$response), changes(mouse.$speed),
            changes(mouse.$minimumStep), changes(mouse.$acceleratesSeries), changes(mouse.$excludedApps),
            $collectionCatalog.map(\.theme).removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        ]
        settingsObservation = Publishers.MergeMany(streams)
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.sharesSettings, self.canUseGoogleDrive else { return }
                self.preferencesChanged = true
                if !self.syncing { self.scheduleSync(after: 0.5) }
            }
    }

    private func updateSyncTimer() {
        guard capturePhase == .running else { return }
        if !canUseGoogleDrive || temporaryStorage {
            syncTimer?.invalidate(); syncTimer = nil
        } else if !hasScheduledSync {
            scheduleSync(after: 20)
        }
    }

    private func scheduleSync(after delay: TimeInterval) {
        syncTimer?.invalidate(); syncTimer = nil
        guard capturePhase == .running, canUseGoogleDrive, !temporaryStorage else { return }
        syncDelay = delay
        syncTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.capturePhase == .running else { return }
                self.scheduleSync(after: 20)
                if self.canUseGoogleDrive { await self.synchronize(automaticPoll: true, previousDelay: delay) }
            }
        }
        syncTimer?.tolerance = min(10, delay * 0.1)
    }

    func pauseFor(minutes: Int, now: Date = Date()) {
        guard minutes > 0, minutes <= 1440, fatalError == nil else { return }
        pauseRecording(until: now.addingTimeInterval(Double(minutes) * 60))
    }
    func pauseRecording(until deadline: Date?) {
        guard fatalError == nil else { return }
        pauseUntil = deadline; paused = true
        recordingDefaults.set(deadline, forKey: "pauseUntil")
        recordingDefaults.set(false, forKey: "recordingEnabled")
        lastChange = pasteboard.changeCount
    }
    @discardableResult func resumeIfNeeded(now: Date = Date()) -> Bool {
        guard let deadline = pauseUntil, now >= deadline, fatalError == nil else { return false }
        pauseUntil = nil; paused = false
        recordingDefaults.removeObject(forKey: "pauseUntil")
        recordingDefaults.set(true, forKey: "recordingEnabled")
        // Content copied during the pause must never be imported at its end.
        lastChange = pasteboard.changeCount; return true
    }
    func toggleRecording() {
        pauseUntil = nil; recordingDefaults.removeObject(forKey: "pauseUntil")
        if session == nil {
            guard loadStorage(interactive: true) else { error = fatalError; return }
            // The user explicitly asked to begin recording after recovery.
            paused = true
        }
        paused.toggle()
        lastChange = pasteboard.changeCount
        recordingDefaults.set(!paused, forKey: "recordingEnabled")
    }

    private func canonicalChange(_ change: Change) throws -> Change {
        guard case .collection(let name) = change, !name.isEmpty else { return change }
        var id = collectionIdentity(name)
        if id == nil || collectionCatalog.isRemoved(id ?? name) { try createCollection(name,select:false); id = collectionIdentity(name) }
        return .collection(id ?? name)
    }
    @discardableResult func change(_ change: Change, clip: UUID) -> Bool {
        guard fatalError == nil, let session else { return false }
        do {
            let change = try canonicalChange(change)
            try session.change(change, clipID: clip)
            return true
        }
        catch { self.error = L10n.tr("Не удалось сохранить запись: {0}", arguments: [String(describing: error.localizedDescription)]); paused = true; return false }
    }

    private static let ignoredCaptureTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType", "org.lenta.internal", "com.apple.is-remote-clipboard"
    ]

    // A provider can add the remote marker while fulfilling a promised type
    // without advancing changeCount. Check once before requesting data and
    // again after the read, before any part enters the journal or startup queue.
    private func isRecordablePasteboard() -> Bool {
        if pasteboard.types?.contains(where: { Self.ignoredCaptureTypes.contains($0.rawValue) }) == true {
            return false
        }
        return !(pasteboard.pasteboardItems ?? []).contains { item in
            item.types.contains { Self.ignoredCaptureTypes.contains($0.rawValue) }
        }
    }

    private func canFinishCapture(_ valid: () -> Bool) -> Bool {
        // Avoid inspecting a replacement copy, and reject changes during the type check.
        valid() && refreshClipboardAccess() && isRecordablePasteboard() && valid()
    }

    /// macOS manages permission for background reading separately from app control.
    /// Do not request or retry a read once the user has explicitly denied it.
    @discardableResult func refreshClipboardAccess() -> Bool {
        let denied = !readClipboardAllowed()
        if clipboardAccessDenied != denied { clipboardAccessDenied = denied }
        return !denied
    }

    private func readCapture(sourceApplication: NSRunningApplication?, polling: Bool = false) -> (() -> Bool)? {
        let pb = pasteboard
        let count = pb.changeCount
        // Idle ticks still sample foreground identity and the version. Read
        // the live permission before any changed clipboard may be inspected.
        let canRead = (!polling || count != lastChange) && refreshClipboardAccess()
        // Cancel a manual queue even when recording is paused or the new copy is private.
        // Observe only the version here, before any access to clipboard types or data.
        if sequenceSelectionID != nil, count != selectionPasteboardVersion { restartPasteSequence() }
        if resumeIfNeeded() { return nil }
        let sourceID = sourceApplication?.bundleIdentifier
        guard captureSource.shouldCapture(changeCount: count, lastChange: &lastChange,
                                          foreground: sourceID, excludedApps: excludedApps),
              canRead, !paused, fatalError == nil, sourceID != Bundle.main.bundleIdentifier else { return nil }
        let generation = captureGeneration
        let readingDuringStartup = session == nil && capturePhase == .startup
        guard isRecordablePasteboard() else { return nil }
        let exclusions = excludedApps
        let checkSource = !exclusions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // A lazy provider may replace even an unrestricted pasteboard while we
        // check its privacy markers or request data. Reject that whole read.
        return { [self, session] in
            pb.changeCount == count && !Task.isCancelled && !paused && fatalError == nil &&
                generation == captureGeneration && excludedApps == exclusions &&
                (self.session === session || (readingDuringStartup && self.session === initialSession)) &&
                (!checkSource || captureSource.isStable(foreground: sourceID))
        }
    }

    private func reportCapture(_ capture: RichClipboard.Capture, notices: [String]) {
        guard capture.skippedCount > 0 else { return }
        let total = L10n.tr("Всего пропущено элементов буфера: {0}.", arguments: [String(capture.skippedCount)])
        error = ([total] + notices).joined(separator: "\n")
    }

    func capture(sourceApplication: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) {
        let sourceApp = sourceApplication
        guard let valid = readCapture(sourceApplication: sourceApp), valid() else { return }
        var notices: [String] = []
        let capture = RichClipboard.read(pasteboard) { notices.append($0) }
        guard canFinishCapture(valid),
              !skipClipboardSecrets || !ClipboardSecretFilter.shouldSkip(capture.items) else { return }
        reportCapture(capture, notices: notices)
        let mixed = capture.items.contains { !($0.text ?? "").isEmpty } && capture.items.contains(where: \.hasImage)
        if mixed {
            saveCapture(capture.items, source: sourceApp, unresolvedImages: capture.unresolvedImages)
        } else {
            for item in capture.items { saveCapture([item], source: sourceApp, unresolvedImages: capture.unresolvedImages) }
        }
    }
    // Browsers may supply the address as plain text, a URL, or a title with a
    // separate URL. Preserve both original representations for paste.
    nonisolated static func captureKind(_ first: ClipItem, text: String) -> ClipKind {
        if first.representations["com.adobe.pdf"] != nil { return .files }
        if first.hasImage && (first.text ?? "").isEmpty { return .image }
        func webLink(_ input: String) -> Bool {
            let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.prefix(8).lowercased().hasPrefix("http"),
                  let url = URL(string: value), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", url.host?.isEmpty == false,
                  value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return false }
            return true
        }
        if webLink(text) { return .link }
        if let data = first.representations["public.url"], data.count <= OperationCodec.maximumTextBytes,
           let address = String(data: data, encoding: .utf8), webLink(address) { return .link }
        if text.contains("\n") && ["func ", "import ", "const ", "def ", "SELECT ", "#!/"].contains(where: text.contains) { return .code }
        return .text
    }

    private func saveCapture(_ items: [ClipItem], source: NSRunningApplication?, unresolvedImages: Int) {
        guard let first = items.first else { return }
        let plain = items.compactMap(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        let text = plain.isEmpty ? (first.fileName ?? (first.hasImage ? L10n.tr("Изображение") : "PDF")) : plain
        guard items.reduce(0, { $0 + $1.byteCount }) <= OperationCodec.maximumRepresentationBytes,
              text.utf8.count <= OperationCodec.maximumTextBytes else {
            self.error = L10n.tr("Запись слишком большая: изображения и PDF — до 100 МБ, текст — до 2 МБ."); return
        }
        var digest = SHA256()
        for (index, item) in items.enumerated() {
            if items.count > 1 { digest.update(data: Data("item:\(index)".utf8)) }
            for key in item.representations.keys.sorted() { digest.update(data: Data(key.utf8)); digest.update(data: item.representations[key]!) }
            if let rich = item.rtfd { digest.update(data: Data("rtfd".utf8)); digest.update(data: rich) }
        }
        let fingerprint = digest.finalize().map { String(format: "%02x", $0) }.joined()
        if !keepDuplicates, let existing = session?.duplicate(fingerprint: fingerprint) {
            if change(.touch(Date()), clip: existing.id) { observedExternalCopy(existing.id) }
            return
        }
        let kind = Self.captureKind(first, text: text)
        let clip = ClipContent(kind: kind, text: text, source: source?.localizedName ?? L10n.tr("Приложение"),
            deviceName: deviceName, fingerprint: fingerprint, representations: first.representations, sourceBundleID: source?.bundleIdentifier,
            additionalItems: items.count > 1 ? Array(items.dropFirst()) : nil, rtfd: first.rtfd, fileName: first.fileName,
            unresolvedImages: unresolvedImages > 0 ? unresolvedImages : nil)
        let id = UUID()
        if change(.insert(clip), clip: id) { observedExternalCopy(id) }
    }

    func captureAsync(sourceApplication: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
                      polling: Bool = false) async {
        guard acceptingEdits, !captureInProgress, !archiveBusy, session != nil || capturePhase == .startup else { return }
        captureInProgress = true; defer { captureInProgress = false }
        let sourceApp = sourceApplication
        var notices: [String] = []
        let copiedAt = Date()
        guard let valid = readCapture(sourceApplication: sourceApp, polling: polling),
              let capture = await RichClipboard.readAsync(pasteboard, isCurrent: valid, skipped: { notices.append($0) }),
              valid() else { return }
        if skipClipboardSecrets {
            // Keep short copies on the existing path. Scan large text off the
            // main actor and recheck the clipboard version before enqueueing.
            let textBytes = capture.items.reduce(0) { total, item in
                let plain = item.text?.utf8.count ?? item.representations["public.utf8-plain-text"]?.count ?? 0
                return total + plain + (item.representations["public.url"]?.count ?? 0)
            }
            if textBytes > 16_384 {
                let skip = await Task.detached(priority: .userInitiated) { [items = capture.items] in
                    ClipboardSecretFilter.shouldSkip(items)
                }.value
                if skip { return }
            } else if ClipboardSecretFilter.shouldSkip(capture.items) { return }
        }
        guard canFinishCapture(valid) else { return }
        let cost = capture.items.reduce(0) { $0 + $1.byteCount + ($1.text?.utf8.count ?? 0) }
        let copy = PendingCopy(capture: capture, source: sourceApp, notices: notices, copiedAt: copiedAt, cost: cost)
        guard let session else {
            if capturePhase == .startup { bufferCopy(copy) }
            return
        }
        let generation = captureGeneration
        await startupWriter?.value
        guard self.session === session, generation == captureGeneration else { return }
        await persistCopy(copy)
    }

    private func persistCopy(_ copy: PendingCopy) async {
        let capture = copy.capture, sourceApp = copy.source
        reportCapture(capture, notices: copy.notices)
        // A later copy may arrive while these already-read items are being
        // saved. Recheck recording permission, not the live pasteboard.
        let canSave = { [self, session, excludedApps, captureGeneration] in
            self.captureGeneration == captureGeneration && self.session === session && !Task.isCancelled && !paused &&
                fatalError == nil && self.excludedApps == excludedApps
        }
        let mixed = capture.items.contains { !($0.text ?? "").isEmpty } && capture.items.contains(where: \.hasImage)
        if mixed {
            await saveCaptureAsync(capture.items, source: sourceApp, unresolvedImages: capture.unresolvedImages, copiedAt: copy.copiedAt, canSave: canSave)
        } else {
            for (index, item) in capture.items.enumerated() {
                guard canSave() else { break }
                // Equal dates sort by random UUID. Keep the existing last-item-first order.
                let date = copy.copiedAt.addingTimeInterval(Double(index) / 1_000_000)
                await saveCaptureAsync([item], source: sourceApp, unresolvedImages: capture.unresolvedImages,
                                       copiedAt: date, canSave: canSave)
            }
        }
    }
    private func saveCaptureAsync(_ items: [ClipItem], source: NSRunningApplication?, unresolvedImages: Int, copiedAt: Date, canSave: () -> Bool) async {
        guard let first = items.first else { return }
        let plain = items.compactMap(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        let text = plain.isEmpty ? (first.fileName ?? (first.hasImage ? L10n.tr("Изображение") : "PDF")) : plain
        guard items.reduce(0, { $0 + $1.byteCount }) <= OperationCodec.maximumRepresentationBytes,
              text.utf8.count <= OperationCodec.maximumTextBytes else {
            self.error = L10n.tr("Запись слишком большая: изображения и PDF — до 100 МБ, текст — до 2 МБ."); return
        }
        let fingerprint = await Task.detached(priority: .userInitiated) {
        var digest = SHA256()
        for (index, item) in items.enumerated() {
            if items.count > 1 { digest.update(data: Data("item:\(index)".utf8)) }
            for key in item.representations.keys.sorted() { digest.update(data: Data(key.utf8)); digest.update(data: item.representations[key]!) }
            if let rich = item.rtfd { digest.update(data: Data("rtfd".utf8)); digest.update(data: rich) }
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
        guard canSave() else { return }
        if !keepDuplicates, let existing = session?.duplicate(fingerprint: fingerprint) {
            if await changeAsync(.touch(copiedAt), clip: existing.id) { observedExternalCopy(existing.id) }
            return
        }
        let kind = Self.captureKind(first, text: text)
        let clip = ClipContent(kind: kind, text: text, source: source?.localizedName ?? L10n.tr("Приложение"),
            deviceName: deviceName, copiedAt: copiedAt, fingerprint: fingerprint, representations: first.representations, sourceBundleID: source?.bundleIdentifier,
            additionalItems: items.count > 1 ? Array(items.dropFirst()) : nil, rtfd: first.rtfd, fileName: first.fileName,
            unresolvedImages: unresolvedImages > 0 ? unresolvedImages : nil)
        let id = UUID()
        if await changeAsync(.insert(clip), clip: id) { observedExternalCopy(id) }
    }

    @discardableResult func copy(_ clip: Clip, plain: Bool = false, background: Bool = false) -> Bool { copyRecords([clip], plain: plain, background: background) }
    @discardableResult func copyMarked(plain: Bool = false, background: Bool = false) -> Bool { copyRecords(markedClips, plain: plain, background: background) }
    @discardableResult func copyRecords(_ clips: [Clip], plain: Bool = false, background: Bool = false, separator: String = "\n\n") -> Bool {
        writeRecords(clips, plain: plain, background: background, separator: separator) != nil
    }

    /// Return the change count owned by this write, before focus or history can change.
    func writeRecords(_ clips: [Clip], plain: Bool, background: Bool, separator: String,
                      expectedChangeCount: Int? = nil) -> Int? {
        let items: [NSPasteboardItem]
        do { items = try ClipboardTransfer.pasteboardItems(clips, plain: plain, separator: separator) }
        catch { self.error = error.localizedDescription; return nil }
        let pb = pasteboard
        items.first?.setString("1", forType: NSPasteboard.PasteboardType("org.lenta.internal"))
        if clips.count == 1, clips.first?.content?.value.fingerprint == CardTextTools.transientFingerprint {
            items.first?.setString("1", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        }
        let currentVersion = pb.changeCount
        if let expectedChangeCount, currentVersion != expectedChangeCount {
            status = L10n.tr("Буфер изменился до вставки. Повторите команду.")
            return nil
        }
        // A manual copy can overtake the capture timer. Do not mask an intervening
        // external change by adopting the version of our own new write.
        if sequenceSelectionID != nil, currentVersion != selectionPasteboardVersion {
            restartPasteSequence()
        }
        pb.clearContents()
        guard pb.writeObjects(items) else { error = L10n.tr("Не удалось записать содержимое в буфер обмена."); return nil }
        let writtenChange = pb.changeCount
        guard pb.types?.contains(.init("org.lenta.internal")) == true, pb.changeCount == writtenChange else {
            status = L10n.tr("Буфер изменился до вставки. Повторите команду.")
            return nil
        }
        lastChange = writtenChange
        if sequenceSelectionID != nil { selectionPasteboardVersion = writtenChange }
        let now = Date()
        for (index, clip) in clips.enumerated() {
            let touch = Change.touch(now.addingTimeInterval(-Double(index) * 0.001))
            if background { requestChange(touch, clip: clip.id) } else { change(touch, clip: clip.id) }
        }
        return writtenChange
    }

    private func resetHistoryProgress() {
        historyUploadState = .idle
        lastSyncedAt = nil
        syncSummary = L10n.tr("Ожидаем обмена")
    }

    func recordHistoryProgress(_ report: SyncReport, protectedControls: ProtectedCloudSync.ViewState?) {
        let awaitingPeer = protectedControls?.trusted.isEmpty == true
        if let settingsSyncError {
            syncFailed = true
            syncSummary = L10n.tr("Не удалось синхронизировать настройки.")
            status = settingsSyncError
        } else if awaitingPeer || report.pending > 0 {
            historyUploadState = awaitingPeer ? .awaitingPeer(report.pending) : .pending(report.pending)
            if let pendingSummary {
                syncSummary = pendingSummary
                status = awaitingPeer ? "Google Drive · " + pendingSummary
                    : L10n.tr("Google Drive · ожидают отправки: {0}", arguments: [String(report.pending)])
            }
        } else {
            historyUploadState = .idle
            let now = Date()
            lastSyncedAt = now
            if protectedControls != nil {
                status = L10n.tr("Защищённая синхронизация")
                syncSummary = L10n.tr("Google Drive · получено {0}, отправлено {1}",
                                      arguments: [String(report.downloaded), String(report.uploaded)])
            } else {
                let time = now.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.locale))
                status = L10n.tr("Google Drive · получено {0}, отправлено {1} · {2}",
                                 arguments: [String(report.downloaded), String(report.uploaded), time])
                syncSummary = "↓ \(report.downloaded)  ↑ \(report.uploaded) · \(time)"
            }
        }
    }

    /// Renew authorization in place: never disconnect, migrate storage or clear the
    /// local journal. Folder recovery grants access to the existing folder only.
    func reconnectGoogleDrive() async throws {
        guard auth.connected, !temporaryStorage, !syncing, !archiveBusy, !settingsCloudBusy, !changingDriveLocation,
              !onboardingDriveFolder, !auth.signingIn, !reconnectingGoogleDrive else {
            throw LentaError.message(L10n.tr("Дождитесь завершения другой операции с хранилищем."))
        }
        let scope = googleRecoveryRequired
        resetHistoryProgress()
        reconnectingGoogleDrive = true
        defer { reconnectingGoogleDrive = false }
        if scope != .folder { try await auth.signIn() }
        if let folderID = driveLocation.folderID, auth.folderRecoveryRequired || !auth.hasFolderAccess {
            _ = try await auth.chooseFolder(expectedID: folderID)
            // Validate access without changing or copying the selected storage.
            _ = try await GoogleDriveProvider(auth: auth, location: driveLocation).describeSelectedFolder()
        }
        reconnectingGoogleDrive = false
        await synchronize()
    }

    func disconnectGoogleDrive() throws {
        guard !syncing, !archiveBusy, !settingsCloudBusy, !changingDriveLocation,
              !reconnectingGoogleDrive, !auth.signingIn else {
            throw LentaError.message(L10n.tr("Дождитесь завершения другой операции с хранилищем."))
        }
        // OAuth disconnects locally before it attempts to remove the saved grants.
        defer {
            if !auth.connected {
                updateSyncTimer()
                if showingSyncError { error = nil }
                status = L10n.tr("Локально · синхронизация отключена")
                resetHistoryProgress()
                syncFailed = false
                deviceTrustNotice = nil
                settingsSyncError = nil
                sharedFolderNeedsConsent = false
                pairingReview = nil
                journalWarning = nil
                protectedSyncState = nil
            }
        }
        do { try auth.disconnect() }
        catch {
            guard !auth.connected else { throw error }
            throw LentaError.message(L10n.tr("Синхронизация остановлена. Не удалось полностью удалить данные входа в Google Drive. Проверьте подключение после перезапуска приложения."))
        }
    }

    private func recordGoogleRecoveryState() {
        guard let scope = googleRecoveryRequired else { return }
        let summary = scope == .account ? L10n.tr("Требуется повторный вход") : L10n.tr("Требуется доступ к папке")
        status = "Google Drive · " + summary
        syncSummary = summary
        syncFailed = true
    }

    func saveSettingsBackupIfNeeded(to destination: any SettingsBackupTransport, force: Bool, cipher: (any EnvelopeCipher)? = nil, clock: () -> Date = Date.init) async {
        let now = clock()
        guard force || (automaticSettingsBackups && now.timeIntervalSince(lastSettingsBackup ?? .distantPast) >= 86400
                        && now.timeIntervalSince(lastBackupAttempt) >= 3600) else { return }
        lastBackupAttempt = now
        do {
            let prefix = "lenta-settings-v2-" + CloudVault.identity(Data(deviceID.utf8)) + "-"
            let name = prefix + String(Int(now.timeIntervalSince1970 * 1000)) + ".json"
            guard let historyKeys else { throw HistoryError.invalidOperation }
            let cipher = try cipher ?? Vault(rawKey: historyKeys.cloudSeed)
            let bytes = try CloudSettingsBackup.seal(SettingsSnapshot(model: self), name: name, cipher: cipher)
            let outcome = try await destination.saveSettingsBackup(name: name, bytes: bytes,
                                                                   devicePrefix: prefix, deviceName: deviceName)
            lastSettingsBackup = clock()
            UserDefaults.standard.set(lastSettingsBackup, forKey: "settings.backup.last")
            backupStatus = L10n.tr("Резервная копия настроек сохранена на Google Drive.")
            if outcome == .savedWithCleanupWarning {
                backupStatus += " " + L10n.tr("Не удалось завершить очистку старых копий.")
                recordGoogleRecoveryState()
            }
        } catch {
            backupStatus = L10n.tr("Не удалось сохранить копию настроек: ") + error.localizedDescription
            recordGoogleRecoveryState()
        }
    }

    private func verifyFolderTrust() async throws {
        if let drive = provider as? GoogleDriveProvider, let folder = drive.location.folderID {
            _ = try await drive.describeSelectedFolder()
            let approved = try secrets.get("trusted-drive-folder")
            sharedFolderNeedsConsent = drive.sharedFolder && approved != Data(folder.utf8)
            if sharedFolderNeedsConsent {
                pairingReview = nil
                let warning = L10n.tr("Общая папка. Другие участники могут получить доступ к истории.")
                deviceTrustNotice = warning
                throw LentaError.message(warning)
            }
            if !drive.sharedFolder, approved != nil { try secrets.remove("trusted-drive-folder") }
        }
    }

    private func prepareCloud(for automatic: any AutomaticSyncProvider, allowPublishing: Bool = true) async throws -> CloudVault {
        guard let cloudSeed = historyKeys?.cloudSeed else { throw HistoryError.invalidOperation }
        try await verifyFolderTrust()
        let pairing: P256.KeyAgreement.PrivateKey
        if let data = try secrets.get("device-pairing-key") {
            pairing = try P256.KeyAgreement.PrivateKey(rawRepresentation: data)
        } else {
            pairing = P256.KeyAgreement.PrivateKey()
            try secrets.set(pairing.rawRepresentation, account: "device-pairing-key")
        }
        if let drive = automatic as? GoogleDriveProvider {
            guard let account = auth.revisionScope, drive.location.folderID == driveLocation.folderID else {
                throw HistoryError.invalidOperation
            }
            let (review, vault) = try await PairingReview.prepare(account: account, folder: drive.location.folderID,
                pairing: pairing, cloudSeed: cloudSeed, store: secrets, provider: drive, allowPublishing: allowPublishing)
            guard auth.revisionScope == review.account, driveLocation.folderID == review.folder,
                  canUseGoogleDrive else { throw CancellationError() }
            if allowPublishing {
                pairingReview = review
                deviceTrustNotice = review.pending.isEmpty ? nil : L10n.tr("Подтвердите обмен ключами на обоих Mac.")
            }
            return vault
        }
        if allowPublishing { pairingReview = nil }
        return try await CloudVault.prepare(localKey: cloudSeed, pairingKey: pairing, provider: automatic,
                                            allowPublishing: allowPublishing)
    }

    private func protectedTrust(for drive: GoogleDriveProvider) throws -> CloudTrustV2 {
        guard let account = auth.revisionScope, drive.location == driveLocation, !temporaryStorage
        else { throw HistoryError.invalidOperation }
        return try CloudTrustV2(account: account, folder: driveLocation.folderID, store: secrets)
    }

    private func protectedConnection(drive: GoogleDriveProvider, trust: CloudTrustV2,
                                     permitted: @escaping @MainActor (AppModel) -> Bool = { _ in true }) throws -> ProtectedCloudSync {
        let accountGeneration = auth.generation
        let location = driveLocation
        return try ProtectedCloudSync(drive: drive, trust: trust, gate: auth.publicationGate(), store: secrets) {
            [weak self, weak drive] in
            guard let self, let drive, let current = self.provider as? GoogleDriveProvider else { return false }
            return self.auth.generation == accountGeneration && self.driveLocation == location &&
                current === drive && self.canUseGoogleDrive && !self.temporaryStorage && permitted(self)
        }
    }

    private func configuredProtectedConnection() throws -> ProtectedCloudSync? {
        guard let drive = provider as? GoogleDriveProvider else { return nil }
        let trust = try protectedTrust(for: drive)
        guard try !ProtectedCloudSync.activationPending(trust: trust, store: secrets) else {
            throw CloudTrustV2.Failure.pending
        }
        guard try trust.currentStatus() != nil else { return nil }
        return try protectedConnection(drive: drive, trust: trust)
    }

    func activateProtectedSync(group: UUID) async {
        await changeProtectedSync(initialGroup: group) { _ in }
    }

    func joinProtectedSync(group: UUID) async -> Bool {
        await changeProtectedSync(initialGroup: group, joining: true) { _ in }
    }

    func proveProtectedPairing(_ peer: ProtectedCloudSync.Peer) async {
        await changeProtectedSync { connection in try await connection.prove(to: peer) }
    }

    func approveProtectedPeer(_ peer: ProtectedCloudSync.Peer) async {
        await changeProtectedSync { connection in try await connection.approve(peer) }
    }

    func revokeProtectedPeer(_ device: CloudTrustV2.Device) async {
        await changeProtectedSync { connection in try await connection.remove(device) }
    }

    @discardableResult private func changeProtectedSync(initialGroup: UUID? = nil, joining: Bool = false,
                                     _ change: (ProtectedCloudSync) async throws -> Void) async -> Bool {
        guard canUseGoogleDrive, !syncing, !changingDriveLocation, !archiveBusy, !settingsCloudBusy,
              !temporaryStorage, let drive = provider as? GoogleDriveProvider else { return false }
        syncing = true
        resetHistoryProgress()
        defer { syncing = false; scheduleSync(after: 20) }
        do {
            try await auth.ensureAccountBinding()
            let route = try await GoogleDriveProvider(auth: auth).routing()
            guard route.folderID == driveLocation.folderID, (provider as? GoogleDriveProvider) === drive else {
                throw HistoryError.invalidOperation
            }
            try await verifyFolderTrust()
            let trust = try protectedTrust(for: drive)
            let pending = try ProtectedCloudSync.activationPending(trust: trust, store: secrets)
            if joining, let group = initialGroup, !pending {
                let generation = auth.generation
                let location = driveLocation
                let enabled: @MainActor () -> Bool = { [weak self] in
                    guard let self else { return false }
                    return self.auth.generation == generation && self.driveLocation == location &&
                        (self.provider as? GoogleDriveProvider) === drive && self.canUseGoogleDrive && !self.temporaryStorage
                }
                let found = try await ProtectedDriveTransport.hasAdvertisement(group: group, drive: drive, isEnabled: enabled)
                try Task.checkCancellation()
                guard enabled() else { throw CancellationError() }
                guard found else {
                    throw LentaError.message(L10n.tr("Группа не найдена. Проверьте код, аккаунт и папку Google Drive. На другом Mac дождитесь завершения синхронизации."))
                }
            }
            if initialGroup != nil || pending {
                guard let session else { throw HistoryError.invalidOperation }
                try ProtectedCloudSync.activate(trust: trust, gate: auth.publicationGate(), store: secrets,
                    group: initialGroup, device: deviceID, clock: session.replica.clock,
                    preferences: SharedPreferences(model: self))
            }
            let connection = try protectedConnection(drive: drive, trust: trust)
            try await change(connection)
            protectedSyncState = try await connection.synchronizeControls()
            pairingReview = nil
            deviceTrustNotice = nil
            status = L10n.tr("Защищённая синхронизация")
            syncFailed = false
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            syncFailed = true
            self.error = error.localizedDescription
            recordGoogleRecoveryState()
            return false
        }
    }

    struct PairingReview: Equatable {
        let account: String
        let folder: String?
        let ownID: String
        var pending: [String] = []

        private var storageName: String {
            if let folder {
                // Preserve approvals already granted in user-selected folders.
                return "approved-peers-" + CloudVault.identity(Data("\(account)/\(folder)/\(ownID)".utf8))
            }
            // Separate namespace even if a real folder ID happens to be "appData".
            // The old known-pairings list was a notification cache, never consent.
            return "approved-appdata-peers-" + CloudVault.identity(Data("\(account)/appData/\(ownID)".utf8))
        }

        @MainActor static func prepare(account: String, folder: String?, pairing: P256.KeyAgreement.PrivateKey,
                                       cloudSeed: Data, store: any SecretStore, provider: any AutomaticSyncProvider,
                                       allowPublishing: Bool = true)
            async throws -> (PairingReview, CloudVault) {
            if let drive = provider as? GoogleDriveProvider, drive.location.folderID != folder {
                throw HistoryError.invalidOperation
            }
            var review = PairingReview(account: account, folder: folder,
                                       ownID: CloudVault.identity(pairing.publicKey.rawRepresentation))
            let approved = try review.approvals(in: store)
            let vault = try await CloudVault.prepare(localKey: cloudSeed, pairingKey: pairing,
                                                     provider: provider, approvedPeers: approved,
                                                     allowPublishing: allowPublishing)
            review.pending = vault.pendingPeers.sorted()
            return (review, vault)
        }

        @MainActor func approvals(in store: any SecretStore) throws -> Set<String> {
            try store.get(storageName).map { try JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
        }

        @MainActor func approve(_ id: String, in store: any SecretStore) throws {
            guard pending.contains(id) else { throw HistoryError.invalidOperation }
            var peers = try approvals(in: store)
            peers.insert(id)
            try store.set(JSONEncoder().encode(peers), account: storageName)
        }

        static func code(_ id: String) -> String {
            stride(from: 0, to: 24, by: 4).map { String(id.dropFirst($0).prefix(4)) }.joined(separator: " ").uppercased()
        }
    }

    func approvePeer(_ id: String, review: PairingReview) async {
        guard pairingReview == review, auth.revisionScope == review.account, driveLocation.folderID == review.folder,
              !sharedFolderNeedsConsent, canUseGoogleDrive, !syncing, !changingDriveLocation,
              !archiveBusy, !settingsCloudBusy, !temporaryStorage else { return }
        do {
            try review.approve(id, in: secrets)
            await synchronize()
        } catch { self.error = error.localizedDescription }
    }

    func approveSharedFolder() async {
        guard sharedFolderNeedsConsent, let folder = driveLocation.folderID, !syncing, !changingDriveLocation else { return }
        do {
            try secrets.set(Data(folder.utf8), account: "trusted-drive-folder")
            sharedFolderNeedsConsent = false
            deviceTrustNotice = nil
            await synchronize()
        } catch { self.error = error.localizedDescription }
    }

    func synchronizePreferences(with transport: any SettingsSyncTransport, cipher: any EnvelopeCipher) async throws {
        guard sharesSettings else { return }
        let generation = settingsGeneration
        let account = auth.generation
        let location = driveLocation
        let scope = (auth.revisionScope ?? deviceID) + "/" + (location.folderID ?? "")
        try await PreferenceSync.exchange(model: self, store: secrets, scope: scope, transport: transport, cipher: cipher) {
            [weak self] in
            guard let self else { return false }
            return self.sharesSettings && self.settingsGeneration == generation && self.auth.generation == account
                && self.canUseGoogleDrive && self.driveLocation == location && !self.temporaryStorage
        }
    }

    private func clearRemovedCollectionAssignments(in session: HistorySession) async throws {
        let removed = collectionCatalog.removed.compactMap { id, register in register.value && !id.isEmpty ? id : nil }
        guard !removed.isEmpty else { return }
        let candidates: [(id: UUID, collection: String)]
        if let library = cachedLibrary {
            candidates = removed.flatMap { collection in
                (library.collections[collection] ?? []).map { ($0.id, collection) }
            }
        } else {
            candidates = session.replica.clips.values.compactMap { clip in
                guard !clip.deleted, clip.content != nil, let collection = clip.collection?.value, !collection.isEmpty,
                      collectionCatalog.isRemoved(collection) else { return nil }
                return (clip.id, collection)
            }
        }
        for candidate in candidates {
            try Task.checkCancellation()
            try await session.clearCollectionAsync(candidate.collection, clipID: candidate.id) {
                !Task.isCancelled && self.session === session && self.collectionCatalog.isRemoved(candidate.collection)
            }
        }
    }

    func synchronize(forceBackup: Bool = false, automaticPoll: Bool = false, previousDelay: TimeInterval = 20) async {
        guard auth.connected else { error = L10n.tr("Подключите Google Drive в настройках → Синхронизация."); return }
        guard canUseGoogleDrive else { recordGoogleRecoveryState(); return }
        guard !temporaryStorage else { error = storageWarning; return }
        guard !syncing, !changingDriveLocation, !archiveBusy, !settingsCloudBusy, !onboardingDriveFolder, fatalError == nil, let provider, let session else { return }
        syncing = true; status = L10n.tr("Google Drive · обмен изменениями…"); syncSummary = L10n.tr("Синхронизация…"); syncFailed = false
        var nextDelay: TimeInterval = 20
        var synchronizedRevision: Int?
        preferencesChanged = false
        defer {
            syncing = false
            if let synchronizedRevision, synchronizedRevision != revision { nextDelay = min(nextDelay, 20) }
            scheduleSync(after: preferencesChanged ? 2 : nextDelay)
        }
        do {
            if let drive = provider as? GoogleDriveProvider {
                try await auth.ensureAccountBinding()
                let route = try await GoogleDriveProvider(auth: auth).routing()
                if route.folderID != driveLocation.folderID || (driveLocation.folderID != nil && !auth.hasFolderAccess) {
                    pendingDriveLocation = route
                    throw LentaError.message(L10n.tr("Для синхронизации выбрано хранилище «{0}». Подключите эту папку в настройках синхронизации на этом Mac.", arguments: [String(describing: route.name)]))
                }
                let trust = try protectedTrust(for: drive)
                let activating = try ProtectedCloudSync.activationPending(trust: trust, store: secrets)
                if try activating || trust.currentStatus() != nil {
                    try await verifyFolderTrust()
                    if activating {
                        guard let account = auth.revisionScope, trust.matches(account: account, folder: driveLocation.folderID),
                              (provider as? GoogleDriveProvider) === drive else { throw CancellationError() }
                        try ProtectedCloudSync.activate(trust: trust, gate: auth.publicationGate(), store: secrets,
                            group: nil, device: deviceID, clock: session.replica.clock,
                            preferences: SharedPreferences(model: self))
                    }
                    let connection = try protectedConnection(drive: drive, trust: trust)
                    let controls = try await connection.synchronizeControls()
                    protectedSyncState = controls
                    pairingReview = nil
                    deviceTrustNotice = nil
                    if sharesSettings {
                        let generation = settingsGeneration
                        do {
                            let preferences = try protectedConnection(drive: drive, trust: trust) {
                                $0.sharesSettings && $0.settingsGeneration == generation
                            }
                            try await preferences.synchronizePreferences(model: self)
                            settingsSyncError = nil
                        } catch {
                            try Task.checkCancellation()
                            if sharesSettings && settingsGeneration == generation {
                                settingsSyncError = L10n.tr("Не удалось синхронизировать настройки.") + " " + error.localizedDescription
                            }
                        }
                    }
                    try await connection.synchronizeCatalog(device: deviceID,
                        currentCatalog: { self.collectionCatalog }) { catalog in
                            try self.saveCatalog(catalog)
                        }
                    try await clearRemovedCollectionAssignments(in: session)
                    let sharedCollections = Set(try collectionCatalog.sourceSnapshot(for: deviceID, includeAppearance: false).colors.keys)
                    let report = try await connection.synchronizeHistory(session, sharedCollections: sharedCollections)
                    try Task.checkCancellation()
                    synchronizedRevision = revision
                    if showingSyncError { error = nil; showingSyncError = false }
                    recordHistoryProgress(report, protectedControls: controls)
                    if report.pending > 0 && !controls.trusted.isEmpty { nextDelay = 2 }
                    else if automaticPoll, settingsSyncError == nil, report.downloaded == 0, report.uploaded == 0 {
                        nextDelay = min(300, previousDelay * 2)
                    }
                    await saveProtectedSettingsBackupIfNeeded(connection, force: forceBackup)
                    if canUseGoogleDrive, automaticArchiveBackups,
                       Date().timeIntervalSince(lastArchiveBackup ?? .distantPast) >= 86400,
                       Date().timeIntervalSince(lastArchiveAttempt) >= 3600 {
                        syncing = false
                        do { try await saveArchiveToDrive() }
                        catch {
                            archiveStatus = L10n.tr("Защищённая копия") + " · " + error.localizedDescription
                            lastArchiveAttempt = Date()
                        }
                    }
                    return
                }
            }
            protectedSyncState = nil
            let transport: (any EnvelopeCipher)?
            if let automatic = provider as? any AutomaticSyncProvider {
                let cloud = try await prepareCloud(for: automatic)
                if cloud.awaitingApproval { throw LentaError.message(L10n.tr("Подтвердите обмен ключами на обоих Mac.")) }
                transport = cloud
                if let preferences = provider as? any SettingsSyncTransport, sharesSettings {
                    do {
                        try await synchronizePreferences(with: preferences, cipher: cloud)
                        settingsSyncError = nil
                    } catch {
                        try Task.checkCancellation()
                        if sharesSettings { settingsSyncError = L10n.tr("Не удалось синхронизировать настройки.") + " " + error.localizedDescription }
                    }
                }
                let devices = try await automatic.synchronizeDevices(SyncDevice(id:deviceID,name:deviceName,lastSeen:Date())).sorted { $0.id < $1.id }
                if devices != knownDevices {
                    try secrets.set(JSONEncoder().encode(devices),account:"devices"); knownDevices = devices
                }
                var before = collectionCatalog
                if !sharesSettings {
                    before = CollectionCatalog()
                    try before.mergeArchivedCollections(collectionCatalog)
                }
                let remote = try await automatic.synchronizeCollections(before, device: deviceID, cipher: cloud)
                let selectedCollection = collectionIdentity(section)
                var merged = collectionCatalog
                try merged.merge(remote)
                // A pin can arrive after the matching deletion. Never discard pins
                // for unknown cards whose history has yet to download.
                try merged.removeDeletedPins(in: session.replica, device: deviceID)
                try saveCatalog(merged)
                if let id = selectedCollection {
                    if !merged.isRemoved(id) { section = collectionName(id) }
                    else if section != "История" { leaveMissingSection() }
                }
                try await clearRemovedCollectionAssignments(in: session)
            } else { transport = nil }
            let report = try await session.synchronize(with: provider, transportCipher: transport) {
                guard self.session === session, self.canUseGoogleDrive else { throw CancellationError() }
                await self.pruneHistoryAsync(session: session)
            }
            try Task.checkCancellation()
            synchronizedRevision = revision
            if automaticPoll, settingsSyncError == nil, report.downloaded == 0, report.uploaded == 0, report.pending == 0 {
                nextDelay = min(300, previousDelay * 2)
            }
            journalWarning = report.largeJournal
                ? L10n.tr("Большой журнал Drive: {0} операций", arguments: [String(report.journalCount)]) : nil
            if showingSyncError { error = nil }
            recordHistoryProgress(report, protectedControls: nil)
            if let destination = provider as? any SettingsBackupTransport {
                await saveSettingsBackupIfNeeded(to: destination, force: forceBackup, cipher: transport)
            }
            // Committed deltas already update metadata on actual journal writes.
            // An empty poll must not rebuild/sort the entire clipboard history.
            if canUseGoogleDrive, automaticArchiveBackups, Date().timeIntervalSince(lastArchiveBackup ?? .distantPast) >= 86400,
               Date().timeIntervalSince(lastArchiveAttempt) >= 3600 {
                syncing = false
                do { try await saveArchiveToDrive() } catch { archiveStatus = L10n.tr("Полная копия не сохранена: ") + error.localizedDescription; lastArchiveAttempt = Date(); recordGoogleRecoveryState() }
            }
        } catch {
            guard !Task.isCancelled else { return }
            if automaticPoll && settingsSyncError == nil { nextDelay = min(300, previousDelay * 2) }
            status = L10n.tr("Google Drive · требуется внимание"); syncSummary = L10n.tr("Ошибка обмена"); syncFailed = true
            if googleRecoveryRequired != nil { recordGoogleRecoveryState() }
            else {
                self.error = error.localizedDescription
                showingSyncError = true
            }
        }
    }

    /// Drops only carry record identities. No clipboard content leaves the app.
    @discardableResult func acceptDrop(_ ids: [UUID], into section: String) -> Bool {
        let valid = Array(Set(ids)).filter { replica.clips[$0]?.content != nil && replica.clips[$0]?.deleted == false }
        guard !valid.isEmpty, fatalError == nil, session != nil else { return false }
        do {
            for id in valid {
                if section == "Избранное" {
                    if replica.clips[id]?.isFavorite != true { try session!.change(.favorite(true), clipID: id) }
                } else if section == "История" {
                    try session!.change(.collection(""), clipID: id)
                } else {
                    if collectionIdentity(section) == nil { try createCollection(section, select: false) }
                    try session!.change(.collection(collectionIdentity(section) ?? section), clipID: id)
                }
            }
            status = section == "Избранное" ? L10n.tr("Добавлено в избранное") : L10n.tr("Коллекция обновлена")
            return true
        } catch { self.error = L10n.tr("Не удалось сохранить: {0}", arguments: [String(describing: error.localizedDescription)]); return false }
    }

    enum FolderSelection: Equatable {
        case selected, cancelled, unavailable
        case failed(String)

        var failureMessage: String? {
            switch self {
            case .failed(let reason): return reason
            case .unavailable: return L10n.tr("Папка не выбрана. Попробуйте ещё раз.")
            case .selected, .cancelled: return nil
            }
        }
    }

    @discardableResult func chooseDriveFolder(join: Bool = false) async -> FolderSelection {
        guard canUseGoogleDrive, !syncing, !archiveBusy, !settingsCloudBusy, !changingDriveLocation else { return .unavailable }
        changingDriveLocation = true; migrationCancelled = false; migrationStatus = L10n.tr("Выберите папку в браузере…")
        defer { changingDriveLocation = false; committingDriveLocation = false }
        do {
            try await auth.ensureAccountBinding()
            if try configuredProtectedConnection() != nil {
                throw LentaError.message(L10n.tr("Папка этой защищённой группы закреплена."))
            }
            let hidden = GoogleDriveProvider(auth: auth), route = try await hidden.routing()
            let id = try await auth.chooseFolder(expectedID: join ? route.folderID : nil)
            let candidate = GoogleDriveProvider(auth: auth, location: DriveLocation(folderID: id, name: "Google Drive"))
            let next = try await candidate.describeSelectedFolder()
            if candidate.sharedFolder {
                let alert = NSAlert()
                alert.messageText = L10n.tr("Общая папка. Другие участники могут получить доступ к истории.")
                alert.addButton(withTitle: L10n.tr("Отмена"))
                alert.addButton(withTitle: L10n.tr("Доверять этой папке"))
                guard alert.runModal() == .alertSecondButtonReturn else { throw CancellationError() }
            }
            if migrationCancelled { throw CancellationError() }
            let destination = GoogleDriveProvider(auth: auth, location: next)
            if route.folderID != id {
                guard route.folderID == driveLocation.folderID, let source = provider as? GoogleDriveProvider else { throw LentaError.message(L10n.tr("Сначала подключитесь к текущей папке «{0}».", arguments: [String(describing: route.name)])) }
                migrationStatus = L10n.tr("Копируем и проверяем данные…")
                try await VerifiedStorageMigration.copy(from: source, to: destination) { copied, total in
                    if self.migrationCancelled { throw CancellationError() }
                    self.migrationStatus = copied == total ? L10n.tr("Проверяем перенесённые файлы ({0}). Исходная папка сохранена.", arguments: [String(describing: total)]) : L10n.tr("Перенос: {0} из {1}. Исходная папка сохранена.", arguments: [String(describing: copied), String(describing: total)])
                }
                if migrationCancelled { throw CancellationError() }
                committingDriveLocation = true; migrationStatus = L10n.tr("Завершаем перенос…")
                try secrets.set(JSONEncoder().encode(next), account: "drive-location")
                do { try await hidden.saveRouting(next) }
                catch { try? secrets.set(JSONEncoder().encode(driveLocation), account: "drive-location"); throw error }
            } else { try secrets.set(JSONEncoder().encode(next), account: "drive-location") }
            driveLocation = next; provider = destination; pendingDriveLocation = nil
            pairingReview = nil
            if candidate.sharedFolder { try secrets.set(Data(id.utf8), account: "trusted-drive-folder") }
            sharedFolderNeedsConsent = false
            deviceTrustNotice = nil
            migrationStatus = L10n.tr("Подключена папка «{0}». На остальных Mac выберите её же. Исходные данные сохранены.", arguments: [String(describing: next.name)])
            changingDriveLocation = false
            await synchronize(); return .selected
        } catch is CancellationError {
            migrationStatus = L10n.tr("Перенос отменён. Исходное хранилище остаётся активным; проверенные копии могут остаться в выбранной папке.")
            return .cancelled
        }
        catch {
            migrationStatus = error.localizedDescription
            recordGoogleRecoveryState()
            self.error = error.localizedDescription
            return .failed(error.localizedDescription)
        }
    }
    func cancelDriveMigration() {
        guard !committingDriveLocation else { return }
        migrationCancelled = true
        if auth.signingIn { auth.cancelSignIn() }
        migrationStatus = L10n.tr("Отмена после текущего файла…")
    }

    func configureArchivePassword(_ password: String) throws {
        guard password.count >= 12 && password.utf8.count <= 1024 else { throw LentaError.message(L10n.tr("Укажите пароль копии длиной от 12 символов.")) }
        try secrets.set(Data(password.utf8),account:"archive-recovery-password")
    }

    private func saveProtectedSettingsBackupIfNeeded(_ connection: ProtectedCloudSync, force: Bool) async {
        let now = Date()
        guard force || (automaticSettingsBackups && now.timeIntervalSince(lastSettingsBackup ?? .distantPast) >= 86400
                        && now.timeIntervalSince(lastBackupAttempt) >= 3600) else { return }
        lastBackupAttempt = now
        do {
            guard let payload = try connection.ownedPreferences(model: self) else {
                if force { backupStatus = L10n.tr("Локальных изменений для копии пока нет.") }
                return
            }
            try await connection.backups().saveSettings(.init(payload: payload, date: now))
            lastSettingsBackup = now
            UserDefaults.standard.set(now, forKey: "settings.backup.last")
            backupStatus = L10n.tr("Резервная копия настроек сохранена на Google Drive.")
        } catch { backupStatus = L10n.tr("Не удалось сохранить копию настроек: ") + error.localizedDescription }
    }

    func forgetArchivePassword() throws {
        guard !archiveBusy else { throw LentaError.message(L10n.tr("Дождитесь завершения резервного копирования.")) }
        automaticArchiveBackups = false
        try secrets.remove("archive-recovery-password")
        archiveStatus = L10n.tr("Сохранённый пароль удалён с этого Mac. Полные копии на Google Drive остаются; для восстановления введите их пароль вручную.")
    }
    func loadCloudSettingsBackups() async throws -> [SettingsBackupRecord] {
        guard canUseGoogleDrive, !syncing, !changingDriveLocation, !archiveBusy, !settingsCloudBusy,
              let transport = provider as? any SettingsBackupTransport else {
            throw LentaError.message(L10n.tr("Подключите Google Drive и дождитесь завершения обмена."))
        }
        settingsCloudBusy = true
        defer { settingsCloudBusy = false; recordGoogleRecoveryState() }
        if provider is GoogleDriveProvider {
            try await auth.ensureAccountBinding()
            try await verifyFolderTrust()
        }
        let generation = auth.generation
        let location = driveLocation
        let legacy = try await transport.settingsBackups()
        backupStatus = ""
        let copies = try await ProtectedCloudSync.availableCopies(legacy, stillActive: {
            self.auth.generation == generation && self.driveLocation == location && self.canUseGoogleDrive
        }, warning: { self.backupStatus = $0 }) {
            try await self.configuredProtectedConnection()?.listSettingsBackups() ?? []
        }
        return copies.sorted { $0.date > $1.date }
    }
    func downloadCloudSettingsBackup(_ record: SettingsBackupRecord) async throws -> Data {
        guard canUseGoogleDrive, !syncing, !changingDriveLocation, !archiveBusy, !settingsCloudBusy,
              let transport = provider as? any SettingsBackupTransport else {
            throw LentaError.message(L10n.tr("Подключите Google Drive и дождитесь завершения обмена."))
        }
        settingsCloudBusy = true
        defer { settingsCloudBusy = false; recordGoogleRecoveryState() }
        if provider is GoogleDriveProvider {
            try await auth.ensureAccountBinding()
            try await verifyFolderTrust()
        }
        if ProtectedCloudBackups.contains(record.id) {
            guard let protected = try configuredProtectedConnection() else { throw HistoryError.invalidOperation }
            let copy = try await protected.readSettingsBackup(record)
            var state = try ProtectedPreferenceState(author: UUID(), initial: SharedPreferences(model: self))
            try state.merge(copy.payload, from: copy.payload.author)
            var current = SettingsSnapshot(model: self)
            current.createdAt = copy.date
            if let overlay = state.pendingApply { current.applyProtectedFields(overlay) }
            return try current.data()
        }
        let data = try await transport.downloadSettingsBackup(record)
        try CloudSettingsBackup.validateTransport(data, name: record.name)
        guard data.starts(with: CloudSettingsBackup.marker) else {
            _ = try SettingsSnapshot.decode(data)
            return data
        }
        guard let automatic = provider as? any AutomaticSyncProvider else {
            throw HistoryError.invalidOperation
        }
        let cloud = try await prepareCloud(for: automatic, allowPublishing: false)
        return try CloudSettingsBackup.open(data, name: record.name, cipher: cloud)
    }
    func listCloudArchives() async throws -> [CloudArchiveCopy] {
        guard canUseGoogleDrive, !syncing, !changingDriveLocation, !archiveBusy, !settingsCloudBusy, let transport = provider as? any ArchiveCloudTransport else { throw LentaError.message(L10n.tr("Подключите Google Drive и дождитесь завершения обмена.")) }
        archiveBusy = true
        defer { archiveBusy = false; recordGoogleRecoveryState() }
        if provider is GoogleDriveProvider {
            try await auth.ensureAccountBinding()
            try await verifyFolderTrust()
        }
        var skipped = 0
        let generation = auth.generation
        let location = driveLocation
        let legacy = try await ArchiveCloud.copies(on: transport) { _ in skipped += 1 }
        archiveStatus = skipped == 0 ? "" : L10n.tr("Не удалось прочитать описания копий: {0}. Остальные копии доступны.", arguments: [String(skipped)])
        let copies = try await ProtectedCloudSync.availableCopies(legacy, stillActive: {
            self.auth.generation == generation && self.driveLocation == location && self.canUseGoogleDrive
        }, warning: { self.archiveStatus += (self.archiveStatus.isEmpty ? "" : " ") + $0 }) {
            try await self.configuredProtectedConnection()?.listArchives() ?? []
        }
        return copies.sorted { $0.index.createdAt > $1.index.createdAt }
    }
    func saveArchiveToDrive(password: String? = nil) async throws {
        guard canUseGoogleDrive, !syncing, !changingDriveLocation, !archiveBusy, !settingsCloudBusy, let transport = provider as? any ArchiveCloudTransport else { throw LentaError.message(L10n.tr("Подключите Google Drive и дождитесь завершения обмена.")) }
        let recovery = try password ?? secrets.get("archive-recovery-password").flatMap { String(data:$0,encoding:.utf8) }
        guard let recovery else { throw LentaError.message(L10n.tr("Сначала задайте пароль восстановления полной копии.")) }
        archiveBusy = true
        defer { archiveBusy = false; recordGoogleRecoveryState() }
        if provider is GoogleDriveProvider {
            try await auth.ensureAccountBinding()
            try await verifyFolderTrust()
        }
        guard canUseGoogleDrive, !settingsCloudBusy, !syncing, !changingDriveLocation else { throw LentaError.message(L10n.tr("Дождитесь завершения другой операции с хранилищем.")) }
        lastArchiveAttempt = Date()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LentaBackup-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:directory) }
        let file = directory.appendingPathComponent("history.lentabackup")
        let protected = try configuredProtectedConnection()
        if let protected { protectedSyncState = try await protected.synchronizeControls() }
        try await writeArchive(to: file, password: recovery, protected: protected)
        guard canUseGoogleDrive, !syncing, !changingDriveLocation, !settingsCloudBusy else { throw LentaError.message(L10n.tr("Дождитесь завершения другой операции с хранилищем.")) }
        if let protected {
            try await protected.backups().uploadArchive(file: file, deviceID: deviceID, deviceName: deviceName) {
                self.archiveStatus = $0
            }
            archiveStatus = L10n.tr("Копия истории этого Mac сохранена на Google Drive.")
        } else {
            try await ArchiveCloud.upload(file:file,deviceID:deviceID,deviceName:deviceName,to:transport) { self.archiveStatus = $0 }
        }
        lastArchiveBackup = Date(); UserDefaults.standard.set(lastArchiveBackup,forKey:"archive.backup.last")
    }
    func restoreCloudArchive(_ copy: CloudArchiveCopy, password: String) async throws {
        guard canUseGoogleDrive, !syncing, !changingDriveLocation, !archiveBusy, !settingsCloudBusy, let transport = provider as? any ArchiveCloudTransport else { throw LentaError.message(L10n.tr("Дождитесь завершения обмена с Google Drive.")) }
        if provider is GoogleDriveProvider {
            try await auth.ensureAccountBinding()
            try await verifyFolderTrust()
        }
        guard canUseGoogleDrive, !archiveBusy, !settingsCloudBusy, !syncing, !changingDriveLocation else { throw LentaError.message(L10n.tr("Дождитесь завершения другой операции с хранилищем.")) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LentaBackup-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:directory); archiveBusy = false; recordGoogleRecoveryState() }
        let isProtected = ProtectedCloudBackups.contains(copy.id)
        archiveBusy = true
        archiveStatus = isProtected ? L10n.tr("Защищённая копия") + " · " + L10n.tr("Загрузка…")
            : L10n.tr("Скачиваем и проверяем полную копию…")
        let file = directory.appendingPathComponent("history.lentabackup")
        if isProtected {
            guard let protected = try configuredProtectedConnection() else { throw HistoryError.invalidOperation }
            try await protected.downloadArchive(copy, to: file)
        } else {
            try await ArchiveCloud.download(copy,to:file,from:transport)
        }
        archiveBusy = false
        try await restoreArchive(from:file,password:password)
    }

    func exportArchive(to url: URL, password: String) async throws {
        guard !archiveBusy, !temporaryStorage, fatalError == nil else { throw LentaError.message(L10n.tr("Локальное хранилище недоступно или уже обрабатывает архив.")) }
        archiveBusy = true
        defer { archiveBusy = false }
        try await writeArchive(to: url, password: password)
    }

    private func writeArchive(to url: URL, password: String, protected: ProtectedCloudSync? = nil) async throws {
        // Keep the archive reservation across the entire operation, including
        // cloud account validation. Only the local queue may run while we drain
        // accepted edits before taking the immutable backup snapshot.
        drainingArchiveEdits = true
        await waitForPendingEdits()
        drainingArchiveEdits = false
        guard !temporaryStorage, fatalError == nil else { throw LentaError.message(L10n.tr("Локальное хранилище недоступно или уже обрабатывает архив.")) }
        archiveStatus = L10n.tr("Шифруем резервную копию…")
        let operations: [HistoryOperation]
        let manifest: ArchiveManifest
        if let protected {
            guard let session else { throw HistoryError.invalidOperation }
            let slice = try collectionCatalog.sourceSnapshot(for: deviceID, includeAppearance: false)
            operations = try protected.ownedHistory(session, sharedCollections: Set(slice.colors.keys))
            manifest = ArchiveManifest(operationCount: operations.count, catalog: try slice.canonicalSourceData(for: deviceID),
                                       settings: try protected.settingsProjection(model: self).data(),
                                       devices: try JSONEncoder().encode([SyncDevice(id: deviceID, name: deviceName)]))
        } else {
            operations = Array(replica.operations.values)
            manifest = ArchiveManifest(operationCount: operations.count, catalog: try JSONEncoder().encode(collectionCatalog),
                                       settings: try SettingsSnapshot(model: self).data(), devices: try JSONEncoder().encode(knownDevices))
        }
        do {
            try await PortableBackupFile.export(to:url,password:password,manifest:manifest,operations:operations)
            archiveStatus = L10n.tr("Полная резервная копия сохранена. Для восстановления потребуется её пароль.")
        } catch { archiveStatus = L10n.tr("Копия не создана: ") + error.localizedDescription; throw error }
    }
    func restoreArchive(from url: URL, password: String) async throws {
        guard !archiveBusy, !syncing, !changingDriveLocation, !temporaryStorage, fatalError == nil, rawKey != nil else { throw LentaError.message(L10n.tr("Дождитесь завершения обмена и проверьте локальное хранилище.")) }
        await waitForPendingEdits()
        guard !archiveBusy, !syncing, !changingDriveLocation, !temporaryStorage, fatalError == nil, let rawKey else { throw LentaError.message(L10n.tr("Дождитесь завершения обмена и проверьте локальное хранилище.")) }
        archiveBusy = true; archiveStatus = L10n.tr("Проверяем архив и готовим объединённую историю…")
        defer { archiveBusy = false }
        guard let generation = historyKeys?.generation else { throw HistoryError.corruptRecord }
        let before = revision, live = localDirectory.appendingPathComponent(generation.rawValue), cipher = try Vault(rawKey:rawKey)
        do {
            let prepared = try await PortableBackupFile.stage(from:url,password:password,existingDirectory:live,localKey:rawKey,purgedIDs:replica.purgedOperationIDs)
            var keepStaging = false
            defer {
                // A failed transaction may require this exact directory at startup.
                if !keepStaging && !ArchiveRestoreTransaction.recoveryRequired(store:secrets, generation:generation) { try? FileManager.default.removeItem(at:prepared.directory) }
            }
            try Task.checkCancellation()
            guard before == revision else { throw LentaError.message(L10n.tr("История изменилась во время подготовки. Рабочие записи сохранены; повторите восстановление после паузы записи.")) }
            var remote = try CollectionCatalog.decodeLegacyOrdering(from: prepared.manifest.catalog)
            if try secrets.get(ProtectedCloudSync.activatedHistoryKey) != nil {
                let alias = "!restore-" + CloudVault.identity(Data(deviceID.utf8))
                try remote.detachRestoredAuthorship(of: deviceID, alias: alias, preserving: collectionCatalog)
            }
            var catalog = collectionCatalog; try catalog.mergeArchivedCollections(remote)
            _ = try SettingsSnapshot.decode(prepared.manifest.settings)
            let devices = try JSONDecoder().decode([SyncDevice].self,from:prepared.manifest.devices)
            guard devices.count <= 1000, devices.allSatisfy(\.valid), Set(devices.map(\.id)).count == devices.count else { throw LentaError.message(L10n.tr("Повреждён список устройств в архиве.")) }
            let mergedDevices = Array(Dictionary((devices+knownDevices).map { ($0.id,$0) },uniquingKeysWith:{ _,local in local }).values)
            guard mergedDevices.count <= 1000 else { throw LentaError.message(L10n.tr("После объединения получится слишком много устройств (максимум 1000). Рабочая история сохранена.")) }
            // Authenticate every local envelope and apply purges in staging before exchange.
            let staged = try HistorySession(device: deviceID,
                journal: EncryptedFileJournal(directory: prepared.directory, cipher: cipher), cipher: cipher)
            // An imported backup does not prove that records bearing this
            // Mac's old device ID were authored by its current signing key.
            let previousIDs = Set(replica.operations.keys)
            let localWriter = deviceID
            let imported = staged.replica.operations.values.lazy.filter {
                $0.stamp.device == localWriter && !previousIDs.contains($0.id)
            }.map(\.id)
            let blocked = try ProtectedCloudSync.restoredHistory(in: secrets)
            let excluded = blocked.union(imported)
            if excluded != blocked {
                try secrets.set(try ProtectedCloudSync.encode(excluded), account: ProtectedCloudSync.restoredHistoryKey)
            }
            do {
                try ArchiveRestoreTransaction.commit(staged:prepared.directory,local:localDirectory,catalog:JSONEncoder().encode(catalog),devices:JSONEncoder().encode(mergedDevices),store:secrets,generation:generation)
            } catch {
                keepStaging = error is ArchiveRestoreTransaction.UnconfirmedSwap || ArchiveRestoreTransaction.recoveryRequired(store:secrets, generation:generation)
                if keepStaging {
                    let message = L10n.tr("Восстановление требует перезапуска. Журналы сохранены.")
                    fatalError = message; paused = true
                    throw LentaError.message(message)
                }
                throw error
            }
            // The session must point to live storage after the directory exchange.
            do {
                let next = try HistorySession(device:deviceID,journal:EncryptedFileJournal(directory:live,cipher:cipher),cipher:cipher)
                observe(next); session = next
                spotlightIndex.reconcile()
            } catch { fatalError = L10n.tr("Архив установлен, но его открытие требует перезапуска: ") + error.localizedDescription; paused = true; throw error }
            collectionCatalog = catalog; knownDevices = mergedDevices; marked = []; pasteSequence = HistoryPasteSequence(); revision += 1
            resetHistoryProgress()
            scheduleSync(after: 20)
            archiveStatus = L10n.tr("История и коллекции объединены. Настройки из копии проверены, текущие настройки и подключение Google сохранены.")
        } catch { archiveStatus = L10n.tr("Восстановление не завершено: ") + error.localizedDescription; throw error }
    }

    static func persistRestoredLayout(_ cardOrders: [String: [UUID]], chronological: Set<String>,
                                      bindings: [String: KeyBinding], shortcuts: KeyboardShortcuts,
                                      store: any SecretStore, catalog: CollectionCatalog? = nil) throws -> (history: [UUID], sections: [String: [UUID]]) {
        var sections = cardOrders
        let history = sections.removeValue(forKey: "История") ?? []
        let encoder = JSONEncoder()
        var writes = try [("history-order", encoder.encode(history)),
                          ("section-orders", encoder.encode(sections)),
                          ("chronological-sections", encoder.encode(chronological))]
        if let catalog { writes.append(("collections", try encoder.encode(catalog))) }
        var undo: [(String, Data?)] = []
        do {
            try shortcuts.replace(bindings) {
                let previous = try writes.map { try store.get($0.0) }
                for ((name, data), original) in zip(writes, previous) where data != original {
                    // A store may throw after replacing the file (for example during chmod).
                    undo.append((name, original))
                    try store.set(data, account: name)
                }
            }
        } catch {
            var rollbackError: Error?
            for (name, original) in undo.reversed() {
                do {
                    if (try? store.get(name) == original) == true { continue }
                    if let original { try store.set(original, account: name) }
                    else { try store.remove(name) }
                } catch { if rollbackError == nil { rollbackError = error } }
            }
            if let rollbackError {
                throw LentaError.message(L10n.tr("Восстановление не завершено: ") + rollbackError.localizedDescription)
            }
            throw error
        }
        return (history, sections)
    }

    func restoreSettings(_ value: SettingsSnapshot) throws {
        guard !syncing, !settingsCloudBusy else {
            throw LentaError.message(L10n.tr("Дождитесь завершения другой операции с хранилищем."))
        }
        try value.validate()
        try secrets.set(Data([1]), account: "protected-settings-import-pending")
        var catalog = collectionCatalog
        if sharesSettings, let restored = value.theme.flatMap(LentaTheme.init(rawValue:)) {
            try catalog.setTheme(restored, device: deviceID)
        }
        let (history, orders) = try Self.persistRestoredLayout(value.cardOrders, chronological: value.chronologicalSections,
                                                               bindings: value.shortcuts, shortcuts: shortcuts, store: secrets,
                                                               catalog: catalog == collectionCatalog ? nil : catalog)
        if catalog != collectionCatalog { collectionCatalog = catalog }
        if !sharesSettings, let restored = value.theme.flatMap(LentaTheme.init(rawValue:)) {
            try applySharedTheme(restored)
        }
        historyOrder = history; sectionOrders = orders; chronologicalSections = value.chronologicalSections
        panelPercent = value.panelPercent; sidebarCollapsed = value.sidebarCollapsed
        // SettingsSnapshot.validate() has checked the trimmed name before any writes.
        applyValidatedDeviceName(value.deviceName.trimmingCharacters(in: .whitespacesAndNewlines))
        excludedApps = value.excludedApps
        saveExcludedApps()
        // Import does not enable an event tap or start recording unexpectedly.
        mouse.enabled = false; mouse.reverse = value.mouseReverse; mouse.smooth = value.mouseSmooth
        mouse.response = value.mouseResponse; mouse.excludedApps = value.mouseExcluded
        mouse.speed = value.mouseSpeed ?? 1; mouse.minimumStep = value.mouseMinimumStep ?? 32
        mouse.acceleratesSeries = value.mouseAcceleratesSeries ?? false
        if let profiles = value.mouseApplicationProfiles { mouse.applicationProfiles = profiles }
        updates.automaticallyChecks = value.automaticUpdates; automaticSettingsBackups = value.automaticBackups
        orderCollectionsByName = value.collectionsByName
        // Retention can delete old data. Restore it without invoking immediate cleanup.
        UserDefaults.standard.set(value.retentionDays, forKey: "retentionDays")
        backupStatus = L10n.tr("Настройки восстановлены. Срок хранения применится после перезапуска. Мышь включается отдельно.")
    }

    func saveExcludedApps() {
        settingsDefaults.set(excludedApps, forKey: "excludedApps")
        settingsDefaults.set(true, forKey: "excludedApps.explicit")
    }
}

/// Foreground observations are hints, not proof of pasteboard ownership.
/// Keep only the last sample, including polls with no clipboard change.
struct ClipboardSourceGate {
    // Bundle IDs are case-insensitive. Keep the entered spelling in preferences
    // and normalize only the lookup set when the list changes.
    private var cachedRules = ""
    private var excluded = Set<String>()

    static func exclusions(_ rules: String) -> Set<String> {
        Set(rules.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }

    private var previousForeground: String?

    mutating func applicationActivated() {
        previousForeground = nil
    }

    func isStable(foreground: String?) -> Bool {
        guard let foreground, !foreground.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return foreground == previousForeground
    }

    mutating func shouldCapture(changeCount: Int, lastChange: inout Int,
                                foreground: String?, excludedApps: String) -> Bool {
        defer { previousForeground = foreground }
        guard changeCount != lastChange else { return false }
        // Consume even rejected changes so a later focus switch cannot revive them.
        lastChange = changeCount
        if cachedRules != excludedApps {
            cachedRules = excludedApps
            excluded = Self.exclusions(excludedApps)
        }
        guard !excluded.isEmpty else { return true }
        guard let foreground, isStable(foreground: foreground) else { return false }
        return !excluded.contains(foreground.lowercased())
    }
}


extension AppModel {
    func updateOrganization(_ edit: CollectionCatalog.OrganizationEdit) throws {
        var next = collectionCatalog
        try next.organize(edit, device: deviceID)
        guard try JSONEncoder().encode(next).count < 990_000 else { throw HistoryError.oversizedRecord }
        try saveCatalog(next)
        if canUseGoogleDrive {
            if syncing { preferencesChanged = true }
            else { scheduleSync(after: 0.5) }
        }
    }

    var deleteExplanation: String {
        temporaryStorage ? L10n.tr("Удалить навсегда") : L10n.tr("Удаление синхронизируется. На этом Mac записи останутся в корзине на 7 дней.")
    }

    func inboxDeliveryIDs(for clipID: UUID) -> Set<UUID> {
        let deliveries = collectionCatalog.organization?.deliveries(to: deviceID) ?? []
        return Set(deliveries.lazy.filter { $0.clip == clipID && !self.dismissedDeliveries.contains($0.id) }.map(\.id))
    }

    func clearInbox() throws {
        let shown = Set(inboxClips.map(\.id))
        let deliveries = collectionCatalog.organization?.deliveries(to: deviceID) ?? []
        try dismissInboxDeliveries(Set(deliveries.lazy.filter { shown.contains($0.clip) }.map(\.id)))
    }

    // Only hide the delivery occurrences shown when the menu opened. A later
    // delivery of the same card has its own ID and must remain visible.
    func dismissInboxDeliveries(_ ids: Set<UUID>) throws {
        let current = collectionCatalog.organization?.deliveries(to: deviceID) ?? []
        let hidden = Set(current.compactMap { ids.contains($0.id) || dismissedDeliveries.contains($0.id) ? $0.id : nil })
        guard !hidden.isSubset(of: dismissedDeliveries) else { return }
        try secrets.set(JSONEncoder().encode(hidden), account: "dismissed-deliveries")
        dismissedDeliveries = hidden
        cachedSearch = nil
        guard section == Self.inbox else { return }
        if inboxClips.isEmpty { openSection("История") }
        else { reconcileSearchSelection() }
    }
}
