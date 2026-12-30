import Foundation

public struct ExtractionResult: Sendable, Equatable {
    public let archiveURL: URL
    public let destinationURL: URL
    public let toolUsed: String
    public let succeeded: Bool
    public let message: String
}

/// Safe auto-extractor for completed torrents supporting `.zip`, `.tar`, `.tar.gz`/`.tgz`,
/// `.tar.bz2`, `.tar.xz`, and optional `.7z` / `.rar` (when `7zz`/`7z`/`unrar` is installed).
public enum ArchiveExtractor {
    public static let supportedExtensions: Set<String> = ["zip", "tar", "tgz", "7z", "rar"]

    public static func isArchive(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".tar.gz") || name.hasSuffix(".tar.bz2") || name.hasSuffix(".tar.xz") {
            return true
        }
        return supportedExtensions.contains(url.pathExtension.lowercased())
    }

    public static func findArchives(in rootURL: URL) -> [URL] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue {
            return isArchive(rootURL) ? [rootURL] : []
        }
        guard let en = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var found: [URL] = []
        for case let fileURL as URL in en {
            if isArchive(fileURL) { found.append(fileURL) }
        }
        return found
    }

    /// Validates archive member paths to prevent Zip-Slip / path-traversal extraction outside `destinationDirectory`.
    public static func validateArchiveEntries(_ entries: [String]) -> String? {
        for raw in entries {
            let entry = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
            guard !entry.isEmpty else { continue }
            if entry.contains("\0") {
                return "Unsafe archive entry rejected (NUL byte)."
            }
            if entry.hasPrefix("/") || entry.hasPrefix("\\") {
                return "Unsafe absolute archive entry rejected: '\(entry)'"
            }
            if entry.count >= 2 && entry[entry.index(after: entry.startIndex)] == ":" && entry.first?.isLetter == true {
                return "Unsafe drive-prefixed archive entry rejected: '\(entry)'"
            }
            let normalized = entry.replacingOccurrences(of: "\\", with: "/")
            if normalized.split(separator: "/").contains("..") {
                return "Unsafe path-traversal archive entry rejected: '\(entry)'"
            }
        }
        return nil
    }

    private static func inspectWithBSDTar(archivePath: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = ["-tf", "--", archivePath]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let listing = String(decoding: data, as: UTF8.self)
            return validateArchiveEntries(listing.components(separatedBy: "\n"))
        } catch {
            return nil
        }
    }

    public static func extract(archiveURL: URL, to destinationDirectory: URL) -> ExtractionResult {
        let fm = FileManager.default
        let absArchive = archiveURL.standardizedFileURL.path
        let absDest = destinationDirectory.standardizedFileURL.path
        try? fm.createDirectory(at: destinationDirectory.standardizedFileURL, withIntermediateDirectories: true)

        let name = archiveURL.lastPathComponent.lowercased()
        let ext = archiveURL.pathExtension.lowercased()

        let executable: String
        let args: [String]
        let label: String

        if ext == "zip" {
            if let unsafeReason = inspectWithBSDTar(archivePath: absArchive) {
                return ExtractionResult(archiveURL: archiveURL, destinationURL: destinationDirectory, toolUsed: "ditto", succeeded: false, message: unsafeReason)
            }
            executable = "/usr/bin/ditto"
            args = ["-x", "-k", "--", absArchive, absDest]
            label = "ditto"
        } else if name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz")
            || name.hasSuffix(".tar.bz2") || name.hasSuffix(".tar.xz") || ext == "tar" {
            if let unsafeReason = inspectWithBSDTar(archivePath: absArchive) {
                return ExtractionResult(archiveURL: archiveURL, destinationURL: destinationDirectory, toolUsed: "tar", succeeded: false, message: unsafeReason)
            }
            executable = "/usr/bin/tar"
            args = ["-xf", absArchive, "-C", absDest, "--no-same-owner", "--no-same-permissions"]
            label = "tar"
        } else if ext == "7z" {
            guard let sevenZ = findExecutable(named: ["7zz", "7z", "7za"]) else {
                return ExtractionResult(
                    archiveURL: archiveURL,
                    destinationURL: destinationDirectory,
                    toolUsed: "7z",
                    succeeded: false,
                    message: "7z archive skipped: install 'sevenzip' (7zz) via Homebrew to extract .7z files."
                )
            }
            executable = sevenZ
            args = ["x", "-y", "-o\(absDest)", "--", absArchive]
            label = "7z"
        } else if ext == "rar" {
            guard let unrar = findExecutable(named: ["unrar", "bsdtar"]) else {
                return ExtractionResult(
                    archiveURL: archiveURL,
                    destinationURL: destinationDirectory,
                    toolUsed: "unrar",
                    succeeded: false,
                    message: "RAR archive skipped: install 'unrar' to extract .rar files."
                )
            }
            executable = unrar
            if unrar.hasSuffix("bsdtar") {
                if let unsafeReason = inspectWithBSDTar(archivePath: absArchive) {
                    return ExtractionResult(archiveURL: archiveURL, destinationURL: destinationDirectory, toolUsed: "bsdtar", succeeded: false, message: unsafeReason)
                }
                args = ["-xf", absArchive, "-C", absDest, "--no-same-owner", "--no-same-permissions"]
            } else {
                args = ["x", "-o+", "-y", "--", absArchive, absDest + "/"]
            }
            label = URL(fileURLWithPath: unrar).lastPathComponent
        } else {
            return ExtractionResult(
                archiveURL: archiveURL,
                destinationURL: destinationDirectory,
                toolUsed: "none",
                succeeded: false,
                message: "Unsupported archive type: \(ext)"
            )
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardError = pipe
        proc.standardOutput = pipe

        do {
            try proc.run()
            // Drain stdout/stderr before waitUntilExit() to avoid deadlocking if output exceeds the pipe buffer.
            let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let output = String(data: outputData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if proc.terminationStatus == 0 {
                return ExtractionResult(
                    archiveURL: archiveURL,
                    destinationURL: destinationDirectory,
                    toolUsed: label,
                    succeeded: true,
                    message: "Extracted \(archiveURL.lastPathComponent) via \(label)."
                )
            }
            return ExtractionResult(
                archiveURL: archiveURL,
                destinationURL: destinationDirectory,
                toolUsed: label,
                succeeded: false,
                message: "Extraction failed (\(proc.terminationStatus)): \(output)"
            )
        } catch {
            return ExtractionResult(
                archiveURL: archiveURL,
                destinationURL: destinationDirectory,
                toolUsed: label,
                succeeded: false,
                message: "Extraction launch error: \(error.localizedDescription)"
            )
        }
    }

    private static func findExecutable(named candidates: [String]) -> String? {
        let searchDirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        let fm = FileManager.default
        for name in candidates {
            for dir in searchDirs {
                let path = "\(dir)/\(name)"
                if fm.isExecutableFile(atPath: path) {
                    return path
                }
            }
        }
        return nil
    }
}
