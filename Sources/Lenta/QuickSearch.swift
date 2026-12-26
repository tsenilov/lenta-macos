import AppKit
import Combine
import SwiftUI
import LentaCore

enum QuickSearch {
    static let limit = 100

    enum Scope: Hashable, Sendable {
        case all, favorites, collection(String), smart(UUID), device(String)

        // These arrays already preserve the global order. Keep the final scope
        // check for smart rules and for cards arriving after a search via OCR.
        func candidates(in library: LibrarySnapshot) -> [Clip] {
            switch self {
            case .all, .smart: return library.visible
            case .favorites: return library.favorites
            case .collection(let id): return id.isEmpty ? library.visible : library.collections[id] ?? []
            case .device(let id): return library.devices[id] ?? []
            }
        }

        func contains(_ clip: Clip, filter: SmartFilter?, now: Date) -> Bool {
            guard !clip.deleted, let content = clip.content else { return false }
            switch self {
            case .all: return true
            case .favorites: return clip.isFavorite
            case .collection(let id): return clip.collection?.value == id
            case .smart: return filter?.matches(clip, now: now) == true
            case .device(let id): return content.stamp.device == id
            }
        }
    }

    struct Request: Equatable, Sendable {
        let term: String
        let scope: Scope
        let rule: SmartCollection?
        let available: Bool
        let revision: Int
        let indexGeneration: UUID?
        var periodTick = 0
        var allWords = false

        var highlightTerm: String {
            term.isEmpty ? (rule?.query.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") : term
        }

        func refreshDelay(for rows: [Clip], startedAt: Date, now: Date) -> TimeInterval? {
            guard let period = rule?.filter.period, period != .all else { return nil }
            let lifetime = Double(period.rawValue) * 86400
            // An "any" rule can keep an old row through another condition.
            // Only deadlines crossed during this scan need an immediate retry.
            let cutoff = startedAt.addingTimeInterval(-lifetime)
            let earliest = rows.lazy.compactMap { $0.content?.value.copiedAt }.filter { $0 >= cutoff }.min()
            guard let earliest else { return 60 }
            return min(60, max(0.1, earliest.timeIntervalSince(now) + lifetime + 0.1))
        }

        func search(_ text: String, entries: [UUID: LocalTextIndex.Entry]) -> AppModel.TextSearch {
            .init(query: text, recognized: indexGeneration == nil ? [:] : entries,
                  ruleQuery: rule?.query.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                  words: allWords ? AppModel.TextSearch.wordTerms(text) : [])
        }
    }

    static func results(_ records: [Clip], matching search: AppModel.TextSearch,
                        scope: Scope = .all, filter: SmartFilter? = nil) async -> [Clip] {
        scan(records, matching: search, alternate: nil, scope: scope, filter: filter).rows
    }

    static func results(_ records: [Clip], request: Request,
                        entries: [UUID: LocalTextIndex.Entry]) async -> (rows: [Clip], variant: String?) {
        guard request.available, !Task.isCancelled else { return ([], nil) }
        let search = request.search(request.term, entries: entries)
        return scan(records, matching: search, alternate: request.allWords ? nil : search.alternate(),
                    scope: request.scope, filter: request.rule?.smartFilter)
    }

    private static func scan(_ records: [Clip], matching search: AppModel.TextSearch,
                             alternate: AppModel.TextSearch?, scope: Scope,
                             filter: SmartFilter?) -> (rows: [Clip], variant: String?) {
        let now = Date()
        var result: [Clip] = [], fallback: [Clip] = []
        // For word searches, only require a term the final predicate actually checks.
        let primary = HistorySearchIndex.CandidateFilter(query: search.words.first ?? search.query,
                                                        rule: search.ruleQuery)
        var secondary = alternate.flatMap {
            HistorySearchIndex.CandidateFilter(query: $0.query, rule: $0.ruleQuery)
        }
        for clip in records {
            if Task.isCancelled { return ([], nil) }
            guard scope.contains(clip, filter: filter, now: now) else { continue }
            let allowed = HistorySearchIndex.CandidateFilter.permits(clip, primary: primary, alternate: secondary,
                                                                     recognized: search.recognizedText)
            if allowed.primary && search.matches(clip) {
                result.append(clip)
                if result.count == limit { break }
                secondary = nil
            } else if result.isEmpty, fallback.count < limit, allowed.alternate,
                      let alternate, alternate.matches(clip) {
                fallback.append(clip)
                // A later literal hit overrides even a full page of suggestions.
                if fallback.count == limit { secondary = nil }
            }
        }
        if result.isEmpty && !fallback.isEmpty { return (fallback, alternate?.query) }
        return (result, nil)
    }
}

enum RecordingPause {
    static func tomorrow(now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .day, for: now)?.end ?? .distantFuture
    }
}

@MainActor final class QuickSearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private var selection: QuickSelection?
    private var submit: ((QuickCommand) -> Void)?
    private weak var shortcuts: KeyboardShortcuts?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating
        isFloatingPanel = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isRestorable = false
        sharingType = .none
        hidesOnDeactivate = false
    }

    func show(on screen: NSScreen, model: AppModel, paste: @escaping (Clip) -> Void) {
        show(on: screen, model: model, paste: paste, plainPaste: nil)
    }

    func show(on screen: NSScreen, model: AppModel, paste: @escaping (Clip) -> Void, plainPaste: ((Clip) -> Void)?) {
        shortcuts = model.shortcuts
        previewTarget = nil
        let area = screen.visibleFrame
        let width = min(620, area.width - 32), height = min(372, area.height - 32)
        let selection = QuickSelection()
        let root = QuickSearchView(model: model, index: model.textIndex, selection: selection, paste: paste, plainPaste: plainPaste)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        contentView = host
        self.selection = selection
        submit = { selection.commands.send($0) }
        setFrame(NSRect(x: area.midX - width / 2, y: area.midY - height / 2 + min(60, (area.height - height) / 4),
                        width: width, height: height), display: true)
        makeKeyAndOrderFront(nil)
    }

    private var previewTarget: UUID?
    var awaitingPreview: Bool { previewTarget != nil }

    func suspendForPreview(target: UUID) {
        previewTarget = target
        orderOut(nil)
    }

    func resumeAfterPreview(target: UUID, targetValid: Bool) {
        guard let previewTarget else { return }
        guard previewTarget == target, targetValid else { dismiss(); return }
        self.previewTarget = nil
        makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        previewTarget = nil
        selection = nil
        submit = nil
        orderOut(nil)
        contentView = nil
    }

    override func resignKey() {
        super.resignKey()
        if selection != nil && !awaitingPreview { dismiss() }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, isKeyWindow, let shortcuts,
              (firstResponder as? NSTextView)?.hasMarkedText() != true,
              let command = QuickCommand.resolve(event, shortcuts: shortcuts) else { return false }
        if !event.isARepeat { submit?(command) }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if handle(event) { return }
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            switch event.keyCode {
            case 53:
                if selection?.choosingScope == true { selection?.choosingScope = false }
                else if !event.isARepeat { dismiss() }
                return
            case 125, 126: submit?(.move(event.keyCode == 125 ? 1 : -1)); return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

enum QuickCommand: Equatable {
    case paste, plain, cleanLink, preview, move(Int)

    static let previewKey = KeyBinding(code: 16, modifiers: NSEvent.ModifierFlags.command.rawValue, key: "Y")

    @MainActor static func previewAvailable(_ shortcuts: KeyboardShortcuts) -> Bool {
        !ShortcutAction.allCases.contains { action in
            let key = shortcuts.binding(action)
            return (action.global || action == .plainPaste) && key.code == previewKey.code && key.flags == .command
        }
    }

    @MainActor static func resolve(_ event: NSEvent, shortcuts: KeyboardShortcuts) -> Self? {
        let bare = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if bare && [36, 76].contains(event.keyCode) { return .paste }
        if bare && event.keyCode == 49 { return nil }
        if shortcuts.binding(.plainPaste).matches(event) { return .plain }
        if previewKey.matches(event) && previewAvailable(shortcuts) { return .preview }
        return nil
    }
}

@MainActor final class QuickSelection: ObservableObject {
    @Published var id: UUID? {
        didSet { if id != nil { requiresSelection = false } }
    }
    private var requiresSelection = false
    @Published var rows: [Clip] = []
    @Published var query = "" {
        didSet { if query != oldValue && allWords { allWords = false } }
    }
    @Published var allWords = false
    @Published var choosingScope = false
    @Published var scopeQuery = "" {
        didSet { if scopeQuery != oldValue { candidate = nil } }
    }
    @Published var candidate: QuickSearch.Scope?

    func openScopes() {
        scopeQuery = ""
        candidate = scope
        choosingScope = true
    }

    func activeScope(in ids: [QuickSearch.Scope]) -> QuickSearch.Scope? {
        if let candidate, ids.contains(candidate) { return candidate }
        // Losing a restricted scope must never make Return search everywhere.
        if scope == .all || scopeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedCaseInsensitiveCompare(L10n.tr("Везде")) == .orderedSame { return ids.first }
        return ids.first { $0 != .all }
    }

    func choose(_ choice: QuickSearch.Scope) {
        scope = choice
        choosingScope = false
    }

    func canExpand(_ input: QuickSearch.Request) -> Bool {
        input.available && completed == input && rows.isEmpty && !choosingScope
    }

    @Published var scope: QuickSearch.Scope = .all
    @Published var completed: QuickSearch.Request?
    @Published var alternative: String?
    let commands = PassthroughSubject<QuickCommand, Never>()
    var indexedDuringSearch = Set<UUID>()

    func replaceRows(_ replacement: [Clip], variant: String?, input: QuickSearch.Request) {
        let sameSearch = input.term == completed?.term && input.scope == completed?.scope && input.allWords == completed?.allWords
        if !sameSearch {
            requiresSelection = false
        } else if alternative != variant || (id != nil && !replacement.contains { $0.id == id }) {
            requiresSelection = true
        }
        alternative = variant
        rows = replacement
        if !sameSearch || requiresSelection { id = nil }
    }

    func selectFirstIfNeeded() {
        if id == nil && !requiresSelection { id = rows.first?.id }
    }

    func includeRecognizedImage(_ clip: Clip, entry: LocalTextIndex.Entry?, term: String) {
        guard !term.isEmpty, !clip.deleted, let entry,
              entry.fingerprint == clip.content?.value.fingerprint else { return }
        insert(clip, matching: .init(query: term, recognized: [clip.id: entry]), scope: .all, filter: nil)
    }

    func insert(_ clip: Clip, matching search: AppModel.TextSearch, scope: QuickSearch.Scope, filter: SmartFilter?) {
        guard scope.contains(clip, filter: filter, now: Date()), search.matches(clip) else { return }
        let position = LibrarySnapshot.position(clip, in: rows)
        guard position < QuickSearch.limit, (position == rows.count || rows[position].id != clip.id) else { return }
        // A late OCR result must never move keyboard focus to another card.
        var updated = rows
        updated.insert(clip, at: position)
        if updated.count > QuickSearch.limit {
            updated.remove(at: updated.last?.id == id ? QuickSearch.limit - 1 : QuickSearch.limit)
        }
        rows = updated
        selectFirstIfNeeded()
    }

    func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        if id == nil && abs(step) == 1 {
            id = step > 0 ? rows.first?.id : rows.last?.id
            return
        }
        let current = rows.firstIndex { $0.id == id } ?? 0
        id = rows[min(rows.count - 1, max(0, current + step))].id
    }
}

struct QuickSearchView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var index: LocalTextIndex
    @ObservedObject var selection: QuickSelection
    let paste: (Clip) -> Void
    var plainPaste: ((Clip) -> Void)? = nil
    private enum Field { case query, scope }
    @FocusState private var focused: Field?
    @State private var slow = false
    @State private var periodTick = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private typealias Request = QuickSearch.Request
    private typealias Scope = QuickSearch.Scope

    private var collections: [(id: String, name: String)] {
        let legacy = model.library.collections.keys.sorted()
        let labels = model.collectionCatalog.resolvedNames(including: legacy)
        let items = model.collectionCatalog.names(including: legacy).map { (id: $0, name: labels[$0] ?? $0) }
        return model.orderCollectionsByName ? items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } : items
    }

    private func label(for scope: Scope) -> String? {
        switch scope {
        case .all: return L10n.tr("Везде")
        case .favorites: return L10n.tr("Избранное")
        case .collection(let id): return collections.first { $0.id == id }?.name
        case .smart(let id): return model.collectionCatalog.organization?.smartCollection(id: id)?.name
        case .device(let id):
            let others = model.otherDevices
            if id == model.deviceID { return others.isEmpty ? nil : L10n.tr("Этот Mac") }
            return others.first { $0.id == id }?.name
        }
    }

    private struct Choice: Identifiable {
        let id: Scope
        let name: String
        let icon: String
        var kind: String? {
            switch id {
            case .collection: return L10n.tr("Коллекция")
            case .smart: return L10n.tr("Умная коллекция")
            default: return nil
            }
        }
    }

    private var choices: [Choice] {
        var items = [Choice(id: .all, name: L10n.tr("Везде"), icon: "magnifyingglass"),
                     Choice(id: .favorites, name: L10n.tr("Избранное"), icon: "star")]
        items += collections.map { Choice(id: .collection($0.id), name: $0.name, icon: "folder") }
        items += model.smartCollections.map { Choice(id: .smart($0.id), name: $0.name, icon: "folder.badge.gearshape") }
        let devices = model.otherDevices
        if !devices.isEmpty {
            items.append(Choice(id: .device(model.deviceID), name: L10n.tr("Этот Mac"), icon: "desktopcomputer"))
            items += devices.map { Choice(id: .device($0.id), name: $0.name, icon: "laptopcomputer") }
        }
        let term = selection.scopeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? items : items.filter { $0.name.localizedStandardContains(term) }
    }

    private var scopeMenu: some View {
        Button(action: selection.openScopes) {
            HStack(spacing: 5) {
                Text(verbatim: label(for: selection.scope) ?? L10n.tr("Область недоступна")).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption)
            }
        }.font(.body).frame(maxWidth: 165, alignment: .trailing)
    }

    private var scopeList: some View {
        let items = choices
        let ids = items.map(\.id)
        let active = selection.activeScope(in: ids)
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(items) { item in
                        Button {
                            guard choices.contains(where: { $0.id == item.id }) else { return }
                            selection.choose(item.id)
                        } label: {
                            HStack {
                                Image(systemName: item.icon).frame(width: 20)
                                Text(verbatim: item.name).lineLimit(1)
                                Spacer()
                                if let kind = item.kind { Text(kind).font(.caption).foregroundStyle(.secondary) }
                                if selection.scope == item.id { Image(systemName: "checkmark") }
                            }.padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(active == item.id ? Color.accentColor.opacity(0.18) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityAddTraits(active == item.id ? .isSelected : [])
                    }
                }.padding(7)
            }
            .overlay { if items.isEmpty { Text(L10n.tr("Ничего не найдено")).foregroundStyle(.secondary) } }
            .onChange(of: ids, initial: true) { _, available in
                if let candidate = selection.candidate, !available.contains(candidate) {
                    selection.candidate = selection.activeScope(in: available)
                }
            }
            .onChange(of: active, initial: true) { _, id in if let id { reader.scrollTo(id) } }
        }
    }

    private func handleScope(_ command: QuickCommand) {
        let ids = choices.map(\.id)
        let active = selection.activeScope(in: ids)
        switch command {
        case .paste:
            if let active { selection.choose(active) }
        case .move(let step):
            guard let active, let position = ids.firstIndex(of: active) else {
                selection.candidate = ids.first
                return
            }
            selection.candidate = ids[min(ids.count - 1, max(0, position + step))]
        default: break
        }
    }

    private func emptyResults(_ input: Request, pending: Bool) -> some View {
        VStack(spacing: 12) {
            Text(!input.available ? L10n.tr("Выберите другую область поиска") : pending ? "" : L10n.tr("Ничего не найдено"))
                .foregroundStyle(.secondary)
            if selection.canExpand(input) {
                if !input.allWords && !AppModel.TextSearch.wordTerms(input.term).isEmpty {
                    Button(L10n.tr("Искать по всем словам")) {
                        if selection.canExpand(request), request == input { selection.allWords = true }
                    }
                }
                if input.scope != .all {
                    Button(L10n.tr("Искать везде")) {
                        if selection.canExpand(request), request == input { selection.scope = .all }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var request: Request {
        let term = selection.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var rule: SmartCollection?
        if case .smart(let id) = selection.scope { rule = model.collectionCatalog.organization?.smartCollection(id: id) }
        let usesText = !term.isEmpty || rule?.query.isEmpty == false
        return Request(term: term, scope: selection.scope, rule: rule, available: label(for: selection.scope) != nil,
                       revision: model.revision, indexGeneration: usesText && index.enabled ? index.generation : nil,
                       periodTick: periodTick, allWords: selection.allWords)
    }

    var body: some View {
        let style = ThemeAppearance(theme: model.theme, scheme: scheme, contrast: contrast)
        let input = request
        let pending = selection.completed != input
        let sameScope = selection.completed?.scope == input.scope && selection.completed?.rule == input.rule
        let term = selection.alternative ?? selection.completed?.highlightTerm ?? ""
        let wordSearch = input.allWords ? input.search(input.term, entries: index.entries) : nil
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                if selection.choosingScope {
                    TextField(L10n.tr("Поиск по названию области"), text: $selection.scopeQuery)
                        .textFieldStyle(.plain).focused($focused, equals: .scope).autocorrectionDisabled().privacySensitive()
                    Button(L10n.tr("Отмена")) { selection.choosingScope = false }.font(.body)
                } else {
                    TextField(L10n.tr("Поиск"), text: $selection.query)
                        .textFieldStyle(.plain).focused($focused, equals: .query).autocorrectionDisabled().privacySensitive()
                    scopeMenu
                }
            }.font(.system(size: 21)).padding(16)
            Divider()
            if selection.choosingScope {
                scopeList
            } else if !input.available || !sameScope || selection.rows.isEmpty {
                emptyResults(input, pending: pending)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(selection.rows) { clip in
                                QuickSearchRow(clip: clip, selected: !pending && selection.id == clip.id,
                                               accent: style.accent, term: wordSearch?.highlight(in: clip) ?? term,
                                               recognized: index.enabled ? index.entries[clip.id] : nil,
                                               canPastePlain: plainPaste != nil) { command in
                                    perform(command, on: clip, input: input)
                                }
                            }
                        }.padding(7)
                    }
                    .disabled(pending).allowsHitTesting(!pending).accessibilityHidden(pending)
                    .onChange(of: pending ? nil : selection.id) { _, id in if let id { reader.scrollTo(id) } }
                }
            }
            Divider()
            if selection.choosingScope {
                Text("↑ ↓   ↵   Esc").font(.caption).foregroundStyle(.secondary).frame(height: 30)
            } else {
                footer(input, pending: pending)
            }
        }
        .background(style.canvas, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(style.border))
        .onAppear { focused = selection.choosingScope ? .scope : .query }
        .onChange(of: selection.choosingScope) { focused = selection.choosingScope ? .scope : .query }
        .onReceive(selection.commands) { command in
            if selection.choosingScope { handleScope(command); return }
            guard input == request, input == selection.completed else { return }
            if case .move(let step) = command {
                selection.move(step)
                return
            }
            guard let clip = selection.rows.first(where: { $0.id == selection.id }) else { return }
            perform(command, on: clip, input: input)
        }
        .onReceive(index.indexed) { id in
            let current = request
            guard current.available, current.indexGeneration != nil else { return }
            if selection.completed == current { includeImage(id, input: current) }
            else { selection.indexedDuringSearch.insert(id) }
        }
        .task(id: input) {
            slow = false
            guard input.available else {
                selection.rows = []
                selection.id = nil
                selection.alternative = nil
                selection.completed = input
                return
            }
            let timer = Task { @MainActor in
                try await Task.sleep(for: .milliseconds(200))
                if input == request && selection.completed != input { slow = true }
            }
            let startedAt = Date()
            await refresh(input)
            timer.cancel()
            guard !Task.isCancelled, input == request,
                  let delay = input.refreshDelay(for: selection.rows, startedAt: startedAt, now: Date()) else { return }
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, input == request else { return }
            periodTick += 1
        }
    }

    static func commandHint(for content: ClipContent?, preview: Bool, plainKey: String?) -> String {
        guard let content else { return "" }
        guard let plainKey, content.supportsPlainText else {
            let paste = "↵ " + L10n.tr("Вставить")
            return preview ? "⌘Y " + L10n.tr("Быстрый просмотр") + " · " + paste : paste
        }
        return preview
            ? L10n.tr("⌘Y просмотр · ↵ вставить · {0} обычный текст", arguments: [plainKey])
            : L10n.tr("↵ вставить · {0} обычный текст", arguments: [plainKey])
    }

    private func footer(_ input: Request, pending: Bool) -> some View {
        let current = pending ? nil : selection.rows.first { $0.id == selection.id }?.content?.value
        let hint = Self.commandHint(for: current, preview: QuickCommand.previewAvailable(model.shortcuts),
                                    plainKey: plainPaste == nil ? nil : model.shortcuts.binding(.plainPaste).title)
        return HStack {
            if input.allWords {
                Text(L10n.tr("Все слова"))
                Button { selection.allWords = false } label: { Text(L10n.tr("Искать фразу")).underline() }
                    .buttonStyle(.plain).foregroundStyle(Color.primary)
            }
            if pending {
                if slow { Text(L10n.tr("Поиск…")) }
            } else if let alternative = selection.alternative {
                Text(L10n.tr("Вариант раскладки „{0}“", arguments: [alternative])).privacySensitive()
            } else if input.indexGeneration != nil && !index.unindexedImageIDs.isEmpty {
                Text(L10n.tr("Поиск по изображениям пока неполон"))
            }
            Spacer()
            Text(hint).layoutPriority(1)
        }.lineLimit(1).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 30)
    }

    private func refresh(_ input: Request) async {
        if !input.term.isEmpty && input.term != selection.completed?.term { try? await Task.sleep(for: .milliseconds(65)) }
        guard !Task.isCancelled, input == request else { return }
        selection.indexedDuringSearch.removeAll()
        let records = input.scope.candidates(in: model.library)
        let (rows, variant) = await QuickSearch.results(records, request: input, entries: index.entries)
        guard !Task.isCancelled, input == request else { return }
        selection.replaceRows(rows, variant: variant, input: input)
        for id in selection.indexedDuringSearch { includeImage(id, input: input) }
        selection.indexedDuringSearch.removeAll()
        selection.selectFirstIfNeeded()
        selection.completed = input
    }

    private func includeImage(_ id: UUID, input: Request) {
        guard let clip = model.replica.clips[id], let entry = index.entries[id],
              entry.fingerprint == clip.content?.value.fingerprint else { return }
        let filter = input.rule?.smartFilter
        guard input.scope.contains(clip, filter: filter, now: Date()) else { return }
        let primary = input.search(input.term, entries: index.entries)
        if primary.matches(clip) {
            // A literal match always replaces the entire layout suggestion.
            if selection.alternative != nil {
                selection.replaceRows([], variant: nil, input: input)
            }
            selection.insert(clip, matching: primary, scope: input.scope, filter: filter)
        } else if !input.allWords, selection.rows.isEmpty || selection.alternative != nil,
                  let term = selection.alternative ?? SearchLayout.alternative(for: input.term) {
            selection.insert(clip, matching: input.search(term, entries: index.entries), scope: input.scope, filter: filter)
            if !selection.rows.isEmpty { selection.alternative = term }
        }
    }

    private func perform(_ command: QuickCommand, on clip: Clip, input: Request) {
        guard !selection.choosingScope, input == selection.completed, input == request,
              selection.rows.contains(where: { $0.id == clip.id }),
              let latest = model.replica.clips[clip.id], latest.content?.stamp == clip.content?.stamp,
              input.scope.contains(latest, filter: input.rule?.smartFilter, now: Date()) else { return }
        switch command {
        case .paste: paste(latest)
        case .plain: if latest.content?.value.supportsPlainText == true { plainPaste?(latest) }
        case .cleanLink:
            guard let content = latest.content?.value, let link = CleanLink.from(content) else { return }
            plainPaste?(CardTextTools.temporaryCopy(of: latest, text: link))
        case .preview:
            let term = input.allWords ? input.search(input.term, entries: index.entries).highlight(in: latest)
                : (selection.alternative ?? input.highlightTerm)
            model.previewRequested?(latest, term)
        case .move:
            selection.id = latest.id
        }
    }
}

private struct QuickSearchRow: View {
    let clip: Clip
    let selected: Bool
    let accent: Color
    let term: String
    let recognized: LocalTextIndex.Entry?
    let canPastePlain: Bool
    let perform: (QuickCommand) -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            pasteButton
            Button { perform(.preview) } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(accent)
                    .frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("Быстрый просмотр"))
            .accessibilityLabel(L10n.tr("Быстрый просмотр"))
            .opacity(selected || hovered ? 1 : 0)
            .allowsHitTesting(selected || hovered)
        }
        .contentShape(Rectangle())
        .background(selected ? accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovered = $0 }
        .contextMenu {
            if canPastePlain, let content = clip.content?.value, CleanLink.from(content) != nil {
                Button(L10n.tr("Вставить чистую ссылку")) { perform(.cleanLink) }
            }
        }
    }

    private var pasteButton: some View {
        let content = clip.content?.value
        let origin = SearchExcerpt.sourceLabel(content?.source ?? "", query: term, contrast: contrast)
            + AttributedString(content.map { " · " + $0.deviceName } ?? "")
        return Button { perform(.paste) } label: {
            HStack(spacing: 10) {
                Image(systemName: content?.kind == .image ? "photo" : content?.kind == .link ? "link" : "doc.text")
                    .foregroundStyle(accent).frame(width: 20).accessibilityHidden(true)
                if term.isEmpty {
                    Text(verbatim: String((clip.title?.value.isEmpty == false ? clip.displayTitle : content?.text ?? "").prefix(160)))
                        .lineLimit(1).privacySensitive()
                        .accessibilityLabel(CardTextPreview(clip).accessibleName(content?.kind ?? .text))
                } else {
                    SearchExcerpt(clip: clip, query: term, recognized: recognized, showsFieldIcon: false)
                        .lineLimit(1).privacySensitive()
                }
                Spacer()
                Text(origin)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 190, alignment: .trailing)
            }.padding(.leading, 10).frame(height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityHint(L10n.tr("Вставить"))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: Text(L10n.tr("Выбрать"))) { perform(.move(0)) }
            .accessibilityAction(named: Text(L10n.tr("Быстрый просмотр"))) { perform(.preview) }
    }
}
