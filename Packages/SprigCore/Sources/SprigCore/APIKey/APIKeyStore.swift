/// Where the API key is kept: the Keychain in sprig, never user defaults. Tests keep it in memory.
public protocol APIKeyStore: Sendable {
    /// The key, or nil when none is saved.
    func read() throws -> String?
    /// Saves `key`, replacing any saved before.
    func save(_ key: String) throws
    /// Forgets the key. Does nothing when none is saved.
    func delete() throws
}
