import LentaCore
import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ArchiveRestoreChoice {
    enum Source { case local(URL), cloud(CloudArchiveCopy) }
    private(set) var pending: (id: UUID, source: Source)?

    mutating func select(_ source: Source) { pending = (UUID(), source) }

    // An action can outlive the confirmation that created it, even for the same path.
    @discardableResult mutating func take(_ id: UUID) -> Source? {
        guard let current = pending, current.id == id else { return nil }
        pending = nil
        return current.source
    }
}

struct FullArchivePreferencesView: View {
    @ObservedObject var model: AppModel
    @State private var creating = false
    @State private var configuringSchedule = false
    @State private var confirmingForget = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var restoreChoice = ArchiveRestoreChoice()
    @State private var copies: [CloudArchiveCopy] = []
    @State private var task: Task<Void, Never>?

    private var busy: Bool { model.archiveBusy || task != nil }
    private var driveReady: Bool {
        !busy && model.canUseGoogleDrive && !model.sharedFolderNeedsConsent &&
            !model.syncing && !model.changingDriveLocation && !model.settingsCloudBusy
    }
    private var validPassword: Bool { password.count >= 12 && password.utf8.count <= 1024 }
    private var canCreate: Bool { !busy && validPassword && password == confirmation }
    private var canRestore: Bool { !busy && !model.syncing && !model.changingDriveLocation && validPassword }

    var body: some View {
        SettingsCard(L10n.tr("Архив истории"), icon: "archivebox", help: [
            L10n.tr("Зашифрованный файл на Mac или в Google Drive."),
            L10n.tr("Пароль резервной копии: не менее 12 символов, не более 1024 байт. Он потребуется для восстановления на другом Mac."),
            L10n.tr("История и коллекции объединятся. Настройки этого Mac сохранятся.")
        ]) {
            if configuringSchedule {
                scheduleForm
            } else if creating {
                creation
            } else if let choice = restoreChoice.pending {
                restoreForm(id: choice.id, source: choice.source)
            } else if !copies.isEmpty {
                cloudList
            } else {
                actions
            }
            if model.sharedFolderNeedsConsent, let notice = model.deviceTrustNotice {
                Label(notice, systemImage: "exclamationmark.triangle").font(.caption)
            }
            if busy {
                HStack {
                    ProgressView().controlSize(.small)
                    if let task { Button(L10n.tr("Отменить")) { task.cancel() } }
                }
            }
            if !model.archiveStatus.isEmpty {
                Text(model.archiveStatus).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let date = model.lastArchiveBackup {
                Text(L10n.tr("Последняя копия: ") + formatted(date)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .alert(L10n.tr("Забыть сохранённый пароль копий"), isPresented: $confirmingForget) {
            Button(L10n.tr("Удалить"), role: .destructive) {
                do { try model.forgetArchivePassword() } catch { model.archiveStatus = error.localizedDescription }
            }
            Button(L10n.tr("Отмена"), role: .cancel) {}
        }
    }

    private func formatted(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale))
    }

    private func description(_ title: String, _ details: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium).accessibilityAddTraits(.isHeader)
            Text(details).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var mergeDescription: some View {
        description(L10n.tr("Объединить с копией"), L10n.tr("История и коллекции объединятся. Настройки этого Mac сохранятся."))
    }

    @ViewBuilder private var actions: some View {
        PreferenceActions {
            Button(L10n.tr("Создать копию") + "…") { creating = true }
                .disabled(busy).settingsRow(L10n.tr("Создать копию"))
            Button(L10n.tr("Восстановить из файла…")) { chooseRestore() }
                .disabled(busy).accessibilityLabel(L10n.tr("Архив истории") + " · " + L10n.tr("Восстановить из файла…"))
                .settingsRow(L10n.tr("Восстановить из файла…"))
        }
        Divider()
        if model.protectedSyncState != nil { protectedDetails }
        SettingsSwitch(title: L10n.tr("Каждый день на Google Drive"), isOn: Binding(
            get: { model.automaticArchiveBackups },
            set: { enabled in
                if enabled { configuringSchedule = true }
                else { model.automaticArchiveBackups = false }
            }
        ), hint: L10n.tr("Ежедневная копия на Google Drive")).disabled(busy)
        PreferenceActions {
            Button(L10n.tr("Копии на Google Drive…")) {
                perform {
                    let found = try await model.listCloudArchives()
                    try Task.checkCancellation()
                    copies = found
                    if copies.isEmpty && model.archiveStatus.isEmpty {
                        model.archiveStatus = L10n.tr("Резервных копий пока нет.")
                    }
                }
            }.disabled(!driveReady).settingsRow(L10n.tr("Копии на Google Drive…"))
        }
        if !model.canUseGoogleDrive {
            Text(L10n.tr("Подключите Google Drive.")).font(.caption).foregroundStyle(.secondary)
        }
        Divider()
        Button { confirmingForget = true } label: {
            PreferenceActionLabel(title: L10n.tr("Забыть сохранённый пароль копий"))
        }.buttonStyle(.borderless).font(.callout).disabled(busy).settingsRow(L10n.tr("Забыть сохранённый пароль копий"))
    }

    private var passwordField: some View {
        SecureField(L10n.tr("Пароль копии (не менее 12 символов)"), text: $password)
            .textFieldStyle(.roundedBorder).disabled(busy)
    }

    @ViewBuilder private var newPasswordFields: some View {
        passwordField
        SecureField(L10n.tr("Повторите пароль для экспорта"), text: $confirmation).textFieldStyle(.roundedBorder).disabled(busy)
        if !confirmation.isEmpty && password != confirmation {
            Text(L10n.tr("Пароли не совпадают.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var protectedDetails: some View {
        Text(L10n.tr("На диске сохраняется полный архив. В защищённую копию на Google Drive входят только записи, созданные на этом Mac после подключения к группе. Для восстановления нужны пароль и Mac, у которого уже есть доступ к копии."))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var creation: some View {
        if model.protectedSyncState != nil {
            Text(L10n.tr("Создать копию")).fontWeight(.medium).accessibilityAddTraits(.isHeader)
            protectedDetails
        } else {
            description(L10n.tr("Создать копию"), L10n.tr("История, изображения, избранное, коллекции и настройки в одном зашифрованном файле. Пароль восстановления независим от ключа этого Mac; сохраните его отдельно. Токены Google и приватные ключи в файл не попадают."))
        }
        newPasswordFields
        PreferenceActions {
            Button(L10n.tr("На этом Mac…")) { chooseExport() }.disabled(!canCreate)
            Button("Google Drive") {
                let value = password.isEmpty ? nil : password
                perform {
                    try await model.saveArchiveToDrive(password: value)
                    creating = false
                }
            }.disabled(!driveReady || !(canCreate || (password.isEmpty && confirmation.isEmpty && model.automaticArchiveBackups)))
            Button(L10n.tr("Отмена")) { clearPassword(); creating = false }.disabled(busy)
        }
        if !model.canUseGoogleDrive {
            Text(L10n.tr("Подключите Google Drive.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var scheduleDetails: String {
        if model.protectedSyncState != nil {
            return L10n.tr("При работающей Lenta копии создаются раз в сутки без автоматической очистки. Пароль хранится зашифрованным на этом Mac. Сохраните его отдельно.")
        }
        return L10n.tr("После включения пароль хранится зашифрованным только на этом Mac. Сохраните его отдельно: он не восстанавливается из Google. Копия создаётся раз в сутки при работающей Lenta; храним последние три полные копии каждого Mac.")
    }

    @ViewBuilder private var scheduleForm: some View {
        description(L10n.tr("Ежедневная копия на Google Drive"), scheduleDetails)
        if model.protectedSyncState != nil { protectedDetails }
        if !model.canUseGoogleDrive {
            Text(L10n.tr("Подключите Google Drive.")).font(.caption).foregroundStyle(.secondary)
        }
        newPasswordFields
        PreferenceActions {
            Button(L10n.tr("Сохранить")) {
                guard canCreate else { return }
                do {
                    try model.configureArchivePassword(password)
                    model.automaticArchiveBackups = true
                    clearPassword()
                    configuringSchedule = false
                } catch { model.archiveStatus = error.localizedDescription }
            }.disabled(!canCreate)
            Button(L10n.tr("Отмена")) { clearPassword(); configuringSchedule = false }
        }
    }

    @ViewBuilder private var cloudList: some View {
        mergeDescription
        Button(L10n.tr("Отмена")) { copies.removeAll() }
        ForEach(copies.prefix(30)) { copy in
            HStack {
                VStack(alignment: .leading) {
                    Text(copy.index.device)
                    if ProtectedCloudBackups.contains(copy.id) {
                        Text(L10n.tr("Защищённая копия")).foregroundStyle(.secondary)
                    }
                    Text(formatted(copy.index.createdAt)).foregroundStyle(.secondary)
                }.font(.caption)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(copy.index.bytes), countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L10n.tr("Выбрать копию…")) {
                    restoreChoice.select(.cloud(copy))
                    copies.removeAll()
                }.disabled(!driveReady)
            }
        }
    }

    @ViewBuilder private func restoreForm(id: UUID, source: ArchiveRestoreChoice.Source) -> some View {
        switch source {
        case .local(let url):
            Text(L10n.tr("Объединить с копией")).fontWeight(.medium).accessibilityAddTraits(.isHeader)
            Text(L10n.tr("Объединить историю и коллекции из «{0}»? Удалённые записи не возвращаются. Текущие настройки и подключение Google сохранятся.",
                         arguments: [url.lastPathComponent])).font(.callout)
        case .cloud(let copy):
            mergeDescription
            if ProtectedCloudBackups.contains(copy.id) { Text(L10n.tr("Защищённая копия")).font(.caption) }
            Text(L10n.tr("Объединить историю и коллекции из копии {0} от {1}?",
                         arguments: [copy.index.device, formatted(copy.index.createdAt)])).font(.callout)
            if !model.canUseGoogleDrive { Text(L10n.tr("Подключите Google Drive.")).font(.caption) }
        }
        passwordField
        PreferenceActions {
            Button(L10n.tr("Объединить")) { beginRestore(id) }.disabled(!canRestore || !sourceAvailable(source))
            Button(L10n.tr("Отмена")) { restoreChoice.take(id); clearPassword() }.disabled(busy)
        }
    }

    private func sourceAvailable(_ source: ArchiveRestoreChoice.Source) -> Bool {
        if case .cloud = source { return driveReady }
        return true
    }

    private func clearPassword() {
        password = ""
        confirmation = ""
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        task = Task { @MainActor in
            defer { clearPassword(); task = nil }
            do { try await operation() }
            catch { model.archiveStatus = error.localizedDescription }
        }
    }

    private func chooseExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.data]
        panel.nameFieldStringValue = "Lenta-history.lentabackup"
        guard panel.runModal() == .OK, let url = panel.url, canCreate else { return }
        let value = password
        perform {
            try await model.exportArchive(to: url, password: value)
            creating = false
        }
    }

    private func chooseRestore() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        restoreChoice.select(.local(url))
    }

    private func beginRestore(_ id: UUID) {
        guard canRestore, let choice = restoreChoice.pending, choice.id == id, sourceAvailable(choice.source),
              let source = restoreChoice.take(id) else { return }
        let value = password
        perform {
            do {
                switch source {
                case .local(let url): try await model.restoreArchive(from: url, password: value)
                case .cloud(let copy): try await model.restoreCloudArchive(copy, password: value)
                }
            } catch {
                // A failed password can be retried, but the original confirmation is spent.
                if !Task.isCancelled { restoreChoice.select(source) }
                throw error
            }
        }
    }
}
