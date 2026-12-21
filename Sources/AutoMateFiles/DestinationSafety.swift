import Foundation

/// Places a rule from someone else (Hazel import, another Mac through sync) must not write to without the user setting it up by
/// hand: persistence points (LaunchAgents, shell profiles, `~/.ssh`), system folders and hidden folders.
public enum DestinationSafety {
    /// APFS and HFS+ are case-insensitive by default (`~/library/launchagents` is LaunchAgents), so paths are compared in lower
    /// case; a symlink on the way (`~/Desktop/x` → `~/Library/LaunchAgents`) is resolved for the part of the path that exists.
    public static func isProtected(_ raw: String, home: String = NSHomeDirectory()) -> Bool {
        let path = ((raw as NSString).expandingTildeInPath as NSString).standardizingPath
        // `/tmp` is a system symlink to `/private/tmp`; it stays an ordinary destination as before.
        let real = resolvingExistingPart(path)
        let resolved = real == "/private/tmp" || real.hasPrefix("/private/tmp/") ? String(real.dropFirst("/private".count)) : real
        return isProtectedLiteral(path.lowercased(), home: home.lowercased())
            || (resolved != path && isProtectedLiteral(resolved.lowercased(), home: resolvedHome(home).lowercased()))
    }

    /// Resolves symlinks in the longest existing ancestor and appends the rest unchanged.
    static func resolvingExistingPart(_ path: String) -> String {
        var existing = path
        var rest: [String] = []
        while !existing.isEmpty, existing != "/", !FileManager.default.fileExists(atPath: existing) {
            rest.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        guard let real = realpath(existing, nil) else { return path }
        defer { free(real) }
        return ([String(cString: real)] + rest).joined(separator: "/").replacingOccurrences(of: "//", with: "/")
    }

    private static func resolvedHome(_ home: String) -> String {
        guard let real = realpath(home, nil) else { return home }
        defer { free(real) }
        return String(cString: real)
    }

    private static func isProtectedLiteral(_ path: String, home: String) -> Bool {
        let systemPrefixes = ["/library", "/system", "/etc", "/usr", "/bin", "/sbin", "/private", "/var", "/opt"]
        if systemPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
        // `~/Library` is protected (LaunchAgents, Preferences…), but cloud drives (OneDrive, Google Drive, iCloud) live in
        // `~/Library/CloudStorage` and `~/Library/Mobile Documents`: ordinary user destinations.
        let cloud = [home + "/library/cloudstorage", home + "/library/mobile documents"]
        if cloud.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return false }
        if path == home + "/library" || path.hasPrefix(home + "/library/") { return true }
        return hasHiddenComponent(path)
    }

    /// A path component starting with a dot (`.ssh`, `.zshenv`, `.config`).
    public static func hasHiddenComponent(_ raw: String) -> Bool {
        raw.split(separator: "/").contains { $0.hasPrefix(".") && $0 != "." && $0 != ".." }
    }
}
