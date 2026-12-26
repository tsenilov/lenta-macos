import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class SettingsSearchTests: XCTestCase {
    @MainActor func testBuiltInDestinationsAndAliases() {
        for page in PreferencesView.Page.allCases {
            let hits = SettingsDestination.results(L10n.tr(page.rawValue))
            XCTAssertTrue(hits.contains { $0.page == page })
            XCTAssertEqual(Set(hits.map(\.id)).count, hits.count)
        }
        let queries: [(String, PreferencesView.Page, String)] = [
            ("автозапуск", .general, "Запуск и запись"),
            ("OCR", .privacy, "Поиск по фотографиям"),
            ("Spotlight", .privacy, "Поиск Spotlight"),
            ("индексация", .privacy, "Поиск Spotlight"),
            ("скорость колеса", .mouse, "Параметры колеса"),
            ("папка google", .sync, "Папка Google Drive"),
            ("rjktcf", .mouse, "Параметры колеса"),
            ("корзина", .data, "Хранение на этом Mac"),
            ("language", .general, "Внешний вид"),
            ("проверять автоматически", .updates, "Обновления")
        ]
        for (term, page, heading) in queries {
            let hits = SettingsDestination.results(term)
            XCTAssertTrue(hits.contains { $0.page == page && $0.heading == L10n.tr(heading) }, term)
        }
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Обычные записи")).first?.page, .data)
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Диагностика доступа")).first?.label, L10n.tr("Проверить доступ"))
        let backups = SettingsDestination.results(L10n.tr("Копии на Google Drive…"))
        XCTAssertEqual(Set(backups.map(\.heading)), [L10n.tr("Архив истории"), L10n.tr("Только настройки")])
        XCTAssertFalse(SettingsDestination.results("сортировку", manualOrder: false).contains { $0.page == .general })
        XCTAssertTrue(SettingsDestination.results("  ").isEmpty)
        XCTAssertTrue(SettingsDestination.results(UUID().uuidString).isEmpty)
    }

    @MainActor func testAliasesPrioritizeControlsAndAllowPageQualifiers() {
        let cases: [(String, PreferencesView.Page, String)] = [
            ("автозапуск", .general, "Запускать Lenta при входе в систему"),
            ("дубликаты", .general, "Сохранять повторные копии отдельно"),
            ("активный угол", .general, "Открывать панель из угла экрана"),
            ("OCR", .privacy, "Находить текст внутри изображений"),
            ("индексация", .privacy, "Область индексации"),
            ("мышь bundle id", .mouse, "Ввести идентификаторы вручную"),
            ("приватность bundle id", .privacy, "Ввести идентификаторы вручную"),
            ("колеса скорость", .mouse, "Скорость колеса"),
            ("корзина", .data, "Управление диском"),
            ("автопроверка", .updates, "Проверять автоматически"),
            ("join group", .sync, "Подключиться к группе"),
            ("код группы", .sync, "Код группы")
        ]
        for (query, page, key) in cases {
            let first = SettingsDestination.results(query).first
            XCTAssertEqual(first?.page, page, query)
            XCTAssertEqual(first?.row, L10n.tr(key), query)
        }
        let editors = SettingsDestination.results("bundle id")
        XCTAssertEqual(Set(editors.map(\.page)), [.privacy, .mouse])
        XCTAssertEqual(Set(editors.compactMap(\.rowID)).count, 2)
        let pairing = SettingsDestination.results("сопряжение").first
        XCTAssertEqual(pairing?.heading, L10n.tr("Защищённая синхронизация"))
        XCTAssertNil(pairing?.row)
    }

    @MainActor func testSpotlightScopeChoicesRevealTheScopeControl() {
        for key in ["Этот Mac", "Избранное", "Все устройства"] {
            let results = SettingsDestination.results(L10n.tr(key)).filter {
                $0.page == .privacy && $0.heading == L10n.tr("Поиск Spotlight")
            }
            XCTAssertEqual(results.map(\.label), [L10n.tr(key)])
            XCTAssertEqual(results.compactMap(\.row), [L10n.tr("Область индексации")])
        }
    }

    @MainActor func testQueueAliasesRevealTheGlobalShortcut() {
        let title = L10n.tr("Вставить следующее из очереди")
        XCTAssertEqual(ShortcutAction.queueNext.title, title)
        for query in ["Начать с последней карточки", "Start with the Last Card", L10n.tr("Начать с последней карточки"),
                      "очередь", "очереди", "по одной", "queue", L10n.tr("Вставлять по одной")] {
            let hits = SettingsDestination.results(query).filter { $0.page == .keyboard }
            XCTAssertEqual(hits.map(\.label), [title], query)
            XCTAssertEqual(hits.first?.row, title, query)
            XCTAssertEqual(hits.first?.heading, L10n.tr("В любом приложении"), query)
        }
    }

    @MainActor func testRowTargetsAndBroadSearch() throws {
        let plain = SettingsDestination.results("  обычным   текстом  ")
        XCTAssertEqual(plain.map(\.label), [ShortcutAction.plainPaste.title, ShortcutAction.plainSlots.title])
        XCTAssertEqual(plain.compactMap(\.row), plain.map(\.label))
        XCTAssertEqual(Set(plain.map(\.id)).count, 2)
        let keyboard = SettingsDestination.results(L10n.tr("Клавиши")).filter { $0.page == .keyboard }
        XCTAssertEqual(keyboard.count, 2)
        XCTAssertTrue(keyboard.allSatisfy { $0.row == nil })
        let titles: [(PreferencesView.Page, String)] = [
            (.general, "Язык интерфейса"), (.sync, "Общие настройки на всех Mac"),
            (.privacy, "Находить текст внутри изображений"), (.privacy, "Показывать историю в Spotlight"),
            (.privacy, "Область индексации"), (.mouse, "Скорость колеса"),
            (.keyboard, "Слот 1–9 обычным текстом"), (.data, "Хранить историю"),
            (.updates, "Проверять автоматически")
        ]
        for (page, key) in titles {
            let label = L10n.tr(key)
            XCTAssertTrue(SettingsDestination.results(label).contains { $0.page == page && $0.row == label }, key)
        }
        let backups = SettingsDestination.results(L10n.tr("Копии на Google Drive…"))
        XCTAssertEqual(Set(backups.compactMap(\.rowID)).count, 2)
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Неделю")).first?.row, L10n.tr("Хранить историю"))
    }

    @MainActor func testArrowAndReturnRevealShortcutWithoutRecording() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "settings-rows", updateChannelEnabled: false)
        let original = model.shortcuts.custom
        let previews = ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1"
        for dark in [false, true] {
            let view = PreferencesView(model: model, auth: model.auth, page: .mouse)
            let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(150))
            func key(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
                try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            }
            XCTAssertTrue(window.performKeyEquivalent(with: try key("f", 3, .command)))
            try await Task.sleep(for: .milliseconds(120))
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            editor.insertText(L10n.language == .en ? "plain text" : "обычным текстом",
                              replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(150))
            window.sendEvent(try key("\u{f701}", 125, [.function, .numericPad]))
            if !dark { window.sendEvent(try key("\u{f700}", 126, [.function, .numericPad])) }
            try await Task.sleep(for: .milliseconds(120))
            let name = dark ? "settings-row-slots" : "settings-row-paste"
            if previews { try captureSettingsPreview(host, name: name + "-search") }
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            func children(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(children) }
            let expected = model.shortcuts.binding(dark ? .plainSlots : .plainPaste)
            try await waitForSettingsLayout {
                children(host).compactMap { $0 as? RecorderButton }.contains { button in
                    button.value == expected && button.visibleRect.contains(NSPoint(x: button.bounds.midX, y: button.bounds.midY))
                }
            }
            let buttons = children(host).compactMap { $0 as? RecorderButton }
            let button = try XCTUnwrap(buttons.first { $0.value == expected })
            XCTAssertTrue(button.visibleRect.contains(NSPoint(x: button.bounds.midX, y: button.bounds.midY)))
            XCTAssertFalse(buttons.contains(where: \.recording))
            XCTAssertEqual(model.shortcuts.custom, original)
            if previews { try captureSettingsPreview(host, name: name) }
        }
    }

    @MainActor func testFindSettingAndJumpToDifferentPage() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "settings", updateChannelEnabled: false)
        let view = PreferencesView(model: model, auth: model.auth, page: .mouse)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        try await Task.sleep(for: .milliseconds(120))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText(L10n.language == .ru ? "язык" : "language", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(160))
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try captureSettingsPreview(host, name: "settings-search")
        }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        func children(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(children) }
        try await waitForSettingsLayout {
            children(host).compactMap { $0 as? NSScrollView }.contains {
                $0.identifier?.rawValue == "lenta.settings.content" && $0.contentView.bounds.origin.y > 100
            }
        }
        let scroll = try XCTUnwrap(children(host).compactMap { $0 as? NSScrollView }
            .first { $0.identifier?.rawValue == "lenta.settings.content" })
        XCTAssertGreaterThan(scroll.contentView.bounds.origin.y, 100)
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try captureSettingsPreview(host, name: "settings-jump")
        }
    }

    @MainActor private func waitForSettingsLayout(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !ready() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}
