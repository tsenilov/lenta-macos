import AppKit
import Combine
import CryptoKit
import LentaCore
import Sparkle

/// Only linked into the disposable integration fixture, never into Lenta.
@main @MainActor final class SparkleFixture: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
    private let driver = AppUpdateService()
    private var updater: SPUUpdater?
    private var server: UpdateFeedServer?
    private var feed: URL?
    private var archive: URL?
    private var stageObserver: AnyCancellable?
    private var stages: [String] = []
    private var retriedStaleInstaller = false
    private var waitingForFreshCheck = false
    private let root = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
    private let pid = ProcessInfo.processInfo.processIdentifier
    private var expected: String { Bundle.main.infoDictionary!["FixtureVersion"] as! String }
    private var nativeEntry: Bool { Bundle.main.infoDictionary?["FixtureNativeEntry"] as? Bool == true }
    private var target: Bundle = .main
    private var version: String { target.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    static func main() {
        let app = NSApplication.shared
        let fixture = SparkleFixture()
        app.setActivationPolicy(.accessory)
        app.delegate = fixture
        withExtendedLifetime(fixture) { app.run() }
    }

    private func record(_ state: String, _ detail: String = "") {
        let data: [String: Any] = ["state": state, "detail": detail, "pid": pid,
            "version": version, "stages": stages, "bytes": driver.downloadedBytes]
        do {
            let file = state == "reopened" ? "reopened.json" : "receipt.json"
            try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
                .write(to: root.appendingPathComponent(file), options: .atomic)
        } catch { Darwin.exit(3) }
    }

    private func stop(_ message: String) -> Never {
        record("failure", message)
        Darwin.exit(2)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let id = Bundle.main.bundleIdentifier, id.hasPrefix("org.lenta.qa.sparkle."),
              root.lastPathComponent == id, Bundle.main.bundleURL.lastPathComponent == "Probe.app" else { Darwin.exit(4) }
        if Bundle.main.infoDictionary?["FixtureSeparateHost"] as? Bool == true {
            let url = root.appendingPathComponent("Lenta.app", isDirectory: true)
            guard url.resolvingSymlinksInPath().path == url.path, let host = Bundle(url: url),
                  host.bundleIdentifier == id + ".host",
                  host.infoDictionary?["SURelaunchHostBundle"] as? Bool == !nativeEntry,
                  host.infoDictionary?["CFBundleExecutable"] as? String == (nativeEntry ? "Lenta" : "SmokeLauncher"),
                  host.infoDictionary?["SUPublicEDKey"] as? String == Bundle.main.infoDictionary?["SUPublicEDKey"] as? String
            else { stop("unexpected host") }
            target = host
        }
        Task { @MainActor in
            do { try await exercise() }
            catch { stop(error.localizedDescription) }
        }
    }

    // Sparkle relaunched Probe. Start the installed executable with
    // explicit smoke arguments, never relying on inherited argv or HOME.
    private func openInstalledHost() async throws {
        let home = root.appendingPathComponent("home")
        let temporary = root.appendingPathComponent("temp")
        let output = root.appendingPathComponent("reopened.json")
        let binary = root.appendingPathComponent("Lenta.app/Contents/MacOS/Lenta")
        let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("receipt.json")))
        let digest = try Data(contentsOf: root.appendingPathComponent("installed.sha256"))
        guard let prior = receipt as? [String: Any], prior["state"] as? String == "installing",
              let priorPID = prior["pid"] as? Int32, priorPID != pid, priorPID > 1,
              prior["version"] as? String != version,
              target.bundleURL.path == root.appendingPathComponent("Lenta.app").path,
              target.executableURL?.path == binary.path,
              binary.resolvingSymlinksInPath().path == binary.path,
              try Data(SHA256.hash(data: Data(contentsOf: binary))) == digest,
              [home, temporary, root.appendingPathComponent("smoke-storage")].allSatisfy({
                  $0.resolvingSymlinksInPath().path == $0.path && FileManager.default.fileExists(atPath: $0.path)
              }),
              !FileManager.default.fileExists(atPath: output.path)
        else { stop("missing private restart fixture") }
        let app = Process()
        app.executableURL = binary
        let historyOnly = Bundle.main.infoDictionary?["FixtureHistoryOnly"] as? Bool == true
        let pipe = Pipe()
        var args = ["--smoke-test-output", output.path]
        if historyOnly {
            let text = try String(contentsOf: root.appendingPathComponent("history-id"), encoding: .utf8)
            let storage = home.appendingPathComponent("Library/Application Support/Lenta")
            guard UUID(uuidString: text) != nil, storage.resolvingSymlinksInPath().path == storage.path,
                  !FileManager.default.fileExists(atPath: storage.path) else { stop("invalid history fixture") }
            try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: root.appendingPathComponent("smoke-storage"), to: storage)
            args = ["--verify-preserved-clip", text]
            app.standardOutput = pipe
        }
        app.arguments = args + ["-recordingEnabled", "NO", "-mouse.enabled", "NO", "-updates.automatic", "NO"]
        app.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path,
                           "TMPDIR": temporary.path + "/", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        app.currentDirectoryURL = temporary
        try app.run()
        guard app.processIdentifier > 1, app.processIdentifier != pid, app.processIdentifier != priorPID
        else { stop("unexpected installed application") }
        try Data("\(app.processIdentifier)\n".utf8).write(to: root.appendingPathComponent("launched.pid"),
                                                         options: .withoutOverwriting)
        for _ in 0..<300 {
            if !app.isRunning { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if app.isRunning {
            app.terminate()
            stop("installed application timed out")
        }
        guard app.terminationReason == .exit, app.terminationStatus == 0 else { stop("installed app failed") }
        var event: [String: Any] = ["previous": priorPID, "probe": pid, "host": app.processIdentifier,
                                    "version": version, "binary": digest.base64EncodedString()]
        if historyOnly {
            let result = pipe.fileHandleForReading.readDataToEndOfFile()
            guard String(decoding: result, as: UTF8.self).split(separator: "\n").contains("LENTA_UPDATE_HISTORY_PRESERVED")
            else { stop("installed app did not verify history") }
            event["favorite"] = args[1]
            event["result"] = "LENTA_UPDATE_HISTORY_PRESERVED"
        }
        try JSONSerialization.data(withJSONObject: event).write(to: root.appendingPathComponent("handoff.json"),
                                                               options: .withoutOverwriting)
    }

    private func exercise() async throws {
        // Derive the location from the actual bundle after relaunch. Launch
        // Services need not preserve the old process environment or arguments.
        let vault = try Vault(rawKey: Data(repeating: 17, count: 32))
        let journal = try EncryptedFileJournal(directory: root.appendingPathComponent("Journal"), cipher: vault)
        let history = try HistorySession(device: "qa", journal: journal, cipher: vault)
        let card = UUID(uuidString: "4EBDF0F3-6938-4AF3-94F5-C728A36329A1")!
        let text = "Lenta QA • История"
        if version == expected || !history.replica.visible.isEmpty {
            guard history.replica.visible.map(\.id) == [card],
                  let clip = history.replica.visible.first, clip.isFavorite,
                  clip.content?.value.text == text else { stop("missing history") }
            if version == expected {
                if nativeEntry {
                    try await openInstalledHost()
                } else {
                    record("reopened")
                }
                NSApp.terminate(nil)
                return
            }
        } else {
            guard !FileManager.default.fileExists(atPath: root.appendingPathComponent("receipt.json").path)
            else { stop("history missing after rejection") }
            try history.change(.insert(ClipContent(kind: .text, text: text, source: "QA",
                deviceName: "QA", fingerprint: "test")), clipID: card)
            try history.change(.favorite(true), clipID: card)
        }
        let xml = try Data(contentsOf: root.appendingPathComponent("appcast.xml"))
        let path = try String(contentsOf: root.appendingPathComponent("endpoint"), encoding: .utf8)
        guard let url = URL(string: path), url.scheme == "http", url.host == "127.0.0.1",
              url.port != nil else { stop("invalid fixture endpoint") }
        archive = url
        let server = UpdateFeedServer(xml: xml)
        self.server = server
        feed = try await server.start()
        let controller = SPUUpdater(hostBundle: target, applicationBundle: .main, userDriver: driver, delegate: self)
        updater = controller
        controller.automaticallyChecksForUpdates = false
        controller.automaticallyDownloadsUpdates = false
        controller.sendsSystemProfile = false
        try controller.start()
        // A single approval consumes the ready reply synchronously. Observe
        // transitions directly so even very short stages appear in the receipt.
        stageObserver = driver.$stage.sink { [weak self] stage in
            guard let self, self.stages.last != stage else { return }
            self.stages.append(stage)
            if stage == "installing" {
                guard self.driver.downloadedBytes > 0, self.stages.contains("ready") else {
                    self.stop("missing download or ready callback")
                }
                self.record("installing")
            }
        }
        controller.checkForUpdates()
        var confirmed = false
        for _ in 0..<900 {
            let stage = driver.stage
            if stage == "available" {
                guard !confirmed, driver.offeredVersion == expected else { stop("unexpected offer") }
                confirmed = true
                driver.installAndRestart(version: expected)
            } else if stage == "ready" {
                stop("second action required")
            } else if stage == "error", !waitingForFreshCheck {
                // Sparkle dispatches abortUpdate on the main queue after the
                // driver's acknowledgement. Only didAbort carries the codes.
                try await Task.sleep(nanoseconds: 5_000_000_000)
                stop("missing Sparkle abort callback")
            } else if stage == "current" {
                stop(driver.status)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        stop("update timed out")
    }

    func feedURLString(for updater: SPUUpdater) -> String? { feed?.absoluteString }
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard let archive, item.fileURL == archive else { throw UpdateReleaseError.unsafeAddress }
    }
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let failure = error as NSError
        // After the rejection case the installer service can still be exiting.
        // Retry only before an offer, without accepting a partial download.
        if !retriedStaleInstaller, !stages.contains("available"), driver.downloadedBytes == 0,
           failure.domain == SUSparkleErrorDomain, failure.code == Int(SUError.resumeAppcastError.rawValue) {
            retriedStaleInstaller = true
            waitingForFreshCheck = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                for _ in 0..<20 where updater.sessionInProgress { try? await Task.sleep(for: .milliseconds(50)) }
                guard !updater.sessionInProgress else { stop("installer did not settle") }
                driver.stage = "idle"
                waitingForFreshCheck = false
                updater.checkForUpdates()
            }
            return
        }
        var chain: [String] = []
        var current: NSError? = error as NSError
        while let issue = current, chain.count < 8 {
            chain.append("\(issue.domain):\(issue.code)")
            current = issue.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        record("aborted", chain.joined(separator: " "))
        Darwin.exit(1)
    }
}
