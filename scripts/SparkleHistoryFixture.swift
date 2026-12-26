import Foundation
import LentaCore

/// Linked only to the previous checkout. Lenta itself migrates the profile
/// between these two calls, using its synchronous --verify-preserved-clip entry.
@main @MainActor enum SparkleHistoryFixture {
    static func main() {
        do { try seed() }
        catch { fputs("History fixture failed: \(error)\n", stderr); exit(1) }
    }

    static func seed() throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        let home = root.appendingPathComponent("seed-home")
        let local = home.appendingPathComponent("Library/Application Support/Lenta/Local")
        guard args.count == 3, let clip = UUID(uuidString: args[2]),
              root.lastPathComponent.hasPrefix("org.lenta.qa.sparkle.") else { throw LentaError.message("invalid case") }
        // Foundation can shorten /private/var to /var for the resolved executable.
        let env = ProcessInfo.processInfo.environment
        guard let fixed = env["CFFIXED_USER_HOME"], env["HOME"] == fixed,
              URL(fileURLWithPath: fixed).resolvingSymlinksInPath().path == home.path else {
            throw LentaError.message("invalid home")
        }
        guard local.resolvingSymlinksInPath().path == local.path else { throw LentaError.message("invalid local") }
        let keys: HistoryKeys
        switch args[1] {
        case "legacy":
            guard !FileManager.default.fileExists(atPath: local.path) else { throw HistoryError.invalidOperation }
            let store = try LocalSecretStore(directory: local)
            let key = try Vault.randomKey()
            try store.set(key, account: "vault-key")
            keys = try HistoryKeys(record: key)
        case "append":
            let store = try LocalSecretStore(directory: local)
            keys = try store.historyKeys()
            guard keys.generation == .migrated else { throw HistoryError.invalidOperation }
        default:
            throw HistoryError.invalidOperation
        }
        let cipher = try Vault(rawKey: keys.journalKey)
        let journal = try EncryptedFileJournal(directory: local.appendingPathComponent(keys.journalName), cipher: cipher)
        let history = try HistorySession(device: "upgrade-fixture", journal: journal, cipher: cipher)
        guard history.replica.clips[clip] == nil else { throw HistoryError.invalidOperation }
        let content = ClipContent(kind: .text, text: "Lenta update preservation smoke", source: "Fixture",
                                  deviceName: "Synthetic Mac", fingerprint: clip.uuidString)
        try history.change(.insert(content), clipID: clip)
        try history.change(.favorite(true), clipID: clip)
    }
}
