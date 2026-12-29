/// A Result that does something to the Mac itself. Claude has no part in it.
public enum SystemCommand: String, CaseIterable, Sendable {
    case lock, sleep, darkMode, emptyBin, restart, shutDown, logOut

    public var name: String {
        switch self {
        case .lock: "Lock Screen"
        case .sleep: "Sleep"
        case .darkMode: "Toggle Dark Mode"
        case .emptyBin: "Empty Bin"
        case .restart: "Restart"
        case .shutDown: "Shut Down"
        case .logOut: "Log Out"
        }
    }

    /// Other words it can be found by.
    var keywords: [String] {
        switch self {
        case .lock, .sleep: []
        case .darkMode: ["Dark Mode", "Light Mode", "Appearance"]
        case .emptyBin: ["Empty Trash", "Trash", "Bin"]
        case .restart: ["Reboot"]
        case .shutDown: ["Shutdown", "Power Off", "Turn Off"]
        case .logOut: ["Logout", "Sign Out"]
        }
    }

    /// Whether Enter has to be pressed twice, because it closes everything or can't be undone.
    public var needsConfirmation: Bool {
        switch self {
        case .lock, .sleep, .darkMode: false
        case .emptyBin, .restart, .shutDown, .logOut: true
        }
    }
}

/// A page of System Settings.
public struct SettingsPage: Equatable, Sendable, Identifiable {
    /// The page's extension, which its link names.
    public var id: String
    public var name: String
    /// Other words it can be found by.
    var keywords: [String] = []

    /// The link that opens it.
    public var link: String { "x-apple.systempreferences:" + id }

    static let all: [SettingsPage] = [
        SettingsPage(id: "com.apple.SystemProfiler.AboutExtension", name: "About This Mac", keywords: ["Serial Number", "macOS Version"]),
        SettingsPage(id: "com.apple.Accessibility-Settings.extension", name: "Accessibility", keywords: ["VoiceOver", "Zoom"]),
        SettingsPage(id: "com.apple.AirDrop-Handoff-Settings.extension", name: "AirDrop & Handoff", keywords: ["AirPlay", "Continuity"]),
        SettingsPage(id: "com.apple.Appearance-Settings.extension", name: "Appearance", keywords: ["Accent Colour", "Accent Color"]),
        SettingsPage(id: "com.apple.systempreferences.AppleIDSettings", name: "Apple Account", keywords: ["Apple ID", "iCloud"]),
        SettingsPage(id: "com.apple.Battery-Settings.extension", name: "Battery", keywords: ["Energy", "Low Power Mode"]),
        SettingsPage(id: "com.apple.BluetoothSettings", name: "Bluetooth"),
        SettingsPage(id: "com.apple.ControlCenter-Settings.extension", name: "Control Centre", keywords: ["Control Center", "Menu Bar"]),
        SettingsPage(id: "com.apple.Date-Time-Settings.extension", name: "Date & Time", keywords: ["Time Zone", "Clock"]),
        SettingsPage(id: "com.apple.Desktop-Settings.extension", name: "Desktop & Dock", keywords: ["Mission Control", "Stage Manager", "Hot Corners", "Widgets"]),
        SettingsPage(id: "com.apple.Displays-Settings.extension", name: "Displays", keywords: ["Screen Resolution", "Brightness", "Night Shift", "Monitor"]),
        SettingsPage(id: "com.apple.Focus-Settings.extension", name: "Focus", keywords: ["Do Not Disturb"]),
        SettingsPage(id: "com.apple.systempreferences.GeneralSettings", name: "General"),
        SettingsPage(id: "com.apple.Internet-Accounts-Settings.extension", name: "Internet Accounts", keywords: ["Mail Accounts"]),
        SettingsPage(id: "com.apple.Keyboard-Settings.extension", name: "Keyboard", keywords: ["Keyboard Shortcuts", "Dictation", "Input Sources"]),
        SettingsPage(id: "com.apple.Localization-Settings.extension", name: "Language & Region"),
        SettingsPage(id: "com.apple.Lock-Screen-Settings.extension", name: "Lock Screen", keywords: ["Screen Saver"]),
        SettingsPage(id: "com.apple.LoginItems-Settings.extension", name: "Login Items & Extensions", keywords: ["Startup Items"]),
        SettingsPage(id: "com.apple.Mouse-Settings.extension", name: "Mouse"),
        SettingsPage(id: "com.apple.Network-Settings.extension", name: "Network", keywords: ["Ethernet", "DNS", "Firewall"]),
        SettingsPage(id: "com.apple.Notifications-Settings.extension", name: "Notifications"),
        SettingsPage(id: "com.apple.Print-Scan-Settings.extension", name: "Printers & Scanners"),
        SettingsPage(id: "com.apple.settings.PrivacySecurity.extension", name: "Privacy & Security", keywords: ["Permissions", "FileVault"]),
        SettingsPage(id: "com.apple.Screen-Time-Settings.extension", name: "Screen Time"),
        SettingsPage(id: "com.apple.Sharing-Settings.extension", name: "Sharing", keywords: ["Screen Sharing", "File Sharing", "Remote Login"]),
        SettingsPage(id: "com.apple.Siri-Settings.extension", name: "Siri", keywords: ["Apple Intelligence"]),
        SettingsPage(id: "com.apple.Software-Update-Settings.extension", name: "Software Update", keywords: ["macOS Update"]),
        SettingsPage(id: "com.apple.Sound-Settings.extension", name: "Sound", keywords: ["Volume", "Audio", "Microphone Input", "Speakers"]),
        SettingsPage(id: "com.apple.Spotlight-Settings.extension", name: "Spotlight"),
        SettingsPage(id: "com.apple.settings.Storage", name: "Storage", keywords: ["Disk Space"]),
        SettingsPage(id: "com.apple.Time-Machine-Settings.extension", name: "Time Machine", keywords: ["Backup"]),
        SettingsPage(id: "com.apple.Touch-ID-Settings.extension", name: "Touch ID & Password", keywords: ["Fingerprint", "Login Password"]),
        SettingsPage(id: "com.apple.Trackpad-Settings.extension", name: "Trackpad", keywords: ["Gestures"]),
        SettingsPage(id: "com.apple.Users-Groups-Settings.extension", name: "Users & Groups"),
        SettingsPage(id: "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension", name: "VPN"),
        SettingsPage(id: "com.apple.Wallpaper-Settings.extension", name: "Wallpaper", keywords: ["Desktop Picture", "Background"]),
        SettingsPage(id: "com.apple.wifi-settings-extension", name: "Wi-Fi", keywords: ["WiFi", "Wireless"]),
    ]
}
