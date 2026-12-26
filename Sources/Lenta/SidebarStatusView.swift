import LentaCore
import SwiftUI

struct SidebarStatusView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var updates: AppUpdateService
    var compact = false
    var settings: () -> Void
    var connect: () -> Void
    var showUpdates: () -> Void

    var body: some View {
        let sync = SidebarSyncBadge(model: model)
        VStack(spacing: 2) {
            Button(action: settings) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape").frame(width: 16)
                    Text(L10n.tr("Настройки")).font(.system(size: 12))
                    Spacer(minLength: 0)
                }.frame(height: compact ? 20 : 24)
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            Button(action: connect) {
                HStack(spacing: 8) {
                    Image(systemName: sync.symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(sync.color).frame(width: 16).accessibilityHidden(true)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(sync.shortLabel ?? syncLabel).font(.system(size: 10, weight: .medium)).foregroundStyle(model.googleRecoveryRequired == nil ? Color.secondary : Color.orange).lineLimit(1)
                        Spacer(minLength: 0)
                        if case let .pending(count) = sync {
                            Text("↑ " + String(count)).font(.system(size: 10, weight: .medium))
                                .monospacedDigit().foregroundStyle(sync.color).fixedSize()
                        } else if case let .completed(date) = sync {
                            Text(date, format: .dateTime.hour().minute().locale(L10n.locale)).font(.system(size: 9)).monospacedDigit().fixedSize()
                                .help(L10n.tr("Последняя завершённая синхронизация"))
                        }
                    }
                }.frame(height: compact ? 16 : 18)
            }.buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel(syncLabel)
                .accessibilityValue(sync.accessibilityValue)
                .help(sync == .local && model.auth.configured ? syncLabel : sync.help)
            if !updates.channelEnabled {
                Label("Lenta " + updates.currentVersion, systemImage: "desktopcomputer")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: compact ? 20 : 24)
            } else if updates.hasInstallOffer, let version = updates.offeredVersion {
                HStack(spacing: 4) {
                    Button(action: showUpdates) {
                        Image(systemName: "info.circle").frame(width: 20, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("Обновления"))
                    .help(updates.status)
                    Button {
                        updates.installAndRestart(version: version)
                        showUpdates()
                    } label: {
                        Text(updates.installTitle).font(.system(size: 11, weight: .semibold))
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 5).padding(.vertical, 3)
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.primary)
                    .help(updates.status + " · " + updates.installHint)
                    .accessibilityHint(updates.installHint)
                    .accessibilityValue(version)
                }
            } else {
                Button {
                    showUpdates()
                    if badge.state == .unchecked || badge.state == .error {
                        Task { await updates.check() }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: badge.symbol).foregroundStyle(badge.color).frame(width: 16).accessibilityHidden(true)
                        ViewThatFits(in: .horizontal) {
                            updateSummary(version: "Lenta " + updates.currentVersion)
                            updateSummary(version: updates.currentVersion)
                            Text(badge.text)
                        }
                    }.font(.system(size: 11)).lineLimit(1).frame(height: compact ? 20 : 24)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help(updates.status)
                    .accessibilityLabel(badge.state == .unchecked || badge.state == .error
                        ? "Lenta " + updates.currentVersion + ". " + badge.text + " · " + L10n.tr("Обновления")
                        : L10n.tr("Lenta {0}. {1}. Открыть обновления", arguments: [updates.currentVersion, badge.text]))
            }
        }.padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func updateSummary(version: String) -> some View {
        HStack(spacing: 4) {
            Text(version).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 0)
            Text(badge.text).fontWeight(badge.emphasized ? .medium : .regular).fixedSize()
        }
    }

    private var badge: SidebarUpdateBadge { SidebarUpdateBadge(updates: updates) }
    private var syncLabel: String {
        if let scope = model.googleRecoveryRequired {
            return scope == .account ? L10n.tr("Требуется повторный вход") : L10n.tr("Требуется доступ к папке")
        }
        if model.auth.connected || model.auth.signingIn { return "Google Drive" }
        return model.auth.configured ? L10n.tr("Войти через Google") : L10n.tr("Локально")
    }
}

enum SidebarSyncBadge: Equatable {
    case local, signingIn, recovery, failed, syncing, waiting, pending(Int), awaitingPeer(Int), completed(Date)

    @MainActor init(model: AppModel) {
        if model.reconnectingGoogleDrive || model.auth.signingIn { self = .signingIn }
        else if !model.auth.connected { self = .local }
        else if model.googleRecoveryRequired != nil { self = .recovery }
        else if model.syncFailed { self = .failed }
        else if case .pending(let count) = model.historyUploadState { self = .pending(count) }
        else if case .awaitingPeer(let count) = model.historyUploadState { self = .awaitingPeer(count) }
        else if model.syncing { self = .syncing }
        else if let date = model.lastSyncedAt { self = .completed(date) }
        else { self = .waiting }
    }

    var symbol: String {
        switch self {
        case .local: return "desktopcomputer"
        case .signingIn: return "person.crop.circle"
        case .recovery: return "lock.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .pending: return "arrow.up.circle"
        case .awaitingPeer: return "person.2"
        case .waiting: return "clock"
        case .completed: return "checkmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .local, .waiting: return .secondary
        case .signingIn, .recovery, .failed, .syncing, .pending, .awaitingPeer: return .orange
        case .completed: return .green
        }
    }

    @MainActor var shortLabel: String? {
        if case .awaitingPeer = self { return L10n.tr("Ждём второй Mac") }
        return nil
    }

    @MainActor var accessibilityValue: String {
        switch self {
        case .signingIn: return L10n.tr("Вход уже выполняется.")
        case .local: return L10n.tr("История хранится на этом Mac")
        case .recovery: return L10n.tr("Восстановить доступ к Google Drive…")
        case .failed: return L10n.tr("Ошибка обмена")
        case .syncing: return L10n.tr("Синхронизация…")
        case .pending(let count): return L10n.tr("Ожидают отправки: {0}", arguments: [String(count)])
        case .awaitingPeer(0): return L10n.tr("Ждём второй Mac")
        case .awaitingPeer(let count):
            return L10n.tr("Ждём второй Mac") + " · " + L10n.tr("Ожидают отправки: {0}", arguments: [String(count)])
        case .waiting: return L10n.tr("Ожидаем первого обмена")
        case .completed(let date):
            return L10n.tr("Последний обмен: ") +
                date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale))
        }
    }

    @MainActor var help: String {
        switch self {
        case .signingIn: return L10n.tr("Ожидаем подтверждение в браузере")
        case .local: return L10n.tr("История хранится на этом Mac. Настроить синхронизацию")
        case .recovery: return L10n.tr("Восстановить доступ к Google Drive…")
        case .failed: return L10n.tr("Ошибка синхронизации. Открыть настройки Google Drive")
        case .syncing: return L10n.tr("Синхронизация с Google Drive…")
        case .pending, .awaitingPeer: return "Google Drive · " + accessibilityValue
        case .waiting: return "Google Drive · " + L10n.tr("Ожидаем первого обмена")
        case .completed(let date):
            return "Google Drive · " + date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale))
        }
    }
}

struct SidebarUpdateBadge {
    enum State { case unchecked, checking, current, available, downloading, ready, error }
    let text: String
    let emphasized: Bool
    let state: State
    var symbol: String {
        switch state {
        case .current: return "checkmark.circle.fill"
        case .available, .ready: return "arrow.down.circle.fill"
        case .downloading: return "arrow.down.circle"
        case .checking: return "arrow.triangle.2.circlepath"
        case .error: return "exclamationmark.circle"
        case .unchecked: return "arrow.down.circle"
        }
    }
    var color: Color {
        switch state { case .current: return .green; case .available, .downloading, .ready, .error: return .orange; case .unchecked, .checking: return .secondary }
    }
    @MainActor init(updates: AppUpdateService) {
        if updates.waitingForSync { text = L10n.tr("Синхронизация…"); emphasized = true; state = .downloading; return }
        if updates.checking || updates.stage == "checking" { text = L10n.tr("Проверка…"); emphasized = false; state = .checking; return }
        switch updates.stage {
        case "downloading": text = L10n.tr("Загрузка…"); emphasized = true; state = .downloading
        case "extracting": text = L10n.tr("Подготовка…"); emphasized = true; state = .downloading
        case "installing": text = L10n.tr("Установка…"); emphasized = true; state = .downloading
        case "ready": text = L10n.tr("Установить"); emphasized = true; state = .ready
        case "error": text = L10n.tr("Повторить"); emphasized = true; state = .error
        case "current": text = L10n.tr("Актуальна"); emphasized = false; state = .current
        default: text = updates.offeredVersion == nil ? L10n.tr("Проверить") : L10n.tr("Обновить"); emphasized = updates.offeredVersion != nil; state = updates.offeredVersion == nil ? .unchecked : .available
        }
    }
}
