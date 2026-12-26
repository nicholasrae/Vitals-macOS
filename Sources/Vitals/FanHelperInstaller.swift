#if !MONITORING_ONLY
import CryptoKit
import Foundation

/// Builds the root step that installs the fan helper.
///
/// The app and the helper inside it belong to the user, so any program the user runs
/// could swap the helper before or during the password prompt. The root step therefore
/// copies it somewhere only root can write, checks that copy against the SHA-256 that
/// `bundle.sh` recorded, and only then lets it run as root.
///
/// This can't detect a copy of Vitals that was replaced as a whole, record included.
enum FanHelperInstaller {
    static let hashKey = "VitalsFanHelperSHA256"

    /// The recorded hash. It becomes part of a root command, so accept nothing but a
    /// plain SHA-256.
    static func expectedHash(from info: [String: Any]?) -> String? {
        guard let hash = info?[hashKey] as? String, hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return hash
    }

    static func matches(_ file: URL, hash: String) -> Bool {
        guard let data = try? Data(contentsOf: file) else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == hash
    }

    /// Any failure leaves an already installed helper as it was.
    static func script(source: String, destination: String, hash: String, owner: String = "root:wheel") -> String {
        let folder = quoted((destination as NSString).deletingLastPathComponent)
        return [
            "set -e",
            "/bin/mkdir -p \(folder)",
            // Created with access for its owner only.
            "stage=$(/usr/bin/mktemp -d \(folder)/.vitals.XXXXXXXX)",
            "trap '/bin/rm -rf \"$stage\"' EXIT",
            // Copy only the contents, not the file's attributes or access rules. The limit is
            // far above the helper's size, in case the file was swapped for an endless one.
            "[ -f \(quoted(source)) ]",
            "/usr/bin/head -c 10000000 \(quoted(source)) > \"$stage/helper\"",
            "[ \"$(/usr/bin/shasum -a 256 < \"$stage/helper\")\" = '\(hash)  -' ] || exit 3",
            "/usr/sbin/chown \(owner) \"$stage/helper\"",
            "/bin/chmod 4755 \"$stage/helper\"",
            "/bin/mv -f \"$stage/helper\" \(quoted(destination))",
        ].joined(separator: "; ")
    }

    /// Runs a shell script through AppleScript, which asks for the password when needed.
    ///
    /// The environment is fixed because other programs can set variables for every app the
    /// user opens, and the shell acts on some of them before the first line of the script.
    static func process(running shellScript: String, asAdministrator: Bool) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript(running: shellScript)
            + (asAdministrator ? " with administrator privileges" : "")]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    private static func appleScript(running shellScript: String) -> String {
        let escaped = shellScript
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escaped)\""
    }

    static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
#endif
