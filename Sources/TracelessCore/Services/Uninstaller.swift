import Foundation
import AppKit

public struct UninstallResult: Sendable {
    public let trashedCount: Int
    public let failedCount: Int
    public let freedBytes: Int64
    public let errors: [String]
    public let hasPermissionError: Bool
    public let failedItems: [ResidualItem]
    /// A kernel extension was removed; it stays loaded until the Mac restarts.
    public var needsRestart = false
    /// launchd jobs whose plist was removed but which are still loaded; they stop at the next restart.
    public var launchdJobsStillLoaded: [String] = []

    public init(
        trashedCount: Int,
        failedCount: Int,
        freedBytes: Int64,
        errors: [String] = [],
        hasPermissionError: Bool = false,
        failedItems: [ResidualItem] = []
    ) {
        self.trashedCount = trashedCount
        self.failedCount = failedCount
        self.freedBytes = freedBytes
        self.errors = errors
        self.hasPermissionError = hasPermissionError
        self.failedItems = failedItems
    }

    public var formattedFreedBytes: String {
        FileSizeFormatter.format(freedBytes)
    }

    public var isSuccess: Bool {
        failedCount == 0 && trashedCount > 0
    }
}

public actor Uninstaller {
    private let fileManager = FileManager.default

    public init() {}

    /// Safely terminates running instances of an application if requested.
    public func terminateAppIfRunning(bundleIdentifier: String) async -> Bool {
        guard !bundleIdentifier.isEmpty else { return true }

        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        guard !running.isEmpty else { return true }

        for app in running {
            app.terminate()
        }

        // Never force-quit: an app showing "save changes?" would lose the user's work.
        let start = Date()
        while Date().timeIntervalSince(start) < 5.0 {
            if NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty {
                return true
            }
            try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
        }
        return false
    }

    /// Moves selected residual items to the macOS Trash using multi-tier fallback.
    public func uninstall(
        items: [ResidualItem],
        appBundleIdentifier: String? = nil,
        quitIfRunning: Bool = true
    ) async -> UninstallResult {
        if quitIfRunning, let bundleId = appBundleIdentifier, !bundleId.isEmpty {
            guard await terminateAppIfRunning(bundleIdentifier: bundleId) else {
                return UninstallResult(trashedCount: 0, failedCount: 0, freedBytes: 0,
                                       errors: ["App 仍在執行（可能有未儲存的文件），請先手動結束再試一次"])
            }
        }

        var trashedCount = 0
        var failedCount = 0
        var freedBytes: Int64 = 0
        var errors: [String] = []
        var hasPermissionError = false
        var failedItems: [ResidualItem] = []

        let itemsToTrash = items.filter { $0.isSelected && !$0.isProtected }
        let trashDir = PathUtils.homeDirectory.appendingPathComponent(".Trash")
        var needsPrivilege: [ResidualItem] = []

        // Find the launchd jobs loaded from these plists while the files are still in place. They are unloaded
        // once their plist is gone, or they would keep running until the next restart.
        let uid = getuid()
        let launchdJobs: [URL: LaunchdJob] = Dictionary(itemsToTrash.compactMap { item in
            guard PathUtils.isSafeToDelete(url: item.url), fileManager.fileExists(atPath: item.url.path) else { return nil }
            return Self.loadedJob(plistURL: item.url, uid: uid).map { (item.url, $0) }
        }, uniquingKeysWith: { first, _ in first })
        // Never force-quit: a job that is an open app's own process is left for the "needs restart" message.
        let openApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }.compactMap { $0.bundleURL?.path }
        let jobsToUnload = launchdJobs.filter { !$0.value.runsInside(appPaths: openApps) }.mapValues(\.target)

        func recordFailure(_ item: ResidualItem) {
            failedCount += 1
            failedItems.append(item)
            if item.category == .containers || item.category == .groupContainers {
                hasPermissionError = true
                errors.append("無法移除沙盒容器（\(item.name)）：受 macOS 隱私保護，需要「完全取用磁碟」權限。")
            } else {
                errors.append("無法移至垃圾桶（\(item.name)）：權限不足或檔案正被使用。")
            }
        }

        // The user's own gui domain needs no privileges; system/ jobs are booted out in the admin script.
        // Only after the plist moved: a cancelled password prompt must not leave a kept agent stopped.
        func stopAgentIfRemoved(_ item: ResidualItem) {
            guard let target = jobsToUnload[item.url], target.hasPrefix("gui/"),
                  !Self.exists(item.url) else { return }
            Self.runLaunchctl(["bootout", target])
        }

        for item in Self.agentsFirst(itemsToTrash, jobs: jobsToUnload) {
            guard PathUtils.isSafeToDelete(url: item.url) else {
                failedCount += 1
                errors.append("路徑受到系統保護，已略過：\(item.path)")
                failedItems.append(item)
                continue
            }

            // Already gone (e.g. removed together with its parent folder): nothing to do.
            guard Self.exists(item.url) else {
                continue
            }

            defer { stopAgentIfRemoved(item) }
            do {
                // Tier 1: official Trash API (supports "Put Back" in Finder).
                try fileManager.trashItem(at: item.url, resultingItemURL: nil)
                trashedCount += 1
                freedBytes += item.size
            } catch {
                do {
                    // Tier 2: plain move into ~/.Trash with a non-clobbering name.
                    try fileManager.moveItem(at: item.url, to: Self.uniqueTrashURL(for: item.url, in: trashDir))
                    trashedCount += 1
                    freedBytes += item.size
                } catch {
                    // Files inside the home folder are user-owned; root cannot bypass TCC there,
                    // so only system locations (/Applications, /Library) get the admin fallback.
                    if item.url.path.hasPrefix(PathUtils.homeDirectory.path + "/") || !Self.hasRootOnlyAncestors(item.url) {
                        recordFailure(item)
                    } else {
                        needsPrivilege.append(item)
                    }
                }
            }
        }

        // Tier 3: one administrator prompt for every remaining item (root-owned files).
        if !needsPrivilege.isEmpty && !Self.isRealUserDirectory(trashDir) {
            needsPrivilege.forEach(recordFailure)
            needsPrivilege = []
        }
        if !needsPrivilege.isEmpty {
            var reserved = Set<String>()
            let moves = needsPrivilege.map { item -> (URL, URL, String?) in
                let dst = Self.uniqueTrashURL(for: item.url, in: trashDir, reserved: reserved)
                reserved.insert(dst.path)
                let job = jobsToUnload[item.url].flatMap { $0.hasPrefix("system/") ? $0 : nil }
                return (item.url, dst, job)
            }
            let removesAudioDriver = needsPrivilege.contains { $0.category == .audioPlugins }
            await runPrivileged(Self.privilegedMoveScript(moves, restartAudio: removesAudioDriver))
            for item in needsPrivilege {
                if !Self.exists(item.url) {
                    trashedCount += 1
                    freedBytes += item.size
                    stopAgentIfRemoved(item)
                } else {
                    recordFailure(item)
                }
            }
        }

        var result = UninstallResult(
            trashedCount: trashedCount,
            failedCount: failedCount,
            freedBytes: freedBytes,
            errors: errors,
            hasPermissionError: hasPermissionError,
            failedItems: failedItems
        )
        result.needsRestart = itemsToTrash.contains {
            $0.category == .kernelExtensions && !Self.exists($0.url)
        }
        // `launchctl print` exits 0 while the service is still loaded.
        result.launchdJobsStillLoaded = launchdJobs.filter { url, job in
            !Self.exists(url) && Self.runLaunchctl(["print", job.target]).status == 0
        }.map { $0.value.target.components(separatedBy: "/").last ?? $0.value.target }.sorted()
        return result
    }

    /// Plists of running agents go first, so an agent is stopped before its data is moved and cannot write
    /// it back.
    /// shortcut: an agent in /Library/LaunchAgents is stopped after the password prompt, when data in the
    /// home folder is already in the Trash; split the move into two passes if that turns out to matter.
    static func agentsFirst(_ items: [ResidualItem], jobs: [URL: String]) -> [ResidualItem] {
        func isAgent(_ item: ResidualItem) -> Bool { jobs[item.url]?.hasPrefix("gui/") == true }
        return items.filter(isAgent) + items.filter { !isAgent($0) }
    }

    /// lstat, not `fileExists` (which follows links, so a kept dangling link looks removed) and not
    /// `resourceValues` (which URL caches, so a removed link still looks present).
    private static func fileType(_ url: URL) -> mode_t? {
        var st = stat()
        return lstat(url.path, &st) == 0 ? st.st_mode & S_IFMT : nil
    }

    static func exists(_ url: URL) -> Bool { fileType(url) != nil }

    /// Root may only move an item if no ancestor folder could be swapped for a symlink by a non-admin
    /// process between our check and the move: every ancestor must be a real directory owned by root
    /// (admin group write is accepted) and not world-writable.
    static func hasRootOnlyAncestors(_ url: URL) -> Bool {
        var dir = url.deletingLastPathComponent().path
        while true {
            var st = stat()
            guard lstat(dir, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == 0,
                  st.st_mode & S_IWOTH == 0 else { return false }
            if dir == "/" { return true }
            dir = (dir as NSString).deletingLastPathComponent
        }
    }

    /// The Trash must be a real directory owned by the current user (not a planted symlink).
    static func isRealUserDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR && st.st_uid == getuid()
    }

    /// Returns a URL in `trashDir` that does not collide with an existing item.
    static func uniqueTrashURL(
        for source: URL,
        in trashDir: URL,
        reserved: Set<String> = [],
        fileManager: FileManager = .default
    ) -> URL {
        func taken(_ url: URL) -> Bool { reserved.contains(url.path) || fileManager.fileExists(atPath: url.path) }
        let name = source.lastPathComponent
        var candidate = trashDir.appendingPathComponent(name)
        guard taken(candidate) else { return candidate }
        let ext = source.pathExtension
        let base = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var n = 2
        repeat {
            let numbered = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = trashDir.appendingPathComponent(numbered)
            n += 1
        } while taken(candidate)
        return candidate
    }

    /// "gui/<uid>/<label>" for LaunchAgents, "system/<label>" for /Library/LaunchDaemons, nil for anything
    /// else or a label that is not a plain reverse-DNS-style name.
    static func launchdServiceTarget(plistURL: URL, uid: uid_t, label: String? = nil) -> String? {
        guard plistURL.pathExtension == "plist" else { return nil }
        let folder = plistURL.deletingLastPathComponent()
        let domain: String
        switch folder.lastPathComponent {
        case "LaunchAgents": domain = "gui/\(uid)"
        case "LaunchDaemons" where folder.path == "/Library/LaunchDaemons": domain = "system"
        default: return nil
        }
        let plistLabel = label ?? (NSDictionary(contentsOf: plistURL)?["Label"] as? String)
        let name = plistLabel ?? plistURL.deletingPathExtension().lastPathComponent
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        guard !name.isEmpty, name.count <= 255, !name.hasPrefix("."), !name.lowercased().hasPrefix("com.apple."), name.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return "\(domain)/\(name)"
    }

    struct LaunchdJob: Equatable {
        let target: String
        let program: String?

        func runsInside(appPaths: [String]) -> Bool {
            guard let program else { return false }
            return appPaths.contains { program.hasPrefix($0 + "/") }
        }
    }

    /// The loaded job that came from this very plist, or nil. A label alone proves nothing: any plist can
    /// carry the label of another product's job, so launchd must report this file as the job's origin.
    static func loadedJob(plistURL: URL, uid: uid_t, launchdFolders: [URL] = launchdFolders) -> LaunchdJob? {
        guard let target = launchdServiceTarget(plistURL: plistURL, uid: uid) else { return nil }
        let result = runLaunchctl(["print", target])
        return result.status == 0 ? job(target: target, printOutput: result.output, plistURL: plistURL, launchdFolders: launchdFolders) : nil
    }

    /// The only folders launchd scans; one of the same name inside an app bundle does not count.
    static let launchdFolders = [
        PathUtils.homeDirectory.appendingPathComponent("Library/LaunchAgents"),
        URL(fileURLWithPath: "/Library/LaunchAgents"),
        URL(fileURLWithPath: "/Library/LaunchDaemons")
    ]

    /// Reads the job's own `path` and `program` (indented by exactly one tab) from `launchctl print` output.
    static func job(target: String, printOutput: String, plistURL: URL, launchdFolders: [URL] = launchdFolders) -> LaunchdJob? {
        func value(_ key: String) -> String? {
            printOutput.components(separatedBy: "\n").first { $0.hasPrefix("\t\(key) = ") }
                .map { String($0.dropFirst(key.count + 4)) }
        }
        let real = plistURL.resolvingSymlinksInPath()
        guard let path = value("path"), URL(fileURLWithPath: path).resolvingSymlinksInPath() == real else { return nil }
        // launchd reports the real file even for a job loaded through a link. When that file is itself in a
        // launchd folder, trashing the link leaves the job's own plist in place, so it must keep running.
        let folder = real.deletingLastPathComponent().path
        if fileType(plistURL) == S_IFLNK, launchdFolders.contains(where: { $0.resolvingSymlinksInPath().path == folder }) { return nil }
        return LaunchdJob(target: target, program: value("program"))
    }

    /// Runs /bin/launchctl with an argument array (no shell).
    @discardableResult
    static func runLaunchctl(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Builds an AppleScript that moves every pair with root privileges.
    /// Paths are passed through `quoted form of` so the shell never interprets them.
    /// `restartAudio` restarts coreaudiod afterwards so a removed virtual audio device disappears from
    /// the Sound menu immediately (launchd relaunches it within a second).
    /// `job` (e.g. "system/com.example.helper") is unloaded only when its plist was moved; a failed bootout
    /// does not stop the other moves.
    static func privilegedMoveScript(_ moves: [(src: URL, dst: URL, job: String?)], restartAudio: Bool = false) -> String {
        func literal(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var commands = moves.map { src, dst, job in
            "\"/bin/mv -n -h -- \" & quoted form of \(literal(src.path)) & \" \" & quoted form of \(literal(dst.path))"
                // `mv -n` exits 0 even when it moves nothing, so look at the file itself.
                + (job.map { " & \" ; [ -e \" & quoted form of \(literal(src.path)) & \" ] || [ -L \" & quoted form of \(literal(src.path)) & \" ] || /bin/launchctl bootout \" & quoted form of \(literal($0))" } ?? "")
        }
        if restartAudio {
            commands.append("\"/usr/bin/killall coreaudiod\"")
        }
        return "do shell script (" + commands.joined(separator: " & \" ; \" & ") + ") with administrator privileges"
    }

    /// Runs the script through osascript (no shell; NSAppleScript is not safe off the main thread).
    /// Waits via terminationHandler, not waitUntilExit: the password prompt can stay open for minutes
    /// and must not pin a cooperative-pool thread.
    private func runPrivileged(_ source: String) async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in done.resume() }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume()
            }
        }
    }
}
