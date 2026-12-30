import AppKit
import ApplicationServices
import CoreAudio
import CoreBluetooth
import CoreWLAN
import SprigCore

/// Reads and flips the settings Search can switch. Dark Mode and the hiding of the Dock and menu
/// bar are only read here; MacDesktop flips them through System Events.
///
/// macOS has public calls only for Wi-Fi and sound. For Bluetooth, Night Shift, True Tone and
/// Greyscale these are the ones it uses itself, looked up as sprig runs: a setting whose call is
/// missing isn't offered. The other accessibility settings can be changed by System Settings alone,
/// so sprig presses the switch there.
@MainActor
enum MacSwitches {
    /// Every setting this Mac can switch, and how it's set. Never makes macOS ask for permission.
    static func current() -> [SystemSwitch] {
        SystemSwitch.Setting.allCases.compactMap { setting in
            // Even reading Bluetooth's state needs permission.
            if setting == .bluetooth, CBManager.authorization != .allowedAlways {
                return Bluetooth.isAvailable ? SystemSwitch(setting, isOn: nil) : nil
            }
            return isOn(setting).map { SystemSwitch(setting, isOn: $0) }
        }
    }

    static func toggle(_ setting: SystemSwitch.Setting) async throws {
        if setting == .bluetooth { try await Bluetooth.allow() }
        guard let isOn = isOn(setting) else {
            throw MacDesktop.Failure(errorDescription: "This Mac can't switch it.")
        }
        if let page = SettingsSwitch(setting) {
            try await page.press()
        } else {
            try set(setting, to: !isOn)
        }
        // Bluetooth takes a moment, and some of these calls don't say when they fail.
        for _ in 0..<50 {
            if self.isOn(setting) == !isOn { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw MacDesktop.Failure(errorDescription: "macOS didn't change it.")
    }

    /// Whether `setting` is on, or nil when this Mac doesn't have it.
    static func isOn(_ setting: SystemSwitch.Setting) -> Bool? {
        switch setting {
        case .darkMode: preference("AppleInterfaceStyle", in: kCFPreferencesAnyApplication) as? String == "Dark"
        case .hidesDock: preference("autohide", in: "com.apple.dock" as CFString) as? Bool ?? false
        case .hidesMenuBar: preference("_HIHideMenuBar", in: kCFPreferencesAnyApplication) as? Bool ?? false
        case .wifi: CWWiFiClient.shared().interface()?.powerOn()
        case .bluetooth: Bluetooth.isOn
        case .mute: Sound.isMuted
        case .nightShift: Display.nightShift
        case .trueTone: Display.trueTone
        case .greyscale: Greyscale.isOn
        case .reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        case .reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        case .increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        case .differentiateWithoutColour: NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        case .invertColours: NSWorkspace.shared.accessibilityDisplayShouldInvertColors
        }
    }

    private static func set(_ setting: SystemSwitch.Setting, to isOn: Bool) throws {
        switch setting {
        case .wifi: try CWWiFiClient.shared().interface()?.setPower(isOn)
        case .bluetooth: Bluetooth.set(isOn)
        case .mute: Sound.setMuted(isOn)
        case .nightShift: Display.setNightShift(isOn)
        case .trueTone: Display.setTrueTone(isOn)
        case .greyscale: Greyscale.set(isOn)
        // Not set here: System Events or System Settings does it.
        case .darkMode, .hidesDock, .hidesMenuBar, .reduceMotion, .reduceTransparency, .increaseContrast,
             .differentiateWithoutColour, .invertColours: break
        }
    }

    private static func preference(_ key: String, in app: CFString) -> Any? {
        CFPreferencesAppSynchronize(app)
        return CFPreferencesCopyAppValue(key as CFString, app)
    }

    /// The function called `name` in the library at `path`, or nil when this macOS has none.
    private static func function<T>(_ name: String, in path: String, as type: T.Type) -> T? {
        guard let library = dlopen(path, RTLD_LAZY), let symbol = dlsym(library, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    // MARK: Bluetooth

    @MainActor
    private enum Bluetooth {
        private static let library = "/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth"
        private static let getPower = function("IOBluetoothPreferenceGetControllerPowerState", in: library, as: (@convention(c) () -> Int32).self)
        private static let setPower = function("IOBluetoothPreferenceSetControllerPowerState", in: library, as: (@convention(c) (Int32) -> Void).self)

        static var isAvailable: Bool { getPower != nil && setPower != nil }
        static var isOn: Bool? { isAvailable ? getPower.map { $0() != 0 } : nil }
        static func set(_ isOn: Bool) { setPower?(isOn ? 1 : 0) }

        /// Has macOS ask the user, the first time, and waits for the answer.
        static func allow() async throws {
            if CBManager.authorization == .notDetermined {
                let asking = CBCentralManager(delegate: nil, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
                for _ in 0..<600 where CBManager.authorization == .notDetermined {
                    try await Task.sleep(for: .milliseconds(100))
                }
                withExtendedLifetime(asking) {}
            }
            guard CBManager.authorization == .allowedAlways else {
                throw MacDesktop.Failure(errorDescription: "Allow sprig in System Settings › Privacy & Security › Bluetooth.")
            }
        }
    }

    // MARK: Sound

    private enum Sound {
        /// Nil when the sound goes to something that can't be muted, such as some displays.
        static var isMuted: Bool? {
            guard let device else { return nil }
            var address = mute
            var settable: DarwinBoolean = false
            guard AudioObjectHasProperty(device, &address),
                  AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue
            else { return nil }
            return read(device, address).map { $0 != 0 }
        }

        static func setMuted(_ isMuted: Bool) {
            guard let device else { return }
            var address = mute
            var value: UInt32 = isMuted ? 1 : 0
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        }

        private static let mute = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain
        )

        /// What sound plays through now.
        private static var device: AudioObjectID? {
            read(AudioObjectID(kAudioObjectSystemObject), AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
            )).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
        }

        private static func read(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> UInt32? {
            var address = address
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
        }
    }

    // MARK: Display

    @MainActor
    private enum Display {
        private typealias Get = @convention(c) (AnyObject, Selector) -> Bool
        private typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Bool
        private typealias GetStatus = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool

        private static let blueLight = client("CBBlueLightClient")
        private static let colourTone = client("CBTrueToneClient")

        static var nightShift: Bool? {
            guard let blueLight, get("supported", from: blueLight) == true,
                  let getStatus = method("getBlueLightStatus:", of: blueLight, as: GetStatus.self)
            else { return nil }
            // The status is a 40-byte struct whose second byte says whether Night Shift is on.
            // There's room to spare here in case it grows.
            return withUnsafeTemporaryAllocation(byteCount: 256, alignment: 16) { status in
                status.initializeMemory(as: UInt8.self, repeating: 0)
                guard getStatus(blueLight, Selector(("getBlueLightStatus:")), status.baseAddress!) else { return nil }
                return status[1] != 0
            }
        }

        static var trueTone: Bool? {
            guard let colourTone, get("supported", from: colourTone) == true, get("available", from: colourTone) == true else { return nil }
            return get("enabled", from: colourTone)
        }

        static func setNightShift(_ isOn: Bool) { set(isOn, on: blueLight) }
        static func setTrueTone(_ isOn: Bool) { set(isOn, on: colourTone) }

        private static func client(_ name: String) -> NSObject? {
            guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil else { return nil }
            return (NSClassFromString(name) as? NSObject.Type)?.init()
        }

        private static func method<T>(_ name: String, of object: NSObject, as type: T.Type) -> T? {
            let selector = Selector(name)
            guard object.responds(to: selector) else { return nil }
            return unsafeBitCast(object.method(for: selector), to: type)
        }

        private static func get(_ name: String, from object: NSObject) -> Bool? {
            method(name, of: object, as: Get.self).map { $0(object, Selector(name)) }
        }

        private static func set(_ isOn: Bool, on object: NSObject?) {
            guard let object, let setEnabled = method("setEnabled:", of: object, as: Set.self) else { return }
            _ = setEnabled(object, Selector(("setEnabled:")), isOn)
        }
    }

    // MARK: Accessibility

    @MainActor
    private enum Greyscale {
        private static let library = "/System/Library/PrivateFrameworks/UniversalAccess.framework/UniversalAccess"
        private static let getter = function("UAGrayscaleIsEnabled", in: library, as: (@convention(c) () -> Bool).self)
        private static let setter = function("UAGrayscaleSetEnabled", in: library, as: (@convention(c) (Bool) -> Void).self)

        static var isOn: Bool? { setter == nil ? nil : getter.map { $0() } }
        static func set(_ isOn: Bool) { setter?(isOn) }
    }

    /// A switch in System Settings › Accessibility, pressed the way VoiceOver would. The window stays
    /// in the background, unless it's on another Space: it can't be reached there, so it comes to
    /// the front for a moment.
    @MainActor
    private struct SettingsSwitch {
        private static let bundleID = "com.apple.systempreferences"
        private let page: String
        /// What System Settings calls the switch, whatever language it's in.
        private let identifier: String

        init?(_ setting: SystemSwitch.Setting) {
            switch setting {
            case .reduceMotion: (page, identifier) = ("Motion", "AX_REDUCE_MOTION")
            case .reduceTransparency: (page, identifier) = ("Display", "AX_REDUCE_TRANSPARENCY")
            case .increaseContrast: (page, identifier) = ("Display", "AX_INCREASE_CONTRAST")
            case .differentiateWithoutColour: (page, identifier) = ("Display", "AX_DIFFERENTIATE_WITHOUT_COLOR")
            case .invertColours: (page, identifier) = ("Display", "AX_INVERT_COLOR")
            default: return nil
            }
        }

        func press() async throws {
            guard AXIsProcessTrusted() else {
                throw MacDesktop.Failure(errorDescription: "Allow sprig in System Settings › Privacy & Security › Accessibility.")
            }
            let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            let link = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?\(page)")!
            var app: NSRunningApplication = try await NSWorkspace.shared.open(link, configuration: configuration)
            var element = AXUIElementCreateApplication(app.processIdentifier)

            let previous = NSWorkspace.shared.frontmostApplication
            var cameForward = false
            var pressed = false
            for attempt in 0..<60 where !pressed {
                try await Task.sleep(for: .milliseconds(100))
                AXUIElementSetMessagingTimeout(element, 1)
                // While it launches, System Settings can lose the last part of the link and stop at
                // Accessibility's own page, so the link is opened again until the switch shows.
                if attempt % 10 == 9 {
                    if attempt > 10, (attribute(kAXWindowsAttribute, of: element) as? [AXUIElement] ?? []).isEmpty {
                        cameForward = true
                        configuration.activates = true
                    }
                    // A new copy, if the first link reached one that was just quitting.
                    app = try await NSWorkspace.shared.open(link, configuration: configuration)
                    element = AXUIElementCreateApplication(app.processIdentifier)
                    configuration.activates = false
                }
                if let found = find(in: element) {
                    // "Cannot complete" is what a slow answer looks like: the press may have worked,
                    // and a second one would undo it. toggle(_:) checks the setting itself.
                    pressed = [.success, .cannotComplete].contains(AXUIElementPerformAction(found, kAXPressAction as CFString))
                }
            }
            if !wasRunning {
                // Closed too soon, it doesn't save the change.
                if pressed { try await Task.sleep(for: .milliseconds(500)) }
                app.terminate()
                // A link opened while it's still quitting would be lost.
                for _ in 0..<30 where !app.isTerminated {
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            if cameForward, let url = previous?.bundleURL, previous?.processIdentifier != app.processIdentifier {
                let back = NSWorkspace.OpenConfiguration()
                back.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: back)
            }
            if !pressed { throw MacDesktop.Failure(errorDescription: "System Settings didn't show its switch.") }
        }

        private func find(in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
            if attribute(kAXIdentifierAttribute, of: element) as? String == identifier { return element }
            guard depth < 25 else { return nil }
            for child in attribute(kAXChildrenAttribute, of: element) as? [AXUIElement] ?? [] {
                if let found = find(in: child, depth: depth + 1) { return found }
            }
            return nil
        }

        private func attribute(_ name: String, of element: AXUIElement) -> Any? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
    }
}
