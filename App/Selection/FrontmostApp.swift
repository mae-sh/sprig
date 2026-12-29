import AppKit
import SprigCore

extension NSRunningApplication {
    /// The frontmost app, where the Selection is read and Insert goes; nil when it's sprig itself.
    static var frontmostOther: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        return app
    }

    var sourceApp: SourceApp {
        SourceApp(processID: processIdentifier, name: localizedName)
    }
}
