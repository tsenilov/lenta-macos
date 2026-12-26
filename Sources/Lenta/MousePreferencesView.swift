import LentaCore
import AppKit
import SwiftUI
import ApplicationServices
import UniformTypeIdentifiers

struct MousePreferencesView: View {
    @ObservedObject var mouse: MouseScrollController
    @ObservedObject var permission: PastePermission

    var body: some View {
        let scrollingHelp = L10n.tr("Настройки не влияют на тачпад, жесты и прокрутку с Ctrl или ⌘. Если драйвер мыши передаёт непрерывную прокрутку, она тоже не меняется.")
        let reverseTitle = L10n.tr("Реверс колеса мыши")
        let reverseHelp = L10n.tr("Меняет направление прокрутки колесом на противоположное. Направление прокрутки на тачпаде не меняется.")
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(L10n.tr("Прокрутка"), icon: "computermouse", help: [
                L10n.tr("Перед включением выключите другие программы изменения прокрутки, чтобы обработчики не накладывались."),
                scrollingHelp
            ]) {
                let status = mouse.enabled ? mouse.status : L10n.tr("Сейчас прокруткой управляет система.")
                Toggle(isOn: $mouse.enabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("Управление прокруткой мыши"))
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .accessibilityLabel(L10n.tr("Управление прокруткой мыши"))
                .accessibilityHint(status)
                .help(scrollingHelp).settingsRow(L10n.tr("Управление прокруткой мыши"))

                if mouse.enabled && PastePermission.usesScopedAccess {
                    if !PasteEventPoster.canPostShortcut(permission.snapshot) {
                        Button(L10n.tr("Разрешить для всех приложений…")) { permission.openSettings() }
                            .settingsRow(L10n.tr("Разрешить для всех приложений…"))
                        AppPermissionPicker(title: L10n.tr("Выбрать приложение…")) { application in
                            permission.setTarget(application)
                            permission.requestAccess()
                            mouse.update()
                        }.settingsRow(L10n.tr("Выбрать приложение…"))
                    }
                } else if mouse.enabled && !PastePermission.Snapshot.read().legacyAllowed {
                    Button {
                        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(options)
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    } label: {
                        PreferenceActionLabel(title: L10n.tr("Открыть Универсальный доступ…"))
                    }.settingsRow(L10n.tr("Открыть Универсальный доступ…"))
                }
            }
            SettingsCard(L10n.tr("Параметры колеса"), icon: "slider.horizontal.3", help: [
                reverseTitle + ". " + reverseHelp,
                L10n.tr("Минимальный шаг") + ". " + L10n.tr("Помогает мышам с мелкими шагами колеса. Ноль сохраняет исходное расстояние; более крупные движения не ограничиваются."),
                L10n.tr("Скорость") + ". " + L10n.tr("Чем выше скорость, тем дальше сдвигается страница за один шаг колеса."),
                L10n.tr("Плавность колеса") + ". " + L10n.tr("Меньше — быстрее останавливается. Больше — мягче начало и затухание движения.")
                    + (PastePermission.usesScopedAccess ? " " + L10n.tr("Без отправки событий Лента сглаживает только последовательные шаги колеса.") : "")
            ]) {
                PreferenceControl(title: L10n.tr("Профиль прокрутки")) {
                    Picker(L10n.tr("Профиль прокрутки"), selection: Binding(
                        get: { mouse.selectedPreset }, set: { if let preset = $0 { mouse.applyPreset(preset) } }
                    )) {
                        if mouse.selectedPreset == nil { Text(L10n.tr("Свой")).tag(Optional<WheelPreset>.none) }
                        ForEach(WheelPreset.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }.labelsHidden()
                }
                if mouse.temporarilyPrecise {
                    Button(L10n.tr("Вернуть профиль прокрутки")) { mouse.temporarilyPrecise = false }
                        .settingsRow(L10n.tr("Вернуть профиль прокрутки"))
                }
                SettingsSwitch(title: reverseTitle, isOn: $mouse.reverse, hint: reverseHelp)
                Divider()
                SettingsSwitch(title: L10n.tr("Плавная прокрутка колесом"), isOn: $mouse.smooth, hint: scrollingHelp)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    wheelSettings
                }.disabled(!mouse.smooth)
                Divider()
                Button(L10n.tr("По умолчанию")) { mouse.restoreWheelDefaults() }.settingsRow(L10n.tr("По умолчанию"))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            SettingsCard(L10n.tr("Профили приложений"), icon: "square.stack", help:
                L10n.tr("Профили приложений действуют на этом Mac. Системная прокрутка сохраняет исходный ввод. Для точного масштабирования выберите «Точный».")) {
                applicationProfiles
            }
            SettingsCard(L10n.tr("Исключения для мыши"), icon: "app.badge", help: L10n.tr("В этих приложениях колесо остаётся системным. Выберите их по имени; изменения сохраняются сразу.")) {
                ExcludedApplicationsView(value: $mouse.excludedApps)
            }
        }
        .onAppear { permission.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permission.refresh()
        }
    }

    private var applicationProfiles: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { chooseApplications() } label: { PreferenceActionLabel(title: L10n.tr("Добавить профиль приложения…")) }
                .disabled(mouse.applicationProfiles.count >= 256).settingsRow(L10n.tr("Добавить профиль приложения…"))
            ForEach(mouse.applicationProfiles.keys.sorted(), id: \.self) { id in
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                let name = url.map { FileManager.default.displayName(atPath: $0.path) } ?? id
                PreferenceControlLayout(title: name) {
                    HStack(spacing: 8) {
                        Picker(name, selection: Binding(get: { mouse.applicationProfiles[id] ?? .inherit },
                                                        set: { mouse.applicationProfiles[id] = $0 })) {
                            ForEach(ApplicationWheelProfile.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden()
                        Button { mouse.applicationProfiles.removeValue(forKey: id) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain).accessibilityLabel(L10n.tr("Удалить профиль: {0}", arguments: [name]))
                    }
                }
            }
        }
    }

    private func chooseApplications() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.begin { result in
            guard result == .OK else { return }
            var profiles = mouse.applicationProfiles
            for url in panel.urls where profiles.count < 256 {
                guard let id = Bundle(url: url)?.bundleIdentifier, PastePermission.validBundleID(id), id.utf8.count <= 255 else { continue }
                if profiles[id] == nil { profiles[id] = .inherit }
            }
            mouse.applicationProfiles = profiles
        }
    }

    @ViewBuilder private var wheelSettings: some View {
        wheelSlider(L10n.tr("Минимальный шаг колеса"), value: $mouse.minimumStep, range: 0...80,
                    format: L10n.tr("%.0f пт").replacingOccurrences(of: "%.0f", with: "%.1f"))
            .help(L10n.tr("Помогает мышам с мелкими шагами колеса. Ноль сохраняет исходное расстояние; более крупные движения не ограничиваются."))
        wheelSlider(L10n.tr("Скорость колеса"), value: $mouse.speed, range: 0.5...3, format: "%.2f×")
            .help(L10n.tr("Чем выше скорость, тем дальше сдвигается страница за один шаг колеса."))
        wheelSlider(L10n.tr("Плавность колеса"), value: $mouse.duration, range: 0.1...5, format: "%.2f")
            .help(L10n.tr("Меньше — быстрее останавливается. Больше — мягче начало и затухание движения."))
    }

    private func wheelSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        let formatted = String(format: format, locale: L10n.locale, value.wrappedValue)
        return VStack(spacing: 3) {
            HStack {
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(formatted)
                    .monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            Slider(value: value, in: range).accessibilityLabel(title).accessibilityValue(formatted)
        }.settingsRow(title)
    }
}
