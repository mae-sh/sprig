/// A setting of the Mac that Search turns on or off, with how it's set now.
public struct SystemSwitch: Equatable, Sendable {
    public enum Setting: String, CaseIterable, Sendable {
        case darkMode, wifi, bluetooth, mute
        case nightShift, trueTone
        case hidesDock, hidesMenuBar
        case reduceMotion, reduceTransparency, increaseContrast
        case differentiateWithoutColour, greyscale, invertColours
    }

    public var setting: Setting
    /// Nil when macOS won't say yet, such as Bluetooth before sprig is allowed to use it.
    public var isOn: Bool?

    public init(_ setting: Setting, isOn: Bool?) {
        self.setting = setting
        self.isOn = isOn
    }
}

public extension SystemSwitch.Setting {
    var name: String {
        switch self {
        case .darkMode: "Dark Mode"
        case .wifi: "Wi-Fi"
        case .bluetooth: "Bluetooth"
        case .mute: "Mute"
        case .nightShift: "Night Shift"
        case .trueTone: "True Tone"
        case .hidesDock: "Dock Auto-Hide"
        case .hidesMenuBar: "Menu Bar Auto-Hide"
        case .reduceMotion: "Reduce Motion"
        case .reduceTransparency: "Reduce Transparency"
        case .increaseContrast: "Increase Contrast"
        case .differentiateWithoutColour: "Differentiate Without Colour"
        case .greyscale: "Greyscale"
        case .invertColours: "Invert Colours"
        }
    }

    /// What its Result is called.
    var title: String { "Toggle \(name)" }

    /// Other words `typed` can find it by.
    internal func keywords(for typed: String) -> [String] {
        // So "wifi off" and "turn on bluetooth" find it, but "on" alone doesn't find them all.
        otherNames + (typed.contains(" ") ? ["Turn \(name) On Off"] : [])
    }

    private var otherNames: [String] {
        switch self {
        case .darkMode: ["Dark Mode", "Light Mode", "Appearance"]
        case .mute: ["Unmute"]
        case .hidesDock: ["Hide Dock", "Show Dock"]
        case .hidesMenuBar: ["Hide Menu Bar", "Show Menu Bar"]
        case .reduceMotion: ["Animations"]
        case .differentiateWithoutColour: ["Differentiate Without Color"]
        case .greyscale: ["Grayscale", "Black and White"]
        case .invertColours: ["Invert Colors"]
        case .wifi, .bluetooth, .nightShift, .trueTone, .reduceTransparency, .increaseContrast: []
        }
    }
}
