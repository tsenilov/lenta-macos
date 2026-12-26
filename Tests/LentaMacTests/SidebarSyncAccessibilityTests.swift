import AppKit
import LentaCore
import SwiftUI
import XCTest
@testable import Lenta

@MainActor
final class SidebarSyncAccessibilityTests: XCTestCase {
    func testSyncSymbolsDistinguishStatesWithoutColor() {
        let states: [SidebarSyncBadge] = [.local, .signingIn, .recovery, .failed, .syncing, .waiting, .pending(21), .awaitingPeer(41), .completed(Date())]
        XCTAssertEqual(Set(states.map(\.symbol)).count, states.count)
        for state in states {
            XCTAssertNotNil(NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil), state.symbol)
        }
    }

    func testSyncButtonExposesLocalizedStatusAndRemainsActionable() {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "sidebar-ax")
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        var activations = 0

        func check(_ label: String, _ value: String, activate: Bool = false) {
            checkButton(model, label: label, value: value, connect: { activations += 1 }, activate: activate)
        }

        check(L10n.tr("Локально"), L10n.tr("История хранится на этом Mac"), activate: true)
        XCTAssertEqual(activations, 1)
        model.auth.connected = true
        check("Google Drive", L10n.tr("Ожидаем первого обмена"))
        model.lastSyncedAt = oldDate
        XCTAssertEqual(SidebarSyncBadge(model: model), .completed(oldDate))
        model.syncing = true
        XCTAssertEqual(SidebarSyncBadge(model: model), .syncing)
        checkButton(model, label: "Google Drive", value: L10n.tr("Синхронизация…"), compact: true)
        check("Google Drive", L10n.tr("Синхронизация…"))
        model.syncFailed = true
        XCTAssertEqual(SidebarSyncBadge(model: model), .failed)
        checkButton(model, label: "Google Drive", value: L10n.tr("Ошибка обмена"), compact: true)
        check("Google Drive", L10n.tr("Ошибка обмена"))
        model.syncFailed = false
        model.syncing = false
        check("Google Drive", L10n.tr("Последний обмен: ") +
                  oldDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale)))
        model.auth.signingIn = true
        check("Google Drive", L10n.tr("Вход уже выполняется."))
    }

    func testQueueReplacesCompletedTimeUntilDrainAndResetsOnErrorsAndContextChange() {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "sidebar-queue")
        model.auth.connected = true
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        model.lastSyncedAt = oldDate
        func report(_ pending: Int) -> SyncReport {
            SyncReport(downloaded: 0, uploaded: 0, pending: pending, journalCount: 0)
        }
        let unpaired = ProtectedCloudSync.ViewState(group: UUID(), trusted: [], candidates: [],
            pending: 0, confirmed: 0, waitingFor: [])
        model.recordHistoryProgress(report(0), protectedControls: unpaired)
        XCTAssertEqual(SidebarSyncBadge(model: model), .awaitingPeer(0))
        checkButton(model, label: "Google Drive", value: L10n.tr("Ждём второй Mac"))
        model.recordHistoryProgress(report(41), protectedControls: unpaired)
        XCTAssertEqual(SidebarSyncBadge(model: model), .awaitingPeer(41))
        checkButton(model, label: "Google Drive", value: L10n.tr("Ждём второй Mac") + " · " +
            L10n.tr("Ожидают отправки: {0}", arguments: ["41"]), compact: true)
        for count in [21, 1] {
            model.recordHistoryProgress(report(count), protectedControls: nil)
            XCTAssertEqual(model.lastSyncedAt, oldDate)
            XCTAssertEqual(SidebarSyncBadge(model: model), .pending(count))
            checkButton(model, label: "Google Drive",
                        value: L10n.tr("Ожидают отправки: {0}", arguments: [String(count)]), compact: true)
        }
        model.recordHistoryProgress(report(0), protectedControls: nil)
        XCTAssertNotEqual(model.lastSyncedAt, oldDate)
        XCTAssertNil(model.pendingSummary)
        model.recordHistoryProgress(report(1), protectedControls: nil)
        model.syncFailed = true
        XCTAssertEqual(SidebarSyncBadge(model: model), .failed)
        XCTAssertNil(model.pendingSummary)
        model.syncFailed = false
        model.recordHistoryProgress(report(1), protectedControls: nil)
        model.provider = nil
        XCTAssertNil(model.pendingSummary)
        XCTAssertEqual(SidebarSyncBadge(model: model), .waiting)
    }

    func testAttachmentUploadRefusalAndRetryUpdateTheSidebarStatus() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let previousBackup = defaults.object(forKey: "archive.backup.enabled")
        defer {
            defaults.set(previousBackup, forKey: "archive.backup.enabled")
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(false, forKey: "archive.backup.enabled")
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "sync-retry-fixture")
        XCTAssertFalse(model.auth.connected)
        XCTAssertFalse(model.temporaryStorage)
        model.auth.connected = true
        let textID = UUID(), attachmentID = UUID()
        let bytes = Data("%PDF-1.4\n%%EOF\n".utf8)
        XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "Keep me", source: "Fixture",
            deviceName: "Test Mac", fingerprint: textID.uuidString)), clip: textID))
        XCTAssertTrue(model.change(.insert(ClipContent(kind: .files, text: "Scan.pdf", source: "Fixture",
            deviceName: "Test Mac", fingerprint: attachmentID.uuidString, representations: ["com.adobe.pdf": bytes])), clip: attachmentID))
        func filename(for clip: UUID) throws -> String {
            OperationCodec.filename(try XCTUnwrap(model.replica.operations.values.first(where: { $0.clipID == clip })).id)
        }
        let textName = try filename(for: textID), attachmentName = try filename(for: attachmentID)
        let transport = AttachmentRetryTransport(rejecting: attachmentName)
        model.provider = transport
        checkButton(model, label: "Google Drive", value: L10n.tr("Ожидаем первого обмена"))

        await model.synchronize()

        XCTAssertEqual(transport.attempts, [textName, attachmentName])
        XCTAssertEqual(Set(transport.uploaded.keys), [textName])
        XCTAssertTrue(model.syncFailed)
        XCTAssertFalse(model.syncing)
        XCTAssertNil(model.lastSyncedAt)
        XCTAssertEqual(model.error, transport.failure.localizedDescription)
        XCTAssertEqual(model.replica.clips[attachmentID]?.content?.value.representations["com.adobe.pdf"], bytes)
        checkButton(model, label: "Google Drive", value: L10n.tr("Ошибка обмена"))

        transport.rejectedName = nil
        await model.synchronize()

        XCTAssertEqual(transport.attempts, [textName, attachmentName, attachmentName])
        XCTAssertEqual(Set(transport.uploaded.keys), [textName, attachmentName])
        XCTAssertFalse(model.syncFailed)
        XCTAssertFalse(model.syncing)
        let exchanged = try XCTUnwrap(model.lastSyncedAt)
        checkButton(model, label: "Google Drive", value: L10n.tr("Последний обмен: ") +
            exchanged.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale)))
        XCTAssertNil(model.error, "The clipboard panel still shows the upload error after a successful retry")

        // A different operation can publish even the same message before a retry completes.
        let next = AttachmentRetryTransport(rejecting: attachmentName)
        model.provider = next
        await model.synchronize()
        XCTAssertTrue(model.syncFailed)
        next.rejectedName = nil
        model.error = next.failure.localizedDescription
        await model.synchronize()
        XCTAssertFalse(model.syncFailed)
        XCTAssertEqual(model.error, next.failure.localizedDescription)
    }

    private func checkButton(_ model: AppModel, label: String, value: String, connect: @escaping () -> Void = {},
                             activate: Bool = false, compact: Bool = false) {
        let view = SidebarStatusView(model: model, updates: model.updates, compact: compact, settings: {},
                                     connect: connect, showUpdates: {})
        let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        let width: CGFloat = compact ? 156 : 320
        if compact { host.sizingOptions = [] }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 180),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        if compact { XCTAssertEqual(host.bounds.width, width, accuracy: 1) }
        var nodes: [NSObject] = [host, window]
        var seen = Set<ObjectIdentifier>()
        func attribute(_ node: NSObject, _ name: String) -> AnyObject? {
            let selector = NSSelectorFromString(name)
            guard node.responds(to: selector) else { return nil }
            return node.perform(selector)?.takeUnretainedValue()
        }
        while let node = nodes.popLast(), seen.count < 200 {
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            if attribute(node, "accessibilityRole") as? String == "AXButton",
               ["accessibilityLabel", "accessibilityTitle"].contains(where: {
                   attribute(node, $0) as? String == label
               }) {
                XCTAssertEqual(attribute(node, "accessibilityValue") as? String, value)
                if activate {
                    guard node.responds(to: #selector(NSAccessibilityButton.accessibilityPerformPress)) else {
                        return XCTFail("Sync button does not expose AXPress")
                    }
                    XCTAssertTrue((node as AnyObject).accessibilityPerformPress())
                }
                return
            }
            nodes += attribute(node, "accessibilityChildren") as? [NSObject] ?? []
            nodes += attribute(node, "accessibilityChildrenInNavigationOrder") as? [NSObject] ?? []
        }
        XCTFail("Missing AXButton with label \(label)")
    }
}

@MainActor private final class AttachmentRetryTransport: SyncProvider {
    let displayName = "Fixture"
    let failure = GoogleDriveFailure(statusCode: 413, body: Data())
    var rejectedName: String?
    private(set) var attempts: [String] = []
    private(set) var uploaded: [String: Data] = [:]

    init(rejecting name: String) { rejectedName = name }

    func list() async throws -> [RemoteObject] {
        uploaded.keys.sorted().map { RemoteObject(id: $0, name: $0) }
    }

    func download(_ object: RemoteObject) async throws -> Data {
        try XCTUnwrap(uploaded[object.name])
    }

    func upload(name: String, ciphertext: Data) async throws {
        attempts.append(name)
        if name == rejectedName { throw failure }
        uploaded[name] = ciphertext
    }
}
