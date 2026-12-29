import Foundation

/// Where the `claude` CLI is installed, and the PATH it should run with.
public struct ClaudeLocation: Equatable, Sendable {
    public var executable: URL
    /// The user's login-shell PATH, when known. Apps started from Finder get only the system's
    /// minimal PATH.
    public var searchPath: String?

    public init(executable: URL, searchPath: String?) {
        self.executable = executable
        self.searchPath = searchPath
    }
}

/// Finds the `claude` CLI the way the user's Terminal would, and then where its installers put it.
public enum ClaudeLocator {
    /// Where Claude Code's installers put the binary, relative to the home folder when they
    /// don't start with "/".
    static let knownLocations = [
        ".local/bin/claude",
        ".claude/local/claude",
        "/opt/homebrew/bin/claude",
        "/usr/local/bin/claude",
        ".npm-global/bin/claude",
    ]

    /// The first executable `claude` on `searchPath`, else in a known install location.
    public static func find(searchPath: String?, home: String, isExecutable: (String) -> Bool) -> URL? {
        let onPath = (searchPath ?? "").split(separator: ":").map { "\($0)/claude" }
        let known = knownLocations.map { $0.hasPrefix("/") ? $0 : "\(home)/\($0)" }
        return (onPath + known).first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// Looks up the login-shell PATH and finds `claude` on this Mac.
    public static func locate() async -> ClaudeLocation? {
        let searchPath = await LoginShell.path()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let executable = find(searchPath: searchPath, home: home, isExecutable: FileManager.default.isExecutableFile(atPath:)) else {
            return nil
        }
        return ClaudeLocation(executable: executable, searchPath: searchPath)
    }
}

/// The user's login shell.
enum LoginShell {
    private static let marker = "__sprig_path__"

    /// The PATH the user's login shell sets up, or nil when it can't be read within a few seconds.
    static func path() async -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        // Login and interactive, as Terminal starts it, so PATH lines in .zshrc count too. Startup
        // files may print; the marker sets the PATH apart from anything else.
        process.arguments = ["-l", "-i", "-c", "printf '\\n\(marker)%s\\n' \"$PATH\""]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let printed: Data? = await withCheckedContinuation { continuation in
            process.terminationHandler = { process in
                let succeeded = process.terminationReason == .exit && process.terminationStatus == 0
                // The few lines printed sit in the pipe's buffer by now.
                continuation.resume(returning: succeeded ? output.fileHandleForReading.availableData : nil)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: nil)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if process.isRunning { process.terminate() }
            }
        }
        guard let printed else { return nil }
        let line = String(decoding: printed, as: UTF8.self)
            .split(separator: "\n")
            .last { $0.hasPrefix(marker) }
        return line.map { String($0.dropFirst(marker.count)) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}
