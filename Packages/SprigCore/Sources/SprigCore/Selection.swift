import CoreGraphics

/// The text highlighted in another app at the moment the hotkey is pressed, with what sprig could
/// learn about it.
public struct Selection: Equatable, Sendable {
    public var text: String
    /// Whether the text can be replaced where it is; nil when Accessibility can't tell.
    public var isEditable: Bool?
    /// Where the text is on screen, in the window server's coordinates (the main screen's top-left
    /// corner is the origin and y goes down), as Accessibility reports it; nil when unknown.
    public var bounds: CGRect?
    /// The app it was selected in, where results go back to.
    public var app: SourceApp

    public init(text: String, isEditable: Bool?, bounds: CGRect?, app: SourceApp) {
        self.text = text
        self.isEditable = isEditable
        self.bounds = bounds
        self.app = app
    }
}

/// The app a Selection was read from.
public struct SourceApp: Equatable, Sendable {
    public var processID: pid_t
    public var name: String?

    public init(processID: pid_t, name: String?) {
        self.processID = processID
        self.name = name
    }
}
