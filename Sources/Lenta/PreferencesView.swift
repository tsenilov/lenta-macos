import LentaCore
import AppKit
import SwiftUI

struct PreferencesView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var style: ThemeAppearance { ThemeAppearance(theme: model.theme, scheme: scheme, contrast: contrast) }

    enum Page: String, CaseIterable { case general = "Основные", sync = "Синхронизация", privacy = "Приватность", mouse = "Мышь", keyboard = "Клавиши", data = "Данные и копии", updates = "Обновления" }
    @ObservedObject var model: AppModel
    @ObservedObject var auth: GoogleOAuth
    @State var page: Page = .general
    var showPasteOptions = false
    @State var startGoogleSignIn = false
    @State private var deviceNameDraft = ""
    @State private var message = ""
    @State private var isError = false
    @State private var showingStorage = false
    @State private var confirmCleanup = false
    @State private var keyboardError: (action: ShortcutAction, message: String)?
    @State private var retention = RetentionSelection()
    @State private var settingsQuery = ""
    @State private var confirmingProtectedCreation = false
    @State private var joiningProtectedGroup = false
    @State private var protectedGroupCode = ""
    @State private var pendingProtectedRemoval: CloudTrustV2.Device?
    @State private var confirmingProtectedRemoval = false
    @State private var jump: SettingsDestination.Jump?
    @State private var availableRows: [Page: Set<SettingsDestination.Row>] = [:]
    @FocusState private var finding: Bool

    var body: some View {
        VStack(spacing: 0) {
            if page != .sync, let recovery = model.googleRecoveryRequired {
                googleRecoveryBanner(recovery)
            }
            if !message.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? .orange : .green)
                    Text(message).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { message = "" } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help(L10n.tr("Закрыть")).accessibilityLabel(L10n.tr("Закрыть"))
                }.padding(12).background(isError ? Color.orange.opacity(0.08) : Color.green.opacity(0.08))
            }
            HStack(spacing: 0) {
                sidebar
                Divider()
                detailPane
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 560, minHeight: 500)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(style.canvas.overlay(Color.primary.opacity(model.theme == .system ? (scheme == .dark ? 0.025 : 0.032) : 0)))
        .tint(model.theme == .system ? nil : style.accent)
        .environment(\.settingsTheme, model.theme)
        .environment(\.locale, L10n.locale)
        .onAppear {
            deviceNameDraft = model.deviceName
            if showPasteOptions {
                reveal(SettingsDestination(page: .general, heading: L10n.tr("Автовставка"), label: L10n.tr("Диагностика доступа")))
            }
            guard startGoogleSignIn else { return }
            startGoogleSignIn = false
            if page == .sync, auth.configured, !auth.connected { connectGoogle() }
        }
        .onReceive(model.shortcuts.objectWillChange) { model.objectWillChange.send() }
        .onReceive(model.$error) { error in if let error { feedback(error, error: true) } }
        .sheet(isPresented: $showingStorage) { StorageManagementView(model: model) }
    }

    // Conditional actions may be hidden (for example, when signed out).
    // Only the rows currently rendered can receive the highlight.
    private var destination: SettingsDestination? {
        guard var target = jump?.target, target.page == page else { return nil }
        if target.page == .sync, target.heading == L10n.tr("Защищённая синхронизация"), !auth.connected {
            return SettingsDestination(page: .sync, heading: "Google Drive", label: "Google Drive")
        }
        if let row = target.rowID, availableRows[page]?.contains(row) != true { target.row = nil }
        return target
    }

    private struct ScrollRequest: Equatable {
        let jump: SettingsDestination.Jump
        let heading: String
        let row: SettingsDestination.Row?
    }

    private var detailPane: some View {
        let renderedPage = page
        let request = jump.flatMap { jump in
            destination.map { ScrollRequest(jump: jump, heading: $0.heading, row: $0.rowID) }
        }
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.tr(page.rawValue))
                        .font(model.theme.typeface(21, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    switch page {
                    case .general: general
                    case .sync: synchronization
                    case .privacy: privacy
                    case .mouse: MousePreferencesView(mouse: model.mouse, permission: model.pastePermission)
                    case .keyboard: keyboard
                    case .data:
                        storage
                        FullArchivePreferencesView(model: model)
                        BackupPreferencesView(model: model)
                    case .updates: UpdatePreferencesView(updater: model.updates)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 24)
                    .background(ThinScrollbars(identifier: "lenta.settings.content", mouse: model.mouse))
            }
            .onPreferenceChange(SettingsRowsKey.self) { availableRows[renderedPage] = $0 }
            .environment(\.settingsHighlight, destination)
            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            .onAppear { if page == .general { model.refreshClipboardAccess() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if page == .general { model.refreshClipboardAccess() }
            }
            // A new page can report its rows after the first layout pass.
            // Repeat the scroll if the destination resolves from heading to row.
            .task(id: request) {
                guard let request, request.jump.target.page == page else { return }
                // A row preference may arrive before AppKit lays out a new
                // scroll document. Retry once on the same request after layout.
                for delay in [Duration.zero, .milliseconds(80)] {
                    if delay == .zero { await Task.yield() }
                    else { try? await Task.sleep(for: delay) }
                    guard !Task.isCancelled, jump == request.jump,
                          destination?.rowID == request.row, destination?.heading == request.heading else { return }
                    if let row = request.row {
                        reader.scrollTo(row, anchor: .center)
                    } else {
                        reader.scrollTo(request.heading, anchor: .top)
                    }
                }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled, jump == request.jump { jump = nil }
            }
        }.id(renderedPage)
    }

    private func reveal(_ target: SettingsDestination) {
        settingsQuery = ""
        finding = false
        if target.page != page { availableRows[target.page] = nil }
        page = target.page
        jump = .init(target: target)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                BrandMark(size: 28)
                Text("Lenta").font(model.theme.typeface(17, weight: .semibold))
            }.padding(.horizontal, 8).padding(.bottom, 8)
            SettingsFindField(query: $settingsQuery, focused: $finding, manualOrder: !model.historyOrder.isEmpty,
                              icon: pageIcon, reveal: reveal)
            if settingsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollView {
                    pages
                }.scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 16)
        .frame(width: 178).frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.029))
    }

    private var pages: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Page.allCases, id: \.self) { item in
                if item == .mouse || item == .data { Divider().padding(.vertical, 6) }
                Button { jump = nil; finding = false; page = item } label: {
                    HStack(spacing: 8) {
                        Image(systemName: pageIcon(item)).frame(width: 17).accessibilityHidden(true)
                            .foregroundStyle(page == item ? style.accent : Color.secondary)
                        Text(L10n.tr(item.rawValue)).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(model.theme.typeface(13, weight: page == item ? .semibold : .regular))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9).padding(.vertical, 9)
                    .background(page == item ? style.accent.opacity(style.increased ? 0.26 : 0.14) : Color.clear,
                                in: RoundedRectangle(cornerRadius: model.theme.controlRadius))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(page == item ? .isSelected : [])
            }
        }
    }

    private var googleBusy: Bool {
        model.syncing || model.changingDriveLocation || model.archiveBusy || model.settingsCloudBusy ||
        model.onboardingDriveFolder || auth.signingIn || model.reconnectingGoogleDrive
    }


    private func googleRecoveryTitle(_ scope: GoogleOAuth.RecoveryScope) -> String {
        switch scope {
        case .account: return L10n.tr("Требуется повторный вход")
        case .folder: return L10n.tr("Требуется доступ к папке")
        }
    }

    private func googleRecoveryInstructions(_ scope: GoogleOAuth.RecoveryScope) -> String {
        switch scope {
        case .account: return L10n.tr("Выберите прежний Google-аккаунт и подтвердите доступ. Локальная история сохранена.")
        case .folder: return L10n.tr("Выберите прежний Google-аккаунт и ту же папку Google Drive. Локальная история сохранена.")
        }
    }

    private func googleRecoveryBanner(_ scope: GoogleOAuth.RecoveryScope) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 8) {
                Text("Google Drive · " + googleRecoveryTitle(scope)).font(.callout.weight(.medium))
                Text(googleRecoveryInstructions(scope)).font(.caption).fixedSize(horizontal: false, vertical: true)
                Button { reconnectGoogle() } label: { PreferenceActionLabel(title: L10n.tr("Восстановить доступ к Google Drive…")) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(googleBusy || model.temporaryStorage)
            }
            Spacer(minLength: 0)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.08))
    }

    @ViewBuilder private var googleConnectionStatus: some View {
        if auth.signingIn || model.reconnectingGoogleDrive {
            Label(L10n.tr("Ожидаем подтверждение в браузере"), systemImage: "cloud").foregroundStyle(.secondary)
        } else if model.temporaryStorage || auth.signInBlock != nil || auth.needsFreshSignIn {
            Label(L10n.tr("Не подключён"), systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
        } else if let recovery = model.googleRecoveryRequired {
            Label(googleRecoveryTitle(recovery), systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
        } else if auth.connected {
            Label(L10n.tr("Подключён"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Label(L10n.tr("Не подключён"), systemImage: "cloud").foregroundStyle(.secondary)
        }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(L10n.tr("Запуск и запись"), icon: "power", help: [
                L10n.tr("При входе в систему Lenta запускается в строке меню без открытия истории. Автозапуск можно отключить отдельно на каждом Mac."),
                L10n.tr("Пауза останавливает запись новых карточек. Скопированное во время паузы не попадёт в историю."),
                L10n.tr("Сохранять повторные копии отдельно") + ". " + L10n.tr("Если выключить, повторное копирование поднимет прежнюю карточку в начало истории. Если включить, появится ещё одна карточка.")
            ]) {
                LoginItemPreference().settingsRow(L10n.tr("Запускать Lenta при входе в систему"))
                Divider()
                recording
                Divider()
                SettingsSwitch(title: L10n.tr("Сохранять повторные копии отдельно"), isOn: $model.keepDuplicates)
            }
            SettingsCard(L10n.tr("Вид панели"), icon: "rectangle.bottomthird.inset.filled", help: L10n.tr("Задержите указатель в выбранном углу, чтобы открыть ленту. Задержка помогает избежать случайных открытий.")) {
                SettingsSwitch(title: L10n.tr("Показывать левое меню"), isOn: Binding(
                    get: { !model.sidebarCollapsed }, set: { model.sidebarCollapsed = !$0 }
                ))
                Divider()
                let height = L10n.tr("{0}% экрана", arguments: [String(Int(model.panelHeightFraction * 100))])
                HStack {
                    Text(L10n.tr("Высота панели"))
                    Spacer()
                    Text(height)
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                HStack {
                    Slider(value: $model.panelPercent, in: 25...50).accessibilityLabel(L10n.tr("Высота панели")).accessibilityValue(height)
                        .settingsRow(L10n.tr("Высота панели"))
                    Button { model.resetPanelSize() } label: { Image(systemName: "arrow.counterclockwise") }
                        .help(L10n.tr("Размер по умолчанию")).accessibilityLabel(L10n.tr("Размер по умолчанию")).settingsRow(L10n.tr("Размер по умолчанию"))
                }
                Divider()
                HotCornerPreferences(model: model)
            }
            SettingsCard(L10n.tr("Внешний вид"), icon: "paintpalette", help: L10n.tr("Язык изменится после перезапуска. Тема применяется сразу.")) {
                PreferenceControl(title: L10n.tr("Тема")) {
                    ThemePreferences(theme: $model.theme)
                }
                Divider()
                PreferenceControl(title: L10n.tr("Язык интерфейса")) {
                    Picker(L10n.tr("Язык интерфейса"), selection: $model.interfaceLanguage) {
                        Text(L10n.tr("Системный")).tag("system")
                        ForEach(L10n.Language.allCases) { language in
                            Text(language.nativeName).tag(language.rawValue)
                        }
                    }.labelsHidden()
                }
                if model.interfaceLanguage != L10n.preferenceAtLaunch {
                    caption(L10n.tr("Перезапустите Lenta, чтобы применить язык."))
                    Button(L10n.tr("Перезапустить Lenta")) { model.pastePermission.restartApplication() }
                }
            }
            SettingsCard(L10n.tr("Автовставка"), icon: "doc.on.clipboard", help: [
                L10n.tr("Без разрешения на автовставку карточка всё равно копируется. Вставьте её вручную с помощью ⌘V.")
            ] + (PastePermission.usesScopedAccess ? [
                L10n.tr("В macOS откройте «Обход защиты системы и приложений» → + → Lenta → «Обойти защиту системы». Это разрешит Ленте управлять всеми приложениями."),
                L10n.tr("По умолчанию macOS предлагает «Только по запросу». Для автовставки без повторных запросов выберите «Всегда» только для нужного приложения.")
            ] : [])) {
                PastePreferencesView(permission: model.pastePermission, inspected: showPasteOptions)
            }
            if !model.historyOrder.isEmpty {
                SettingsCard(L10n.tr("История"), icon: "clock", help: L10n.tr("Ручной порядок сохраняется при переключении сортировки. Новые записи появляются первыми.")) {
                    PreferenceActions {
                        Button(L10n.tr("Показывать историю по новизне")) { model.resetHistoryOrder() }.settingsRow(L10n.tr("Показывать историю по новизне"))
                        Button(L10n.tr("Вернуть мою сортировку")) { model.restoreManualOrder(in: "История") }.settingsRow(L10n.tr("Вернуть мою сортировку"))
                    }
                }
            }
        }
    }

    @ViewBuilder private var recording: some View {
        Toggle(isOn: Binding(get: { !model.paused }, set: { if $0 == model.paused { model.toggleRecording() } })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.tr("Записывать историю"))
                if let deadline = model.pauseUntil {
                    caption(L10n.tr("Пауза до ") + deadline.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.locale)))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch)
        .help(L10n.tr("Пауза останавливает запись новых карточек. Скопированное во время паузы не попадёт в историю."))
        .accessibilityLabel(L10n.tr("Записывать историю"))
        .accessibilityHint(model.pauseUntil.map {
            L10n.tr("Пауза до ") + $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.locale))
        } ?? "")
        .settingsRow(L10n.tr("Записывать историю"))
        if model.clipboardAccessDenied {
            caption(L10n.tr("macOS запретила чтение буфера обмена. Разрешите его в настройках приватности."))
            Button(L10n.tr("Открыть разрешения macOS")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        if let failure = model.storageWarning ?? model.fatalError {
            Text(failure).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            Button(L10n.tr("Повторить сохранение на диск")) {
                Task { @MainActor in
                    if await model.retryStorage() { feedback(L10n.tr("Локальное хранилище доступно. Можно начать запись.")) }
                    else { feedback(model.fatalError ?? L10n.tr("Не удалось открыть хранилище."), error: true) }
                }
            }
        }
        if model.temporaryStorage {
            caption(L10n.tr("Временные записи исчезнут после выхода. Нажмите «Повторить сохранение на диск» после восстановления доступа к папке Lenta."))
        }
    }

    private var retentionHelp: String {
        L10n.tr("Срок отсчитывается от последнего использования. Избранное, закреплённые карточки и обычные коллекции защищены. Автоочистка удаляет карточки без корзины. Удаление передаётся при синхронизации.")
    }

    private var storage: some View {
        SettingsCard(L10n.tr("Хранение на этом Mac"), icon: "clock.arrow.circlepath", help: [
            retentionHelp,
            L10n.tr("Очистить историю сейчас") + " — " + L10n.tr("Удаление синхронизируется. На этом Mac записи останутся в корзине на 7 дней.")
        ]) {
            PreferenceControl(title: L10n.tr("Хранить историю")) {
                Picker(L10n.tr("Хранить историю"), selection: Binding(
                    get: { retention.pending?.days ?? model.retentionDays },
                    set: { days in
                        confirmCleanup = false
                        retention.select(days, for: model)
                    }
                )) {
                    Text(L10n.tr("Бессрочно")).tag(0); Text(L10n.tr("Сутки")).tag(1); Text(L10n.tr("Неделю")).tag(7)
                    Text(L10n.tr("Месяц")).tag(30); Text(L10n.tr("Три месяца")).tag(90); Text(L10n.tr("Год")).tag(365)
                }.labelsHidden()
            }
            Divider()
            PreferenceControl(title: L10n.tr("Лимит обычной истории")) {
                HistoryLimitPicker(model: model).labelsHidden().disabled(retention.pending != nil || confirmCleanup)
            }
            if let pending = retention.pending {
                Text(L10n.tr("Под удаление могут попасть записи этого Mac ({0}). Избранное и коллекции сохранятся.",
                             arguments: [String(pending.count)])).font(.callout).fixedSize(horizontal: false, vertical: true)
                caption(retentionHelp)
                PreferenceActions {
                    Button(L10n.tr("Сократить срок хранения"), role: .destructive) {
                        retention.confirm(pending, for: model)
                    }
                    Button(L10n.tr("Отмена")) { retention.cancel() }.keyboardShortcut(.cancelAction)
                }
            } else {
                Divider()
                if confirmCleanup {
                    caption(L10n.tr("Удалить всю обычную историю этого Mac? Избранное и коллекции сохранятся."))
                    caption(L10n.tr("Удаление синхронизируется. На этом Mac записи останутся в корзине на 7 дней."))
                    PreferenceActions {
                        Button(L10n.tr("Удалить историю"), role: .destructive) { model.requestPruneHistory(all: true); confirmCleanup = false }
                        Button(L10n.tr("Отмена")) { confirmCleanup = false }.keyboardShortcut(.cancelAction)
                    }
                } else {
                    PreferenceControl(title: L10n.tr("Обычные записи")) {
                        Button(L10n.tr("Очистить") + "…", role: .destructive) { confirmCleanup = true }
                            .foregroundStyle(.red).accessibilityLabel(L10n.tr("Очистить историю сейчас"))
                    }
                }
            }
            Divider()
            PreferenceControl(title: L10n.tr("Управление диском")) {
                Button(L10n.tr("Место на диске и корзина…")) { showingStorage = true }
            }
            if let status = model.cleanupStatus { caption(status) }
        }.onDisappear { retention.cancel(); confirmCleanup = false }
    }

    @ViewBuilder private var driveAction: some View {
        if auth.signingIn || model.reconnectingGoogleDrive {
            HStack {
                ProgressView().controlSize(.small)
                if auth.signingIn { Button(L10n.tr("Отменить вход")) { auth.cancelSignIn() } }
            }
        } else if model.changingDriveLocation {
            HStack {
                ProgressView().controlSize(.small)
                Button(L10n.tr("Отменить перенос")) { model.cancelDriveMigration() }.disabled(model.committingDriveLocation)
            }
        } else if model.temporaryStorage {
            caption(L10n.tr("Вход в Google недоступен, пока Лента использует временное хранилище."))
        } else if let block = auth.signInBlock {
            caption(block.message)
        } else if let recovery = model.googleRecoveryRequired {
            caption(googleRecoveryInstructions(recovery))
            Button { reconnectGoogle() } label: { PreferenceActionLabel(title: L10n.tr("Восстановить доступ к Google Drive…")) }
                .buttonStyle(.borderedProminent).disabled(googleBusy || model.temporaryStorage)
        } else if auth.connected {
            if model.sharedFolderNeedsConsent {
                Button(L10n.tr("Доверять этой папке")) { Task { await model.approveSharedFolder() } }
                    .buttonStyle(.borderedProminent).disabled(googleBusy || model.temporaryStorage).settingsRow(L10n.tr("Доверять этой папке"))
            } else if let pending = model.pendingDriveLocation, pending.folderID != nil {
                Button { Task { await model.chooseDriveFolder(join: true) } } label: {
                    PreferenceActionLabel(title: L10n.tr("Подключить «{0}» на этом Mac…", arguments: [pending.name]))
                }.buttonStyle(.borderedProminent).disabled(googleBusy)
            } else {
                Button(model.syncing ? L10n.tr("Обмен…") : L10n.tr("Синхронизировать сейчас")) { Task { await model.synchronize() } }
                    .buttonStyle(.borderedProminent).disabled(googleBusy).settingsRow(L10n.tr("Синхронизировать сейчас"))
            }
        } else if auth.configured {
            if auth.needsFreshSignIn {
                caption(L10n.tr("Войдите снова в прежний Google-аккаунт. Локальная история сохранена."))
            }
            Button { connectGoogle() } label: { PreferenceActionLabel(title: L10n.tr("Войти через Google")) }
                .buttonStyle(.borderedProminent).disabled(googleBusy || model.temporaryStorage).settingsRow(L10n.tr("Войти через Google"))
        } else {
            Link(destination: URL(string: "https://github.com/tsenilov/lenta/releases/latest")!) {
                PreferenceActionLabel(title: L10n.tr("Для входа через Google установите официальную версию Ленты."))
            }
        }
    }

    private var trustWarning: some View {
        caption(L10n.tr("Сверяйте коды на обоих Mac. Старые версии могут выдавать ключи автоматически."))
    }

    private func pairingControls(_ review: AppModel.PairingReview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.tr("Код этого Mac")).font(.caption).foregroundStyle(.secondary)
            Text(AppModel.PairingReview.code(review.ownID)).font(.body.monospaced()).textSelection(.enabled)
            if !review.pending.isEmpty {
                ForEach(review.pending, id: \.self) { peer in
                    VStack(alignment: .leading, spacing: 4) {
                        Divider()
                        Text(AppModel.PairingReview.code(peer)).font(.body.monospaced()).textSelection(.enabled)
                        Button(L10n.tr("Разрешить доступ к истории")) {
                            let alert = NSAlert()
                            alert.messageText = L10n.tr("Разрешить доступ к истории")
                            alert.informativeText = AppModel.PairingReview.code(peer) + "\n\n" +
                                L10n.tr("Сверяйте коды на обоих Mac. Старые версии могут выдавать ключи автоматически.")
                            alert.addButton(withTitle: L10n.tr("Отмена"))
                            alert.addButton(withTitle: L10n.tr("Разрешить доступ к истории"))
                            if alert.runModal() == .alertSecondButtonReturn {
                                Task { await model.approvePeer(peer, review: review) }
                            }
                        }.disabled(googleBusy || model.temporaryStorage)
                    }
                }
            }
        }
    }

    private var sharedSettings: some View {
        SettingsCard(L10n.tr("Настройки"), icon: "slider.horizontal.3", help: [
            L10n.tr("При подключении Lenta применит настройки из Google Drive. Выключите, чтобы настроить этот Mac отдельно."),
            L10n.tr("Без подключения к Google Drive настройки хранятся на этом Mac.")
        ]) {
            Toggle(isOn: Binding(get: { model.sharesSettings }, set: model.setSharesSettings)) {
                Text(L10n.tr("Общие настройки на всех Mac"))
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel(L10n.tr("Общие настройки на всех Mac"))
            .accessibilityIdentifier("lenta.settings.shared")
            .settingsRow(L10n.tr("Общие настройки на всех Mac"))
            if !model.sharesSettings {
                caption(L10n.tr("Настройки этого Mac не передаются другим устройствам."))
            }
            if let error = model.settingsSyncError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var deviceName: some View {
        TextField(L10n.tr("Имя этого Mac"), text: $deviceNameDraft)
            .textFieldStyle(.roundedBorder).accessibilityLabel(L10n.tr("Имя этого Mac"))
            .help(deviceNameDraft)
    }

    private var canConfigureDrive: Bool {
        model.canUseGoogleDrive || (!auth.connected && auth.configured)
    }

    @ViewBuilder private var driveDetails: some View {
        Group {
            SettingsCard(L10n.tr("Имя этого Mac"), icon: "laptopcomputer") {
                VStack(alignment: .trailing, spacing: 8) {
                    deviceName
                    Button(L10n.tr("Сохранить имя Mac")) {
                        do {
                            try model.saveDeviceName(deviceNameDraft)
                            deviceNameDraft = model.deviceName
                            feedback(L10n.tr("Имя сохранено."))
                            if model.canUseGoogleDrive { Task { await model.synchronize() } }
                        } catch { feedback(error.localizedDescription, error: true) }
                    }.disabled(googleBusy || model.sharedFolderNeedsConsent || deviceNameDraft == model.deviceName)
                    .settingsRow(L10n.tr("Сохранить имя Mac"))
                }
            }
            SettingsCard(L10n.tr("Папка Google Drive"), icon: "folder", help: L10n.tr("Выберите папку в браузере. Lenta запросит доступ к выбранной папке, скопирует свои файлы и проверит перенос. Исходное хранилище не удаляется. На остальных Mac нужна Lenta 0.3.0 и выбор той же папки; перед переносом закройте Lenta на них.")) {
                if model.canUseGoogleDrive {
                    Label(model.driveLocation.name, systemImage: model.driveLocation.folderID == nil ? "folder.badge.gearshape" : "folder")
                        .fixedSize(horizontal: false, vertical: true)
                    if let id = model.driveLocation.folderID, let url = URL(string: "https://drive.google.com/drive/folders/\(id)") {
                        Link(L10n.tr("Открыть папку в Google Drive"), destination: url)
                    }
                    Button { Task { await model.chooseDriveFolder() } } label: {
                        PreferenceActionLabel(title: L10n.tr("Синхронизировать конкретную папку…"))
                    }.disabled(googleBusy).settingsRow(L10n.tr("Синхронизировать конкретную папку…"))
                    if model.pendingDriveLocation?.folderID != nil && !model.sharedFolderNeedsConsent {
                        Button(L10n.tr("Синхронизировать сейчас")) { Task { await model.synchronize() } }.disabled(googleBusy)
                    }
                } else {
                    caption(L10n.tr("По умолчанию — скрытая служебная папка, вне «Моего диска»."))
                    Button { connectGoogle(selectFolder: true) } label: { PreferenceActionLabel(title: L10n.tr("Подключить с выбором папки…")) }
                        .disabled(googleBusy || model.temporaryStorage).settingsRow(L10n.tr("Подключить с выбором папки…"))
                }
                if auth.connected, !model.sharedFolderNeedsConsent, model.pairingReview == nil { trustWarning }
            }.disabled(!canConfigureDrive)
        }
    }

    private var drivePreferences: some View {
        SettingsCard("Google Drive", icon: "arrow.triangle.2.circlepath", help: [
            L10n.tr("В ленте: «История» — текущий Mac, «Избранное» — общее, ниже — остальные Mac с их историей. Обмен каждые 20–300 секунд, пока Lenta работает. Без интернета записи сохраняются локально и передаются после подключения."),
            L10n.tr("Подтвердите обмен ключами на обоих Mac.")
        ]) {
            googleConnectionStatus
            if auth.connected {
                if let notice = model.deviceTrustNotice {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if model.sharedFolderNeedsConsent || model.pairingReview != nil { trustWarning }
                if let review = model.pairingReview { pairingControls(review) }
                if let warning = model.journalWarning {
                    Label(warning, systemImage: "externaldrive.badge.exclamationmark")
                        .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                Text(model.status).font(.caption).textSelection(.enabled)
                if !model.migrationStatus.isEmpty { Text(model.migrationStatus).font(.caption).textSelection(.enabled) }
            }
            driveAction
            if auth.connected && !auth.signingIn && !model.reconnectingGoogleDrive {
                Divider()
                PreferenceActions {
                    if model.canUseGoogleDrive {
                        Button { reconnectGoogle() } label: { PreferenceActionLabel(title: L10n.tr("Переподключить Google Drive…")) }
                            .disabled(googleBusy || model.temporaryStorage).settingsRow(L10n.tr("Переподключить Google Drive…"))
                    }
                    googleDisconnectButton.settingsRow(L10n.tr("Отключить"))
                }
            }
        }
    }

    private var synchronization: some View {
        VStack(alignment: .leading, spacing: 16) {
            drivePreferences
            if auth.connected { protectedDrivePreferences }
            sharedSettings
            driveDetails.disabled(auth.signingIn || model.reconnectingGoogleDrive)
            deviceStorage
        }
    }

    private var protectedDrivePreferences: some View {
        SettingsCard(L10n.tr("Защищённая синхронизация"), icon: "lock.shield", help:
            L10n.tr("Google Drive доставляет зашифрованные записи и подтверждения отзыва. Каждое устройство прекращает отправку отключённому Mac и подтверждает смену ключа. Офлайн-устройства подтвердят переход после подключения.")) {
            if let state = model.protectedSyncState {
                VStack(alignment: .leading, spacing: 4) {
                    caption(L10n.tr("Код группы"))
                    Text(state.group.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                }.settingsRow(L10n.tr("Код группы"))
                ForEach(state.trusted, id: \.id) { device in
                    HStack {
                        Text(protectedDeviceLabel(device))
                        Spacer()
                        Button(L10n.tr("Отозвать доступ"), role: .destructive) {
                            pendingProtectedRemoval = device
                            confirmingProtectedRemoval = true
                        }
                        .disabled(googleBusy)
                    }
                }
                ForEach(state.candidates) { peer in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(protectedDeviceLabel(peer.device))
                            if let fingerprint = peer.fingerprint {
                                Text(fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }
                        Spacer()
                        if peer.request == nil {
                            Button(L10n.tr("Предложить сопряжение")) {
                                Task { await model.proveProtectedPairing(peer) }
                            }.disabled(googleBusy)
                        } else {
                            Button(L10n.tr("Код совпадает")) {
                                Task { await model.approveProtectedPeer(peer) }
                            }.disabled(googleBusy)
                        }
                    }
                }
                if state.pending > 0 {
                    caption(L10n.tr("Ожидают подтверждения: {0}",
                                    arguments: [state.waitingFor.map(protectedDeviceLabel).joined(separator: ", ")]))
                } else if state.confirmed > 0 {
                    caption(L10n.tr("Все известные устройства подтвердили отзыв."))
                }
            } else if joiningProtectedGroup {
                caption(protectedSyncIntro)
                TextField(L10n.tr("Код группы"), text: $protectedGroupCode)
                    .textFieldStyle(.roundedBorder).disabled(googleBusy).settingsRow(L10n.tr("Код группы"))
                PreferenceActions {
                    Button(L10n.tr("Подключиться к группе")) {
                        guard let group = UUID(uuidString: protectedGroupCode.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
                        Task {
                            if await model.joinProtectedSync(group: group) {
                                joiningProtectedGroup = false
                                protectedGroupCode = ""
                            }
                        }
                    }.disabled(googleBusy || !model.canUseGoogleDrive || UUID(uuidString: protectedGroupCode.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
                        .settingsRow(L10n.tr("Подключиться к группе"))
                    Button(L10n.tr("Отмена")) { joiningProtectedGroup = false }.disabled(googleBusy)
                }
            } else {
                caption(L10n.tr("Если группа уже есть, подключитесь к ней на этом Mac."))
                PreferenceActions {
                    Button(L10n.tr("Подключиться к группе")) { joiningProtectedGroup = true }
                        .settingsRow(L10n.tr("Подключиться к группе"))
                    Button(L10n.tr("Создать защищённую группу")) { confirmingProtectedCreation = true }
                        .settingsRow(L10n.tr("Создать защищённую группу"))
                }.disabled(googleBusy || !model.canUseGoogleDrive)
            }
        }
        .alert(L10n.tr("Создать отдельную группу?"), isPresented: $confirmingProtectedCreation) {
            Button(L10n.tr("Отмена"), role: .cancel) {}
            Button(L10n.tr("Создать защищённую группу")) {
                Task { await model.activateProtectedSync(group: UUID()) }
            }.disabled(googleBusy || !model.canUseGoogleDrive || model.protectedSyncState != nil)
        } message: {
            Text(protectedSyncIntro)
        }
        .confirmationDialog(L10n.tr("Отозвать доступ?"), isPresented: $confirmingProtectedRemoval,
                            presenting: pendingProtectedRemoval) { device in
            Button(L10n.tr("Отозвать доступ"), role: .destructive) {
                Task { await model.revokeProtectedPeer(device) }
            }
        } message: { _ in
            Text(L10n.tr("Отозванный Mac сохранит уже скачанные данные. Лента покажет, какие устройства прекратили отправку новых записей."))
        }
    }

    private var protectedSyncIntro: String {
        L10n.tr("Прежний обмен на этом Mac прекратится. В группу попадут только новые записи этого Mac.")
    }

    private func protectedDeviceLabel(_ device: CloudTrustV2.Device) -> String {
        if let name = model.deviceStorage.first(where: { $0.id == device.historyDeviceID })?.name { return name }
        return "Mac " + device.id.prefix(4).map { String(format: "%02X", $0) }.joined()
    }

    private var deviceStorage: some View {
        SettingsCard(L10n.tr("Хранилище устройств"), icon: "externaldrive", help: L10n.tr("Скрытие меняет только меню этого Mac. Оно не удаляет историю и не отзывает доступ другого устройства. Чтобы остановить обмен на старом Mac, отключите там Google Drive.")) {
            ForEach(model.deviceStorage) { device in
                HStack {
                    Image(systemName: "laptopcomputer").foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.name).help(device.name)
                        let count = L10n.tr("{0} зап.", arguments: [String(describing: device.count)])
                        let size = String(format: L10n.tr("%.2f МБ"), locale: L10n.locale, Double(device.bytes) / 1_000_000)
                        Text(count + " · " + size).monospacedDigit().font(.callout)
                        if let seen = device.lastSeen {
                            Text(L10n.tr("Последний обмен: ") + seen.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale))).font(.caption).foregroundStyle(.secondary)
                        } else if auth.connected { Text(L10n.tr("Время обмена неизвестно")).font(.caption).foregroundStyle(.secondary) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if device.id != model.deviceID {
                        let action = device.hidden ? L10n.tr("Вернуть в боковое меню") : L10n.tr("Скрыть из бокового меню")
                        Button {
                            do { try model.setDeviceHidden(device.id,hidden:!device.hidden) } catch { feedback(error.localizedDescription,error:true) }
                        } label: { Image(systemName:device.hidden ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless).accessibilityLabel(action + " · " + device.name).help(action)
                    }
                }
            }
        }
    }

    private var googleDisconnectButton: some View {
        Button(L10n.tr("Отключить")) {
            do {
                try model.disconnectGoogleDrive()
                feedback(L10n.tr("Google Drive отключён. История сохранена на этом Mac."))
            } catch { feedback(error.localizedDescription, error: true) }
        }.disabled(googleBusy)
    }

    @ViewBuilder private var privacy: some View {
        SettingsCard(L10n.tr("Запись истории"), icon: "doc.on.clipboard", help: L10n.tr("Пауза останавливает запись новых карточек. Скопированное во время паузы не попадёт в историю.")) {
            recording
            Divider()
            SettingsSwitch(title: L10n.tr("Пропускать ключи и токены известных форматов"), isOn: $model.skipClipboardSecrets)
                .help(L10n.tr("Если в тексте найдено совпадение, вся копия останется вне истории. При ошибке выключите фильтр и скопируйте заново."))
        }
        SettingsCard(L10n.tr("Исключённые приложения"), icon: "hand.raised", help: [
            L10n.tr("Приложения из списка не добавляют записи в историю. Уже сохранённые карточки остаются."),
            L10n.tr("Источник определяется по активному приложению. При быстрой смене окон некоторые копии могут быть пропущены."),
            L10n.tr("Копии с пометкой «скрытые» или «временные» не записываются. Lenta может не распознать пароль. Добавьте нужные приложения в исключения вручную.")
        ]) {
            ExcludedApplicationsView(value: $model.excludedApps, changed: { model.saveExcludedApps() })
        }
        OCRPreferencesView(index: model.textIndex, schedule: { model.textIndex.schedule(model.library.visible) })
        spotlight
    }

    private var spotlight: some View {
        SettingsCard(L10n.tr("Поиск Spotlight"), icon: "magnifyingglass", help: L10n.tr("Spotlight ищет по названиям, фрагментам текста и ссылкам, а при включённом OCR — и по тексту на изображениях. В «Избранное» входят карточки со всех устройств. При выключении Лента запрашивает удаление своих записей из Spotlight.")) {
            // Choose the scope before consent, including when a previous choice was saved.
            PreferenceControl(title: L10n.tr("Область индексации")) {
                Menu {
                    ForEach(SpotlightScope.allCases, id: \.self) { scope in
                        Button { model.spotlightScope = scope } label: {
                            if model.spotlightScope == scope {
                                Label(spotlightScopeTitle(scope), systemImage: "checkmark")
                            } else {
                                Text(spotlightScopeTitle(scope))
                            }
                        }
                    }
                } label: {
                    Text(spotlightScopeTitle(model.spotlightScope))
                }
                .accessibilityLabel(L10n.tr("Область индексации"))
                .accessibilityValue(spotlightScopeTitle(model.spotlightScope))
            }.disabled(!model.spotlightSupported)
            SettingsSwitch(title: L10n.tr("Показывать историю в Spotlight"), isOn: $model.spotlightEnabled)
                .disabled(!model.spotlightEnabled && (!model.spotlightSupported || !model.spotlightHistoryReady))
            if !model.spotlightSupported {
                caption(L10n.tr("Spotlight недоступен на этом Mac."))
            } else if !model.spotlightHistoryReady {
                caption(L10n.tr("Поиск Spotlight приостановлен до восстановления истории."))
            } else {
                caption(L10n.tr("Индекс хранится на этом Mac."))
            }
            if let status = model.spotlightStatus {
                if model.spotlightCanRetry {
                    Label {
                        Text(status).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.callout)
                } else {
                    caption(status)
                }
            }
            if model.spotlightCanRetry {
                Button(L10n.tr("Повторить")) { model.retrySpotlight() }
                    .settingsRow(L10n.tr("Повторить"))
            }
        }
    }

    private func spotlightScopeTitle(_ scope: SpotlightScope) -> String {
        switch scope {
        case .local: return L10n.tr("Этот Mac")
        case .favorites: return L10n.tr("Избранное")
        case .allDevices: return L10n.tr("Все устройства")
        }
    }

    private func pageIcon(_ page: Page) -> String {
        switch page { case .general: return "slider.horizontal.3"; case .sync: return "arrow.triangle.2.circlepath"; case .privacy: return "hand.raised"; case .mouse: return "computermouse"; case .keyboard: return "keyboard"; case .data: return "externaldrive"; case .updates: return "arrow.down.circle" }
    }
    private var shortcutHelp: String {
        L10n.tr("Выберите сочетание и нажмите новые клавиши. Для группы 1–9 задайте сочетание с цифрой 1.")
    }

    private var keyboard: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(L10n.tr("В любом приложении"), icon: "keyboard", help: [
                shortcutHelp,
                ShortcutAction.queueNext.title + ". " + L10n.tr("Повторное нажатие вставляет следующую карточку от новых к старым.")
            ]) {
                shortcutRows(ShortcutAction.allCases.filter { $0.global })
            }
            SettingsCard(L10n.tr("В открытой ленте"), icon: "rectangle.bottomthird.inset.filled", help:
                L10n.tr("Нажмите сочетание и введите новое. Для слотов настройте модификаторы с цифрой 1 — они применятся ко всем 1–9. В умной коллекции Esc сначала снимает выделение или очищает поиск. Пробел в строке поиска остаётся пробелом.")
            ) {
                shortcutRows([.search, .preview, .sidebar], title: L10n.tr("Поиск и просмотр"))
                Divider()
                shortcutRows([.paste, .plainPaste, .slots, .plainSlots], title: L10n.tr("Вставка"))
            }
        }
    }

    @ViewBuilder private func shortcutRows(_ actions: [ShortcutAction], title: String? = nil) -> some View {
        if let title {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
        }
        ForEach(actions, id: \.self) { action in
            let binding = model.shortcuts.binding(action)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(action.title).fixedSize(horizontal: false, vertical: true)
                        .help(action == .queueNext ? L10n.tr("Повторное нажатие вставляет следующую карточку от новых к старым.") : action.title)
                    Spacer(minLength: 6)
                    if binding.code != action.initial.code || binding.modifiers != action.initial.modifiers {
                        Button {
                            do { try model.shortcuts.reset(action); keyboardError = nil }
                            catch { keyboardError = (action, error.localizedDescription) }
                        } label: { Image(systemName: "arrow.counterclockwise") }
                        .help(L10n.tr("По умолчанию") + " · " + action.initial.title)
                        .accessibilityLabel(L10n.tr("Сбросить") + " · " + action.title)
                        .buttonStyle(.plain)
                    }
                    ShortcutRecorder(value: binding) { value in
                        do { try model.shortcuts.set(value, for: action); keyboardError = nil }
                        catch { keyboardError = (action, error.localizedDescription) }
                    }.frame(width: 112, height: 25).accessibilityLabel(action.title)
                        .accessibilityValue(binding.title)
                        .help(shortcutHelp)
                }
                if let keyboardError, keyboardError.action == action {
                    Label(keyboardError.message, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }.settingsRow(action.title)
        }
    }

    private func reconnectGoogle() {
        guard auth.configured, !googleBusy, !model.temporaryStorage else { return }
        jump = nil
        page = .sync
        message = ""
        Task {
            do {
                try await model.reconnectGoogleDrive()
                guard model.googleRecoveryRequired == nil else { return }
                if model.syncFailed {
                    if let error = model.error { feedback(error, error: true) }
                } else { feedback(L10n.tr("Доступ к Google Drive восстановлен.")) }
            } catch is CancellationError {
                feedback(L10n.tr("Вход отменён или истекло время ожидания."), error: true)
            } catch { feedback(error.localizedDescription, error: true) }
        }
    }

    private func connectGoogle(selectFolder: Bool = false) {
        guard auth.configured, !googleBusy, !model.temporaryStorage else { return }
        do { try model.saveDeviceName(deviceNameDraft) }
        catch {
            reveal(SettingsDestination(page: .sync, heading: L10n.tr("Имя этого Mac"), label: L10n.tr("Имя этого Mac")))
            feedback(error.localizedDescription, error: true)
            return
        }
        message = ""
        model.migrationStatus = ""
        model.onboardingDriveFolder = selectFolder
        Task {
            defer { model.onboardingDriveFolder = false }
            do {
                try await auth.signIn()
                if selectFolder {
                    let selection = await model.chooseDriveFolder()
                    let selected = selection == .selected
                    let status = model.migrationStatus
                    if !selected && model.driveLocation.folderID == nil {
                        let failure = selection.failureMessage
                        do {
                            try auth.disconnect()
                            let disconnected = L10n.tr("Папка не выбрана. Google отключён, локальная история сохранена.")
                            feedback([failure, disconnected].compactMap { $0 }.joined(separator: "\n"), error: true)
                        } catch {
                            feedback([failure, error.localizedDescription].compactMap { $0 }.joined(separator: "\n"), error: true)
                        }
                        return
                    }
                    model.onboardingDriveFolder = false
                    feedback(selection.failureMessage ?? status, error: !selected)
                    await model.synchronize()
                } else { feedback(L10n.tr("Google Drive подключён.")); await model.synchronize() }
            }
            catch { feedback(error.localizedDescription, error: true) }
        }
    }
    private func feedback(_ value: String, error: Bool = false) { message = value; isError = error }
    private func caption(_ value: String) -> some View {
        Text(value).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

}


/// Use the full row when the localized caption and control fit, or stack the two.
struct PreferenceControl<Control: View>: View {
    let title: String
    @ViewBuilder var control: () -> Control

    var body: some View {
        PreferenceControlLayout(title: title, control: control).settingsRow(title)
    }
}

/// Dynamic app names are display labels only and must not become search destinations.
struct PreferenceControlLayout<Control: View>: View {
    let title: String
    @ViewBuilder var control: () -> Control

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
                Spacer(minLength: 0)
                control().fixedSize()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
                control().frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

/// Keep action labels readable when localized buttons no longer fit one row.
struct PreferenceActions<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content() }.fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 8) { content() }.controlSize(.small).fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) { content() }
        }
    }
}

/// Allow an individual long action to wrap when even a vertical row is narrow.
struct PreferenceActionLabel: View {
    let title: String
    var body: some View {
        Text(title).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
    }
}

/// Keep the draft out of AppModel. Setting retentionDays persists the new policy and starts cleanup.
struct RetentionSelection {
    struct Proposal: Equatable {
        let id = UUID()
        let days: Int
        let count: Int
    }
    private(set) var pending: Proposal?

    @MainActor mutating func select(_ days: Int, for model: AppModel) {
        let count = model.retentionImpact(days: days)
        pending = count > 0 ? Proposal(days: days, count: count) : nil
        if pending == nil && days != model.retentionDays { model.retentionDays = days }
    }

    mutating func cancel() { pending = nil }

    @MainActor mutating func confirm(_ proposal: Proposal, for model: AppModel) {
        guard pending == proposal else { return }
        // A sync or edit may have increased the estimate since the picker changed.
        let count = model.retentionImpact(days: proposal.days)
        if count > proposal.count {
            pending = Proposal(days: proposal.days, count: count)
        } else {
            pending = nil
            model.retentionDays = proposal.days
        }
    }
}
