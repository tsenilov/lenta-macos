import Foundation
import LentaCore

/// Linked only to the previous checkout. Lenta itself migrates the profile
/// between these two calls, using its synchronous --verify-preserved-clip entry.
@main @MainActor enum SparkleHistoryFixture {
    static func main() throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        let home = root.appendingPathComponent("seed-home")
        let local = home.appendingPathComponent("Library/Application Support/Lenta/Local")
        guard args.count == 3, let clip = UUID(uuidString: args[2]),
              root.lastPathComponent.hasPrefix("org.lenta.qa.sparkle."),
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == home.path,
              local.resolvingSymlinksInPath().path == local.path else { throw HistoryError.invalidOperation }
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
