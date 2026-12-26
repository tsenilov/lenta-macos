import Foundation
import LentaCore
import SwiftUI

/// The index contains only built-in labels. It never reads accounts, device
/// names, clipboard entries, diagnostics or values entered into controls.
struct SettingsDestination: Identifiable, Equatable {
    let page: PreferencesView.Page
    let heading: String
    let label: String
    var row: String?
    var id: String { page.rawValue + "/" + heading + "/" + (row ?? "") }

    struct Row: Hashable {
        let heading: String
        let label: String
    }
    var rowID: Row? { row.map { Row(heading: heading, label: $0) } }

    struct Jump: Equatable {
        let target: SettingsDestination
        let request = UUID()
    }

    // A synonym identifies a built-in control, even if the group also matches.
    private static let rowAliases: [String: [String]] = [
        "Запускать Lenta при входе в систему": ["автозапуск", "автозагрузка", "login", "startup", "launch"],
        "Записывать историю": ["пауза", "pause", "recording"],
        "Сохранять повторные копии отдельно": ["дубликаты", L10n.tr("Дубликаты"), "duplicates"],
        "Показывать левое меню": ["sidebar", "боковая панель"],
        "Открывать панель из угла экрана": ["активный угол", "hot corner"],
        "Тема": ["оформление", "цвет", "theme"],
        "Язык интерфейса": ["language"],
        "Общие настройки на всех Mac": ["синхронизация настроек", "shared settings"],
        "Код группы": ["group code"],
        "Создать защищённую группу": ["create group"],
        "Подключиться к группе": ["join group"],
        "Пропускать ключи и токены известных форматов": ["секреты", "secrets", "pem"],
        "Ввести идентификаторы вручную": ["bundle id", "идентификатор приложения"],
        "Находить текст внутри изображений": ["ocr", "распознавание", "фото", "screenshot"],
        "Показывать историю в Spotlight": ["спотлайт", "системный поиск", "spotlight"],
        "Область индексации": ["индексация", "indexing"],
        "Реверс колеса мыши": ["инверсия", "направление", "reverse"],
        "Скорость колеса": ["speed"],
        "Плавная прокрутка колесом": ["smooth"],
        "Хранить историю": ["срок хранения", "автоочистка", "retention"],
        "Место на диске и корзина…": ["корзина", "trash", "storage"],
        "Создать копию": [L10n.tr("Создать копию") + "…", "Полная резервная копия", L10n.tr("Полная резервная копия")],
        "Выгрузить в файл…": ["экспорт", "export"],
        "Восстановить из файла…": ["импорт", "восстановление", "import", "restore"],
        "Проверять автоматически": ["автопроверка"],
        ShortcutAction.queueNext.titleKey: [
            "Начать с последней карточки", "Start with the Last Card", L10n.tr("Начать с последней карточки"),
            "Вставлять по одной", L10n.tr("Вставлять по одной"), "очередь", "queue"
        ]
    ]

    private struct Group {
        let page: PreferencesView.Page
        let heading: String
        let labels: [(key: String, title: String, terms: [String])]
        let titles: [String]
        let words: String

        init(_ page: PreferencesView.Page, _ title: String, _ labels: [String], _ aliases: String = "") {
            self.page = page
            heading = L10n.tr(title)
            self.labels = labels.map { key in
                let title = L10n.tr(key)
                return (key, title, [key, title] + (rowAliases[key] ?? []))
            }
            titles = [heading, title, page.rawValue, L10n.tr(page.rawValue)]
            let searchable = self.labels.flatMap { $0.terms }
            words = (titles + [aliases] + searchable)
                .joined(separator: " ").lowercased()
        }
    }

    private static let groups: [Group] = [
        Group(.general, "Запуск и запись", ["Запускать Lenta при входе в систему", "Записывать историю",
            "Сохранять повторные копии отдельно"]),
        Group(.general, "Автовставка", ["Разрешить автовставку…", "Проверить доступ", "Открыть разрешения macOS",
            "Диагностика доступа", "Копировать диагностику", "Показать Lenta в Finder"] +
            (PastePermission.usesScopedAccess ? ["Разрешить для всех приложений…", "Выбрать приложение…"] : ["Сбросить разрешение только Lenta"]),
            "универсальный доступ разрешения accessibility permissions paste"),
        Group(.general, "Вид панели", ["Показывать левое меню", "Высота панели", "Размер по умолчанию",
            "Открывать панель из угла экрана", "Задержка", "Только с клавишей ⌥"]),
        Group(.general, "Внешний вид", ["Тема", "Язык интерфейса"]),
        Group(.general, "История", ["Показывать историю по новизне", "Вернуть мою сортировку"]),
        Group(.sync, "Google Drive", ["Войти через Google", "Синхронизировать сейчас", "Переподключить Google Drive…",
            "Отключить", "Доверять этой папке"], "аккаунт облако обмен account cloud login"),
        Group(.sync, "Защищённая синхронизация", ["Код группы", "Создать защищённую группу", "Подключиться к группе"],
            ["Отозвать доступ", "Предложить сопряжение", "Код совпадает"].map { $0 + " " + L10n.tr($0) }.joined(separator: " ")
                + " шифрование сопряжение protected sync encryption pairing revoke"),
        Group(.sync, "Для этого Mac", ["Общие настройки на всех Mac"]),
        Group(.sync, "Имя этого Mac", ["Сохранить имя Mac"], "название компьютера device name"),
        Group(.sync, "Папка Google Drive", ["Синхронизировать конкретную папку…", "Подключить с выбором папки…"], "folder"),
        Group(.sync, "Хранилище устройств", [], "устройства скрыть devices"),
        Group(.privacy, "Запись истории", ["Записывать историю", "Пропускать ключи и токены известных форматов"]),
        Group(.privacy, "Исключённые приложения", ["Добавить приложение…", "Ввести идентификаторы вручную"], "исключения пароли exclusions passwords"),
        Group(.privacy, "Поиск по фотографиям", ["Находить текст внутри изображений", "Удалить распознанный индекс"],
            "картинок"),
        Group(.privacy, "Поиск Spotlight", ["Показывать историю в Spotlight", "Область индексации", "Этот Mac", "Избранное", "Все устройства"],
            "индекс system search index"),
        Group(.mouse, "Прокрутка", ["Управление прокруткой мыши"] + (PastePermission.usesScopedAccess
            ? ["Разрешить для всех приложений…", "Выбрать приложение…"] : ["Открыть Универсальный доступ…"]), "scroll"),
        Group(.mouse, "Параметры колеса", ["Профиль прокрутки", "Точный", "Сбалансированный", "Плавный", "Быстрый",
            "Реверс колеса мыши", "Плавная прокрутка колесом", "Скорость колеса",
            "Минимальный шаг колеса", "Плавность колеса", "По умолчанию"], "wheel"),
        Group(.mouse, "Профили приложений", ["Добавить профиль приложения…"], "приложения app profiles"),
        Group(.mouse, "Исключения для мыши", ["Добавить приложение…", "Ввести идентификаторы вручную"], "приложения exclusions"),
        Group(.keyboard, "В любом приложении", ShortcutAction.allCases.filter { $0.global }.map(\.titleKey),
              "горячие клавиши сочетания shortcuts hotkeys"),
        Group(.keyboard, "В открытой ленте", ShortcutAction.allCases.filter { !$0.global }.map(\.titleKey),
              "горячие клавиши сочетания слоты поиск и просмотр вставка shortcuts hotkeys"),
        Group(.data, "Хранение на этом Mac", ["Хранить историю", "Лимит обычной истории", "Без лимита", "Бессрочно", "Сутки", "Неделю", "Месяц",
            "Три месяца", "Год", "Обычные записи", "Очистить историю сейчас", "Управление диском", "Место на диске и корзина…"],
            L10n.tr("Дубликаты") + " дубликаты лимит удаление duplicates"),
        Group(.data, "Архив истории", ["Каждый день на Google Drive", "Полная резервная копия", "Объединить с копией", "Восстановить из файла…",
            "Забыть сохранённый пароль копий", "Создать копию", "Копии на Google Drive…"], "экспорт импорт восстановление backup restore"),
        Group(.data, "Только настройки", ["Каждый день на Google Drive", "Создать копию сейчас", "Копии на Google Drive…",
            "Выгрузить в файл…", "Восстановить из файла…"], "резервная копия экспорт импорт backup restore"),
        Group(.updates, "Обновления", ["Проверять автоматически", "Проверить обновления"], "версия updates version")
    ]

    // Picker values and accessibility descriptions lead to the owning control.
    private static let controls = [
        "Точный": "Профиль прокрутки", "Сбалансированный": "Профиль прокрутки",
        "Плавный": "Профиль прокрутки", "Быстрый": "Профиль прокрутки",
        "Диагностика доступа": "Проверить доступ",
        "Этот Mac": "Область индексации", "Избранное": "Область индексации",
        "Все устройства": "Область индексации",
        "Бессрочно": "Хранить историю", "Сутки": "Хранить историю", "Неделю": "Хранить историю",
        "Месяц": "Хранить историю", "Три месяца": "Хранить историю", "Год": "Хранить историю",
        "Без лимита": "Лимит обычной истории", "Очистить историю сейчас": "Обычные записи",
        "Место на диске и корзина…": "Управление диском", "Полная резервная копия": "Создать копию",
        "Объединить с копией": "Восстановить из файла…"
    ]

    static func results(_ query: String, manualOrder: Bool = true) -> [Self] {
        let term = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !term.isEmpty else { return [] }
        func find(_ text: String) -> [Self] {
            let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
            var hits: [Self] = []
            for group in groups {
                guard manualOrder || group.page != .general || group.heading != L10n.tr("История"),
                      tokens.allSatisfy({ group.words.localizedStandardContains($0) }) else { continue }
                var matches = group.labels.filter { entry in
                    entry.terms.contains { $0.localizedStandardContains(text) }
                }
                let exact = matches.filter { entry in
                    entry.terms.contains { $0.localizedCaseInsensitiveCompare(text) == .orderedSame }
                }
                if matches.isEmpty && tokens.count > 1 {
                    // A page or heading can qualify a row, e.g. “мышь bundle id”.
                    let terms = tokens.filter { token in
                        !group.titles.contains { $0.localizedStandardContains(token) }
                    }
                    if !terms.isEmpty {
                        matches = group.labels.filter { entry in
                            terms.allSatisfy { token in entry.terms.contains { $0.localizedStandardContains(token) } }
                        }
                    }
                }
                let broad = group.titles.contains { $0.localizedStandardContains(text) } ||
                            (tokens.count == 1 && matches.count > 1)
                var seen = Set<String>()
                if !exact.isEmpty || !broad {
                    for match in (exact.isEmpty ? matches : exact) {
                        let row = L10n.tr(controls[match.key] ?? match.key)
                        guard seen.insert(row).inserted else { continue }
                        let label = ["Диагностика доступа", "Полная резервная копия", "Объединить с копией"].contains(match.key)
                            ? row : match.title
                        hits.append(Self(page: group.page, heading: group.heading, label: label, row: row))
                    }
                }
                if seen.isEmpty {
                    hits.append(Self(page: group.page, heading: group.heading, label: group.heading))
                }
            }
            return hits.sorted { left, right in
                if (left.row != nil) != (right.row != nil) { return left.row != nil }
                return left.label.localizedStandardContains(text) && !right.label.localizedStandardContains(text)
            }
        }
        let exact = find(term)
        guard exact.isEmpty, let alternative = SearchLayout.alternative(for: term) else { return exact }
        return find(alternative)
    }
}

private struct SettingsHighlightKey: EnvironmentKey {
    static let defaultValue: SettingsDestination? = nil
}
extension EnvironmentValues {
    var settingsHighlight: SettingsDestination? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

struct SettingsFindField: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let manualOrder: Bool
    let icon: (PreferencesView.Page) -> String
    let reveal: (SettingsDestination) -> Void
    @State private var cursor = 0
    @Environment(\.settingsTheme) private var theme

    var body: some View {
        let results = SettingsDestination.results(query, manualOrder: manualOrder)
        HStack(spacing: 5) {
            Button { focused.wrappedValue = true } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(L10n.tr("Поиск по настройкам"))
            TextField(L10n.tr("Поиск"), text: $query)
                .textFieldStyle(.plain).focused(focused).autocorrectionDisabled().privacySensitive()
                .accessibilityLabel(L10n.tr("Поиск по настройкам"))
                .accessibilityIdentifier("lenta.settings.search")
                .onChange(of: query) { cursor = 0 }
                .onSubmit { if results.indices.contains(cursor) { reveal(results[cursor]) } }
                .onExitCommand { query = ""; focused.wrappedValue = false }
                .onKeyPress(.downArrow) {
                    guard !results.isEmpty else { return .ignored }
                    cursor = min(results.count - 1, cursor + 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    guard !results.isEmpty else { return .ignored }
                    cursor = max(0, cursor - 1)
                    return .handled
                }
            if !query.isEmpty {
                Button { query = ""; focused.wrappedValue = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel(L10n.tr("Очистить поиск"))
            }
        }
        .font(theme.typeface(13, weight: .regular))
        .padding(.horizontal, 8).frame(height: 30)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused.wrappedValue ? Color.accentColor : Color.clear))
        .padding(.bottom, 8)
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if results.isEmpty {
                            Text(L10n.tr("Ничего не найдено")).foregroundStyle(.secondary)
                                .font(.callout).padding(8)
                        }
                        ForEach(Array(results.enumerated()), id: \.element.id) { offset, item in
                            Button { reveal(item) } label: {
                                HStack(alignment: .top, spacing: 7) {
                                    Image(systemName: icon(item.page)).frame(width: 16).accessibilityHidden(true).foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.label).font(.callout).fixedSize(horizontal: false, vertical: true)
                                        Text(item.label == item.heading
                                             ? L10n.tr(item.page.rawValue)
                                             : L10n.tr(item.page.rawValue) + " · " + item.heading)
                                            .font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                .background(offset == cursor ? Color.accentColor.opacity(0.15) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: theme.controlRadius))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(offset)
                            .accessibilityAddTraits(cursor == offset ? .isSelected : [])
                        }
                    }
                }
                .onChange(of: cursor) { reader.scrollTo(cursor) }
                .onChange(of: query) { reader.scrollTo(0, anchor: .top) }
            }
        }
    }
}
