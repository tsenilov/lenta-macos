import LentaCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Ordinary settings show applications by name and icon. Identifier editing is
/// available separately for apps that are not installed on this Mac.
struct ExcludedApplicationsView: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var value: String
    private let changed: () -> Void
    private let resolveApplication: (String) -> URL?
    @State private var expanded = false
    @FocusState private var editing: Bool
    @State private var draft = ""
    @State private var message = ""

    init(value: Binding<String>,
         resolveApplication: @escaping (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
         changed: @escaping () -> Void = {}) {
        _value = value
        self.resolveApplication = resolveApplication
        self.changed = changed
    }
    private var identifiers: [String] {
        Array(Set(value.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }
    private var entries: [(id: String, name: String, url: URL?)] {
        return identifiers.map { id in
            let url = resolveApplication(id)
            let bundle = url.flatMap { Bundle(url: $0) }
            let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? id
            return (id: id, name: name, url: url)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    var body: some View {
        let entries = self.entries
        VStack(alignment: .leading, spacing: 12) {
            PreferenceActions {
                Button { chooseApplications() } label: {
                    PreferenceActionLabel(title: L10n.tr("Добавить приложение…"))
                }
                .disabled(expanded)
                .settingsRow(L10n.tr("Добавить приложение…"))
                Button {
                    if !expanded { draft = value; message = ""; expanded = true }
                    editing = true
                } label: {
                    PreferenceActionLabel(title: L10n.tr("Ввести идентификаторы вручную"))
                }
                .settingsRow(L10n.tr("Ввести идентификаторы вручную"))
            }
            if expanded {
                manualEntry
            } else if !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if entries.isEmpty { Text(L10n.tr("Исключений пока нет")).font(.callout).foregroundStyle(.secondary) }
            ForEach(entries, id: \.id) { entry in
                HStack(spacing: 9) {
                    if let url = entry.url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit().frame(width: 20, height: 20)
                    } else { Image(systemName: "app").foregroundStyle(.secondary).frame(width: 20, height: 20) }
                    Text(entry.name).lineLimit(1)
                    Spacer()
                    if entry.url == nil {
                        Text(L10n.tr("не установлено")).font(.caption)
                            .foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.78))
                    }
                    Button { apply(identifiers.filter { $0 != entry.id }) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help(L10n.tr("Убрать исключение: {0}", arguments: [String(describing: entry.name)]))
                        .accessibilityLabel(L10n.tr("Убрать исключение: {0}", arguments: [String(describing: entry.name)]))
                }.font(.callout).help(entry.id).disabled(expanded)
            }
        }
    }
    private var manualEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $draft).font(.system(size: 12, design: .monospaced)).frame(height: 84)
                .accessibilityLabel(L10n.tr("Ввести идентификаторы вручную"))
                .focused($editing)
                .onAppear { editing = true }
            Text(L10n.tr("По одному bundle ID на строку. Изменения применяются кнопкой ниже."))
                .font(.caption).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.orange) }
            PreferenceActions {
                Button(L10n.tr("Применить список")) {
                    apply(draft.components(separatedBy: .newlines))
                    if message.isEmpty { expanded = false } else { editing = true }
                }.buttonStyle(.borderedProminent)
                Button(L10n.tr("Отмена")) { expanded = false; message = "" }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func apply(_ input: [String]) {
        let ids = Array(Set(input.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
        guard ids.allSatisfy({ $0.utf8.count <= 255 && !$0.contains(where: { $0.isWhitespace || $0 == "/" }) }) else {
            message = L10n.tr("Идентификатор приложения не должен содержать пробелы или путь к файлу."); return
        }
        value = ids.joined(separator: "\n"); draft = value; message = ""; changed()
    }
    private func chooseApplications() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.title = L10n.tr("Исключённые приложения"); panel.prompt = L10n.tr("Добавить")
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        if added.isEmpty { message = L10n.tr("Не удалось прочитать выбранное приложение."); return }
        apply(identifiers + added)
    }
}
