import Testing
import SprigCore

/// A key store whose every call fails, as a locked or refused Keychain does.
private struct BrokenKeyStore: APIKeyStore {
    struct Refused: Error {}
    func read() throws -> String? { throw Refused() }
    func save(_ key: String) throws { throw Refused() }
    func delete() throws { throw Refused() }
}

@MainActor
@Suite struct APIKeySettingTests {
    @Test func aPastedKeyIsSavedWithoutTheSpaceAroundIt() {
        let keys = MemoryKeyStore()
        let setting = APIKeySetting(keys: keys)
        #expect(!setting.isSaved)

        setting.save("  sk-ant-api03-pasted\n")

        #expect(keys.key == "sk-ant-api03-pasted")
        #expect(setting.isSaved)
        #expect(setting.warning == nil)
    }

    @Test func aKeySavedBeforeShowsAsSaved() {
        #expect(APIKeySetting(keys: MemoryKeyStore("sk-ant-api03-saved")).isSaved)
    }

    @Test func anEmptyPasteKeepsTheSavedKey() {
        let keys = MemoryKeyStore("sk-ant-api03-saved")

        APIKeySetting(keys: keys).save(" \n")

        #expect(keys.key == "sk-ant-api03-saved")
    }

    @Test func removingForgetsTheKey() {
        let keys = MemoryKeyStore("sk-ant-api03-saved")
        let setting = APIKeySetting(keys: keys)

        setting.remove()

        #expect(keys.key == nil)
        #expect(!setting.isSaved)
    }

    @Test func aKeychainThatRefusesSaysSo() {
        let setting = APIKeySetting(keys: BrokenKeyStore())

        setting.save("sk-ant-api03-pasted")

        #expect(!setting.isSaved)
        #expect(setting.warning == "sprig couldn't save the key in the Keychain.")
    }
}
