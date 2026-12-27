#if !MONITORING_ONLY
import CryptoKit
import Darwin
import Foundation
import MachO

/// Builds the root step that installs the fan helper.
///
/// The app and the helper inside it belong to the user, so any program the user runs
/// could swap the helper before or during the password prompt. The root step therefore
/// copies it somewhere only root can write, checks that copy against the SHA-256 that
/// `bundle.sh` recorded, and only then lets it run as root.
///
/// This can't detect a copy of Vitals that was replaced as a whole, record included.
enum FanHelperInstaller {
    /// Read the section linked into the running executable, never a sidecar or plist.
    /// A plain SwiftPM build has no such section and cannot install a helper.
    static var embeddedHash: String? {
        let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        var size: UInt = 0
        guard let bytes = getsectiondata(header, "__TEXT", "__vitals_hash", &size),
              size == 64 else { return nil }
        return validatedHash(String(decoding: UnsafeBufferPointer(start: bytes, count: Int(size)), as: UTF8.self))
    }

    /// The digest becomes part of a root command, so accept only plain SHA-256.
    static func validatedHash(_ hash: String) -> String? {
        guard hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return hash
    }

    private static let sizeLimit = 10_000_000

    static func matches(_ file: URL, hash: String) -> Bool {
        // Restrict preflight to the same small, regular files that we stage.
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= sizeLimit,
              let data = try? handle.read(upToCount: sizeLimit + 1),
              data.count == info.st_size else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == hash
    }

    /// Any failure leaves an already installed helper as it was.
    static func script(source: String, destination: String, hash: String, owner: String = "root:wheel") -> String {
        guard validatedHash(hash) != nil else { return "exit 3" }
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
            "/usr/bin/head -c \(sizeLimit) \(quoted(source)) > \"$stage/helper\"",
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
