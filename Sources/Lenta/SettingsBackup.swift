import Foundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import LentaCore

struct SettingsSnapshot: Codable {
    var format = 1
    var createdAt = Date()
    var applicationVersion: String
    var panelPercent: Double
    var sidebarCollapsed: Bool
    var theme: String?
    var deviceName: String
    var retentionDays: Int
    var excludedApps: String
    var explicitExclusions: Bool? = true
    var mouseEnabled: Bool
    var mouseReverse: Bool
    var mouseSmooth: Bool
    var mouseResponse: Double
    var mouseSpeed: Double?
    var mouseMinimumStep: Double?
    var mouseAcceleratesSeries: Bool?
    var mouseApplicationProfiles: [String: ApplicationWheelProfile]?
    var mouseExcluded: String
    var automaticUpdates: Bool
    var automaticBackups: Bool
    var collectionsByName: Bool
    var shortcuts: [String: KeyBinding]
    var cardOrders: [String: [UUID]]
    var chronologicalSections: Set<String>
    @MainActor init(model: AppModel) {
        applicationVersion = model.updates.currentVersion; panelPercent = model.panelPercent; sidebarCollapsed = model.sidebarCollapsed
        theme = model.theme.rawValue
        deviceName = model.deviceName; retentionDays = model.retentionDays; excludedApps = model.excludedApps
        mouseEnabled = model.mouse.enabled; mouseReverse = model.mouse.reverse; mouseSmooth = model.mouse.smooth
        mouseResponse = model.mouse.response; mouseExcluded = model.mouse.excludedApps
        mouseSpeed = model.mouse.speed; mouseMinimumStep = model.mouse.minimumStep
        mouseAcceleratesSeries = model.mouse.acceleratesSeries ? true : nil
        mouseApplicationProfiles = model.mouse.applicationProfiles
        automaticUpdates = model.updates.automaticallyChecks; automaticBackups = model.automaticSettingsBackups
        collectionsByName = model.orderCollectionsByName; shortcuts = model.shortcuts.custom
        cardOrders = model.sectionOrders; cardOrders["История"] = model.historyOrder
        chronologicalSections = model.chronologicalSections
    }
    func validate() throws {
        let trimmedDeviceName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard format == 1, panelPercent.isFinite, (25...50).contains(panelPercent), [0,1,7,30,90,365].contains(retentionDays),
              !trimmedDeviceName.isEmpty, deviceName.count <= 80, !deviceName.contains("\n"),
              trimmedDeviceName.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              mouseResponse.isFinite, (0.005...1).contains(mouseResponse),
              mouseSpeed.map({ $0.isFinite && (0.25...4).contains($0) }) ?? true,
              mouseMinimumStep.map({ $0.isFinite && (0...120).contains($0) }) ?? true,
              mouseApplicationProfiles.map({ profiles in
                  profiles.count <= 256 && profiles.keys.allSatisfy {
                      !$0.isEmpty && $0.utf8.count <= 255 && !$0.contains(where: { $0.isWhitespace || $0 == "/" })
                  }
              }) ?? true,
              excludedApps.utf8.count < 32768, mouseExcluded.utf8.count < 32768,
              shortcuts.count <= ShortcutAction.allCases.count, cardOrders.count <= 1002,
              cardOrders.keys.allSatisfy({ $0.utf8.count <= 512 && !$0.hasPrefix("device:") }),
              cardOrders.values.reduce(0, { $0 + $1.count }) <= 60000,
              cardOrders.values.allSatisfy({ Set($0).count == $0.count }), chronologicalSections.count <= 1002, chronologicalSections.allSatisfy({ $0.utf8.count <= 512 && !$0.hasPrefix("device:") }) else { throw LentaError.message(L10n.tr("Файл настроек повреждён или имеет неподдерживаемую версию.")) }
    }
    static let maximumBytes = 4_000_000

    mutating func applyProtectedFields(_ preferences: SharedPreferences) {
        panelPercent = preferences.panelPercent
        sidebarCollapsed = preferences.sidebarCollapsed
        theme = preferences.theme.rawValue
        excludedApps = preferences.excludedApps
        mouseReverse = preferences.mouseReverse
        mouseSmooth = preferences.mouseSmooth
        mouseResponse = preferences.mouseResponse
        mouseSpeed = preferences.mouseSpeed
        mouseMinimumStep = preferences.mouseMinimumStep
        mouseAcceleratesSeries = preferences.mouseAcceleratesSeries
        mouseExcluded = preferences.mouseExcluded
        shortcuts = preferences.shortcuts
        collectionsByName = preferences.collectionsByName
        automaticUpdates = preferences.automaticUpdates
    }

    private static func checkSize(_ data: Data) throws {
        guard data.count <= maximumBytes else { throw LentaError.message(L10n.tr("Файл настроек слишком большой.")) }
    }

    static func decode(_ data: Data) throws -> Self {
        try checkSize(data)
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate()
        return value
    }

    func data() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(self)
        try Self.checkSize(bytes)
        return bytes
    }
}

/// The local format accepts only a validated settings snapshot. Neither
/// direction receives a journal, device key, account or cloud transport.
enum LocalSettingsArchive {
    static let fileExtension = "lentasettings"

    static func export(_ snapshot: SettingsSnapshot, to url: URL, password: String) async throws {
        let manifest = ArchiveManifest(operationCount: 0, catalog: Data(), settings: try snapshot.data(), devices: Data())
        try await PortableBackupFile.export(to: url, password: password, manifest: manifest, operations: [])
    }

    static func open(_ url: URL, password: String) async throws -> SettingsSnapshot {
        let work = Task.detached(priority: .utility) {
            let bytes = try StreamingArchive.readSettings(from: url) { header in
                try PortableBackupFile.key(password: password, header: header)
            }
            return try SettingsSnapshot.decode(bytes)
        }
        return try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
    }
}

/// Cloud copies are authenticated with the paired devices' vault. Older JSON
/// remains importable, while the filename binding prevents swapping sealed copies.
enum CloudSettingsBackup {
    static let marker = Data("LENTA-SETTINGS-2\n".utf8)
    static let limit = SettingsSnapshot.maximumBytes + 512

    static func seal(_ snapshot: SettingsSnapshot, name: String, cipher: any EnvelopeCipher) throws -> Data {
        let header = marker + Data(name.utf8) + Data([0])
        let data = marker + (try cipher.seal(header + snapshot.data()))
        guard data.count <= limit else { throw HistoryError.oversizedRecord }
        return data
    }

    static func validateTransport(_ data: Data, name: String) throws {
        if name.hasPrefix("lenta-settings-v2-"), !data.starts(with: marker) { throw HistoryError.corruptRecord }
        if data.starts(with: marker) {
            guard data.count > marker.count + 28, data.count <= limit else { throw HistoryError.corruptRecord }
        } else {
            _ = try SettingsSnapshot.decode(data)
        }
    }

    static func open(_ data: Data, name: String, cipher: any EnvelopeCipher) throws -> Data {
        try validateTransport(data, name: name)
        guard data.starts(with: marker) else { return data }
        let clear = try cipher.open(Data(data.dropFirst(marker.count)))
        let header = marker + Data(name.utf8) + Data([0])
        guard clear.starts(with: header) else { throw HistoryError.identityCollision }
        let payload = Data(clear.dropFirst(header.count))
        _ = try SettingsSnapshot.decode(payload)
        return payload
    }
}

struct SettingsBackupRecord: Identifiable {
    let id: String
    let name: String
    let date: Date
    let device: String
}
enum SettingsBackupOutcome {
    case saved, savedWithCleanupWarning
}

@MainActor protocol SettingsBackupTransport {
    func saveSettingsBackup(name: String, bytes: Data, devicePrefix: String, deviceName: String) async throws -> SettingsBackupOutcome
    func settingsBackups() async throws -> [SettingsBackupRecord]
    func downloadSettingsBackup(_ record: SettingsBackupRecord) async throws -> Data
}

struct SettingsBackupSelection {
    private(set) var pending: SettingsSnapshot?
    private var cloudRequest: UUID?

    mutating func beginCloudDownload() -> UUID {
        let request = UUID()
        pending = nil
        cloudRequest = request
        return request
    }

    mutating func select(_ snapshot: SettingsSnapshot?) {
        cloudRequest = nil
        pending = snapshot
    }

    mutating func selectFile(_ url: URL) throws {
        // A confirmed file choice supersedes both local and in-flight cloud choices, even on failure.
        select(nil)
        pending = try SettingsSnapshot.decode(BoundedFile.read(url, maximumBytes: SettingsSnapshot.maximumBytes))
    }

    mutating func completeCloudDownload(_ snapshot: SettingsSnapshot?, request: UUID) -> Bool {
        guard cloudRequest == request else { return false }
        select(snapshot)
        return true
    }
}

struct BackupPreferencesView: View {
    @ObservedObject var model: AppModel
    @State private var status = ""
    @State private var selection = SettingsBackupSelection()
    @State private var cloudCopies: [SettingsBackupRecord] = []
    @State private var loading = false

    private enum LocalAction {
        case create, open(URL)
        var creating: Bool {
            if case .create = self { return true }
            return false
        }
    }
    @State private var localAction: LocalAction?
    @State private var password = ""
    @State private var confirmation = ""

    private var driveReady: Bool {
        model.canUseGoogleDrive && localAction == nil && !loading && !model.syncing && !model.changingDriveLocation &&
            !model.archiveBusy && !model.settingsCloudBusy
    }

    var body: some View {
        SettingsCard(L10n.tr("Только настройки"), icon: "externaldrive.badge.timemachine", help: [
            L10n.tr("Локальная копия настроек защищена отдельным паролем. Сохраните его отдельно. Старые файлы JSON открываются без пароля."),
            L10n.tr("Импортировать и экспортировать настройки можно без подключения к Google Drive."),
            L10n.tr("Не отправляйте файл настроек другим людям. Он содержит имя Mac и список исключений.")
        ]) {
            if let localAction {
                passwordForm(localAction)
            } else {
                PreferenceActions {
                    Button(L10n.tr("Выгрузить в файл…")) {
                        beginLocal(.create)
                    }.settingsRow(L10n.tr("Выгрузить в файл…"))
                    Button(L10n.tr("Восстановить из файла…")) { chooseRestore() }
                        .disabled(model.syncing || model.settingsCloudBusy)
                        .accessibilityLabel(L10n.tr("Только настройки") + " · " + L10n.tr("Восстановить из файла…"))
                        .settingsRow(L10n.tr("Восстановить из файла…"))
                }.disabled(loading)
            }
            Divider()
            SettingsSwitch(title: L10n.tr("Каждый день на Google Drive"), isOn: $model.automaticSettingsBackups,
                           hint: L10n.tr("Ежедневная копия настроек на Google Drive"))
            PreferenceActions {
                Button(L10n.tr("Создать копию сейчас")) { Task { await model.synchronize(forceBackup: true) } }.settingsRow(L10n.tr("Создать копию сейчас"))
                Button(L10n.tr("Копии на Google Drive…")) { loadCloud() }.settingsRow(L10n.tr("Копии на Google Drive…"))
            }.disabled(!driveReady)
            if !model.canUseGoogleDrive {
                Text(L10n.tr("Подключите Google Drive.")).font(.caption).foregroundStyle(.secondary)
            }
            if let date = model.lastSettingsBackup {
                Text(L10n.tr("Последняя копия: ") + date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !model.backupStatus.isEmpty { Text(model.backupStatus).font(.caption).textSelection(.enabled) }
            if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
            if loading { ProgressView().controlSize(.small) }
            if selection.pending != nil {
                Divider()
                restoreConfirmation
            } else if !cloudCopies.isEmpty {
                Divider()
                cloudList
            }
        }
        .onDisappear { clearPasswordForm() }
    }

    @ViewBuilder private var restoreConfirmation: some View {
        Text(L10n.tr("Применить настройки из выбранного файла? Системные разрешения и подключение Google не изменятся.")).font(.callout)
        PreferenceActions {
            Button(L10n.tr("Применить настройки")) {
                guard let pending = selection.pending else { return }
                do {
                    try model.restoreSettings(pending)
                    status = L10n.tr("Настройки восстановлены. Мышь включается отдельно; срок хранения применится после перезапуска.")
                    selection.select(nil)
                    cloudCopies.removeAll()
                } catch { status = error.localizedDescription }
            }
            Button(L10n.tr("Отмена")) { selection.select(nil) }
        }
    }

    @ViewBuilder private var cloudList: some View {
        Button(L10n.tr("Отмена")) { cloudCopies.removeAll() }.disabled(loading)
        ForEach(cloudCopies.prefix(30)) { record in
            HStack {
                VStack(alignment: .leading) {
                    Text(record.device).font(.callout)
                    Text(record.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale))).font(.caption).foregroundStyle(.secondary)
                    if record.name.hasPrefix("lenta-settings-v1-") {
                        Label(L10n.tr("Старая копия без шифрования"), systemImage: "lock.open").font(.caption)
                    }
                }
                Spacer()
                Button(L10n.tr("Восстановить…")) {
                    let request = selection.beginCloudDownload()
                    loading = true
                    Task {
                        defer { loading = false }
                        do {
                            let snapshot = try SettingsSnapshot.decode(await model.downloadCloudSettingsBackup(record))
                            if selection.completeCloudDownload(snapshot, request: request) { status = "" }
                        } catch {
                            if selection.completeCloudDownload(nil, request: request) { status = error.localizedDescription }
                        }
                    }
                }.disabled(!driveReady)
            }
        }
    }

    private func loadCloud() {
        selection.select(nil)
        cloudCopies.removeAll()
        loading = true
        Task {
            defer { loading = false }
            do { cloudCopies = try await model.loadCloudSettingsBackups(); status = cloudCopies.isEmpty ? L10n.tr("Резервных копий пока нет.") : "" }
            catch { status = error.localizedDescription }
        }
    }
    private var settingsType: UTType {
        UTType(filenameExtension: LocalSettingsArchive.fileExtension, conformingTo: .data) ?? .data
    }

    private func beginLocal(_ action: LocalAction) {
        selection.select(nil)
        cloudCopies.removeAll()
        status = ""
        localAction = action
    }

    private func clearPasswordForm() {
        password = ""
        confirmation = ""
        localAction = nil
    }

    @ViewBuilder private func passwordForm(_ action: LocalAction) -> some View {
        let confirmed = password.utf8.elementsEqual(confirmation.utf8)
        let valid = password.utf8.count <= 1024 && password.count >= 12
        if case .open(let url) = action {
            Text(verbatim: url.lastPathComponent).lineLimit(1).truncationMode(.middle)
        }
        SecureField(L10n.tr("Пароль копии (не менее 12 символов)"), text: $password)
            .textFieldStyle(.roundedBorder)
        if action.creating {
            SecureField(L10n.tr("Повторите пароль для экспорта"), text: $confirmation)
                .textFieldStyle(.roundedBorder)
            if !confirmation.isEmpty && !confirmed {
                Text(L10n.tr("Пароли не совпадают.")).font(.caption)
            }
        }
        if password.utf8.count > 1024 {
            Text(L10n.tr("Пароль резервной копии: не менее 12 символов, не более 1024 байт. Он потребуется для восстановления на другом Mac.")).font(.caption)
        }
        PreferenceActions {
            Button(action.creating ? L10n.tr("Выгрузить в файл…") : L10n.tr("Проверить")) {
                performLocal(action)
            }.disabled(!valid || (action.creating && !confirmed))
            Button(L10n.tr("Отмена")) { clearPasswordForm() }
        }
    }

    private func performLocal(_ action: LocalAction) {
        let value = password
        clearPasswordForm()
        if case .open(let url) = action {
            loading = true
            Task {
                defer { loading = false }
                do {
                    let snapshot = try await LocalSettingsArchive.open(url, password: value)
                    selection.select(snapshot)
                    status = ""
                } catch {
                    status = L10n.tr("Проверьте пароль и выберите зашифрованную копию настроек.")
                }
            }
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [settingsType]
        panel.nameFieldStringValue = "Lenta-settings." + LocalSettingsArchive.fileExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let snapshot = SettingsSnapshot(model: model)
        loading = true
        Task {
            defer { loading = false }
            do {
                try await LocalSettingsArchive.export(snapshot, to: url, password: value)
                status = L10n.tr("Файл настроек сохранён.")
            } catch { status = error.localizedDescription }
        }
    }

    private func chooseRestore() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [settingsType, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        beginLocal(.open(url))
        // Legacy JSON is an explicit choice, never a fallback after an
        // authentication failure. Applying settings still needs confirmation.
        guard url.pathExtension.lowercased() == "json" else { return }
        clearPasswordForm()
        do { try selection.selectFile(url) }
        catch { status = L10n.tr("Файл настроек повреждён или имеет неподдерживаемую версию.") }
    }
}
