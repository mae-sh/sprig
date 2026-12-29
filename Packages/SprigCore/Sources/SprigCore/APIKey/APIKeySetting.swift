import Foundation
import Observation

/// The API key as Settings shows it: whether one is saved, with a way to save a pasted one and to
/// remove it. The key itself goes only to the key store, the Keychain, and is never shown again.
@MainActor
@Observable
public final class APIKeySetting {
    public private(set) var isSaved: Bool
    /// What went wrong with the Keychain, if anything did.
    public private(set) var warning: String?

    @ObservationIgnored private let keys: any APIKeyStore

    public init(keys: any APIKeyStore) {
        self.keys = keys
        isSaved = ((try? keys.read()) ?? nil)?.isEmpty == false
    }

    /// Saves a pasted key, without the white space a paste brings along. An empty paste changes
    /// nothing.
    public func save(_ pasted: String) {
        let key = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try keys.save(key)
            isSaved = true
            warning = nil
        } catch {
            warning = "sprig couldn't save the key in the Keychain."
        }
    }

    public func remove() {
        do {
            try keys.delete()
            isSaved = false
            warning = nil
        } catch {
            warning = "sprig couldn't remove the key from the Keychain."
        }
    }
}
