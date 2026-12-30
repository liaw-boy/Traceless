import XCTest
@testable import TracelessCore

final class SafetyRulesTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("TracelessTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Privileged move script

    /// Runs the generated script without the admin clause to prove hostile file names are moved
    /// literally and never interpreted by the shell.
    func testPrivilegedScriptDoesNotInterpretHostileNames() throws {
        // File names cannot contain "/", so the payload reaches the canary through $TMPDIR.
        let canaryName = "traceless-canary-\(UUID().uuidString)"
        let canary = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(canaryName)
        defer { try? FileManager.default.removeItem(at: canary) }
        let names = [
            "$(touch ${TMPDIR}\(canaryName))",
            "`touch ${TMPDIR}\(canaryName)`",
            "quote\"and'single",
            "back\\slash; touch ${TMPDIR}\(canaryName)",
            "plain name"
        ]
        let trash = tempDir.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)

        var pairs: [(URL, URL)] = []
        for name in names {
            let src = tempDir.appendingPathComponent(name)
            XCTAssertTrue(FileManager.default.createFile(atPath: src.path, contents: Data("x".utf8)))
            pairs.append((src, trash.appendingPathComponent(name)))
        }

        let script = Uninstaller.privilegedMoveScript(pairs.map { ($0.0, $0.1, nil) })
        XCTAssertTrue(script.hasSuffix(" with administrator privileges"))
        let unprivileged = String(script.dropLast(" with administrator privileges".count))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", unprivileged]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        XCTAssertFalse(FileManager.default.fileExists(atPath: canary.path), "shell injection executed")
        for (src, dst) in pairs {
            XCTAssertFalse(FileManager.default.fileExists(atPath: src.path), "not moved: \(src.lastPathComponent)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: dst.path), "missing in trash: \(dst.lastPathComponent)")
        }
    }

    func testUniqueTrashURLNeverClobbers() throws {
        let src = URL(fileURLWithPath: "/tmp/Example.app")
        XCTAssertEqual(Uninstaller.uniqueTrashURL(for: src, in: tempDir).lastPathComponent, "Example.app")

        FileManager.default.createFile(atPath: tempDir.appendingPathComponent("Example.app").path, contents: nil)
        XCTAssertEqual(Uninstaller.uniqueTrashURL(for: src, in: tempDir).lastPathComponent, "Example 2.app")

        let reserved: Set<String> = [tempDir.appendingPathComponent("Example 2.app").path]
        XCTAssertEqual(Uninstaller.uniqueTrashURL(for: src, in: tempDir, reserved: reserved).lastPathComponent, "Example 3.app")

        let noExt = URL(fileURLWithPath: "/tmp/com.example.cache")
        FileManager.default.createFile(atPath: tempDir.appendingPathComponent("com.example.cache").path, contents: nil)
        // "cache" is treated as an extension by URL; the important part is no trailing dot and no overwrite.
        let result = Uninstaller.uniqueTrashURL(for: noExt, in: tempDir).lastPathComponent
        XCTAssertNotEqual(result, "com.example.cache")
        XCTAssertFalse(result.hasSuffix("."))
    }

    // MARK: - Matching rules

    func testLaunchAgentMatching() {
        XCTAssertTrue(ResidualScanner.launchAgentMatches("com.example.editor.plist", bundleId: "com.example.editor", appName: "Editor"))
        XCTAssertTrue(ResidualScanner.launchAgentMatches("com.example.editor.helper.plist", bundleId: "com.example.editor", appName: "Editor"))
        XCTAssertTrue(ResidualScanner.launchAgentMatches("com.vendor.sampleapp.agent.plist", bundleId: "", appName: "Sample App"))
        // Short or substring names must not match unrelated agents.
        XCTAssertFalse(ResidualScanner.launchAgentMatches("com.google.keystone.agent.plist", bundleId: "io.go.app", appName: "Go"))
        XCTAssertFalse(ResidualScanner.launchAgentMatches("com.example.notesync.plist", bundleId: "", appName: "Notes"))
        XCTAssertFalse(ResidualScanner.launchAgentMatches("com.example.editorpro.plist", bundleId: "com.example.editor", appName: ""))
    }

    /// An app with an ordinary name must not get another vendor's agent ticked just because the names match.
    func testAgentMatchedOnlyByNameIsNotPreselected() async throws {
        let appPath = "/Applications/Updater.app"
        for (label, program) in [("com.example.updater.agent", "/usr/bin/true"),
                                 ("org.sample.updater", appPath + "/Contents/MacOS/agent"),
                                 ("com.othervendor.updater", "/usr/bin/true"),
                                 ("com.othervendor.sync", "/usr/bin/true")] {
            let plist: NSDictionary = ["Label": label, "ProgramArguments": [program]]
            try plist.write(to: tempDir.appendingPathComponent(label + ".plist"))
        }
        let found = await ResidualScanner().userAgents(in: tempDir, bundleId: "com.example.updater", appName: "Updater", appPath: appPath)
        let owned = Dictionary(uniqueKeysWithValues: found.map { ($0.url.lastPathComponent, $0.isOwned) })
        XCTAssertEqual(owned, ["com.example.updater.agent.plist": true, "org.sample.updater.plist": true,
                               "com.othervendor.updater.plist": false])
    }

    func testReportFileMatching() {
        XCTAssertTrue(ResidualScanner.reportFileMatches("Code-2026-01-01-101010.ips", appName: "Code"))
        XCTAssertTrue(ResidualScanner.reportFileMatches("Code_2026-01-01.crash", appName: "Code"))
        XCTAssertFalse(ResidualScanner.reportFileMatches("CodeRunner-2026-01-01.ips", appName: "Code"))
        XCTAssertFalse(ResidualScanner.reportFileMatches("Code", appName: "Code"))
    }

    func testGroupContainerMatching() {
        XCTAssertTrue(ResidualScanner.groupContainerMatches("ABCDE12345.com.example.app", bundleId: "com.example.app"))
        XCTAssertTrue(ResidualScanner.groupContainerMatches("group.com.example.app.shared", bundleId: "com.example.app"))
        XCTAssertFalse(ResidualScanner.groupContainerMatches("group.com.example.application", bundleId: "com.example.app"))
        XCTAssertFalse(ResidualScanner.groupContainerMatches("group.com.example.app", bundleId: ""))
    }

    func testUnusedUsesInstallDateWhenNeverOpened() {
        let url = URL(fileURLWithPath: "/Applications/Example.app")
        let fresh = AppInfo(name: "Fresh", bundleIdentifier: "com.example.fresh", url: url, version: "1", installDate: Date())
        let old = AppInfo(name: "Old", bundleIdentifier: "com.example.old", url: url, version: "1", installDate: Date(timeIntervalSinceNow: -200 * 86400))
        let usedRecently = AppInfo(name: "Used", bundleIdentifier: "com.example.used", url: url, version: "1",
                                   installDate: Date(timeIntervalSinceNow: -400 * 86400), lastUsedDate: Date(timeIntervalSinceNow: -86400))
        XCTAssertFalse(fresh.isUnusedOver3Months)
        XCTAssertTrue(old.isUnusedOver3Months)
        XCTAssertFalse(usedRecently.isUnusedOver3Months)
    }

    func testSpotlightPathFilter() {
        XCTAssertFalse(AppScanner.shouldSkipSpotlightPath("/Applications/Example.app"))
        XCTAssertFalse(AppScanner.shouldSkipSpotlightPath("/Applications/Vendor/Example.app"))
        XCTAssertTrue(AppScanner.shouldSkipSpotlightPath("/Applications/Example.app/Contents/Frameworks/Helper.app"))
        XCTAssertTrue(AppScanner.shouldSkipSpotlightPath("/Volumes/Example Installer/Example.app"))
        XCTAssertTrue(AppScanner.shouldSkipSpotlightPath("/Users/someone/.Trash/Old.app", home: "/Users/someone"))
        XCTAssertFalse(AppScanner.shouldSkipSpotlightPath("/Users/someone/Applications/Tool.app", home: "/Users/someone"))
        XCTAssertTrue(AppScanner.shouldSkipSpotlightPath("/System/Library/CoreServices/Internal.app"))
        XCTAssertTrue(AppScanner.shouldSkipSpotlightPath("/Library/Application Support/Vendor/Helper.app"))
        XCTAssertTrue(AppScanner.shouldSkipSpotlightPath("/Users/someone/code/build/Debug/My.app", home: "/Users/someone"))
    }
}

final class PathSafetyTests: XCTestCase {
    private let lib = PathUtils.userLibrary

    func testRejectsTraversalAndCaseAliases() {
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: lib.path + "/Caches/../../Documents")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/SYSTEM/Library/CoreServices")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: PathUtils.homeDirectory.path + "/DOCUMENTS/report.txt")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: lib.path + "/Caches/bad\u{0007}name")))
    }

    func testRejectsApprovedRootsThemselves() {
        for root in ["Caches", "Application Scripts", "Cookies", "LaunchAgents", "HTTPStorages"] {
            XCTAssertFalse(PathUtils.isSafeToDelete(url: lib.appendingPathComponent(root)), root)
        }
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/LaunchDaemons")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/PrivilegedHelperTools")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: PathUtils.homeDirectory.appendingPathComponent(".Trash/Old.app")))
    }

    func testAllowsKnownResidualLocations() {
        XCTAssertTrue(PathUtils.isSafeToDelete(url: lib.appendingPathComponent("Application Scripts/com.example.app")))
        XCTAssertTrue(PathUtils.isSafeToDelete(url: lib.appendingPathComponent("Cookies/com.example.app.binarycookies")))
        XCTAssertTrue(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/LaunchDaemons/com.example.app.helper.plist")))
        XCTAssertTrue(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.example.app.helper")))
        XCTAssertTrue(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Applications/Example.app")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Users/Shared/Example.app")))
    }

    func testPathComponentValidation() {
        XCTAssertTrue(PathUtils.isSafePathComponent("com.example.app"))
        XCTAssertTrue(PathUtils.isSafePathComponent("Example App"))
        for bad in ["", ".", "..", "../Documents", "a/b", "a:b", "x\u{0000}y"] {
            XCTAssertFalse(PathUtils.isSafePathComponent(bad), bad)
        }
    }

    func testLaunchdOwnership() {
        let appPath = "/Applications/Example.app"
        XCTAssertTrue(ResidualScanner.launchdJobBelongs(plist: ["Label": "com.example.app.helper"], filename: "x.plist", bundleId: "com.example.app", appPath: appPath))
        XCTAssertTrue(ResidualScanner.launchdJobBelongs(plist: ["AssociatedBundleIdentifiers": ["com.example.app"]], filename: "com.vendor.daemon.plist", bundleId: "com.example.app", appPath: appPath))
        XCTAssertTrue(ResidualScanner.launchdJobBelongs(plist: ["ProgramArguments": [appPath + "/Contents/MacOS/agent"]], filename: "com.vendor.daemon.plist", bundleId: "", appPath: appPath))
        XCTAssertFalse(ResidualScanner.launchdJobBelongs(plist: ["Label": "com.example.application"], filename: "com.example.application.plist", bundleId: "com.example.app", appPath: appPath))
        XCTAssertFalse(ResidualScanner.launchdJobBelongs(plist: ["Program": "/Applications/Example.app.bak/x"], filename: "y.plist", bundleId: "", appPath: appPath))
    }
}

final class AuditFixTests: XCTestCase {
    func testBundleIdTrust() {
        XCTAssertTrue(ResidualScanner.isTrustworthyBundleId("com.example.app"))
        XCTAssertTrue(ResidualScanner.isTrustworthyBundleId("md.obsidian"))
        for bad in ["", "com", "com.", ".com", "a.b", "com..x"] {
            XCTAssertFalse(ResidualScanner.isTrustworthyBundleId(bad), bad)
        }
    }

    func testNestedOrDeepAppBundlesRejected() {
        XCTAssertTrue(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Applications/Vendor/Example.app")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Applications/Example.app/Contents/Helper.app")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Applications/A/B/Example.app")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Applications/Vendor/notes.txt")))
    }

    func testAdminFallbackRequiresRootOwnedAncestors() throws {
        // /Library and / are root-owned and not world-writable on every Mac.
        XCTAssertTrue(Uninstaller.hasRootOnlyAncestors(URL(fileURLWithPath: "/Library/LaunchDaemons/x.plist")))
        // A user-owned temp folder could be swapped for a symlink, so root must not act inside it.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("TracelessAnc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertFalse(Uninstaller.hasRootOnlyAncestors(tmp.appendingPathComponent("x")))
        XCTAssertTrue(Uninstaller.isRealUserDirectory(tmp))
        let link = tmp.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tmp)
        XCTAssertFalse(Uninstaller.isRealUserDirectory(link))
    }
}

final class AudioDriverTests: XCTestCase {
    func testDriverOwnership() {
        // Same vendor and product token.
        XCTAssertTrue(ResidualScanner.audioDriverBelongs(driverId: "com.example.chat.ChatAudioDevice", driverName: "ExChatAudioDevice",
                                                          bundleId: "com.example.chat2", appName: "Example Chat"))
        // Driver id extends the app id.
        XCTAssertTrue(ResidualScanner.audioDriverBelongs(driverId: "com.example.recorder.driver", driverName: "Recorder",
                                                          bundleId: "com.example.recorder", appName: "Recorder"))
        // Short product token is fine when the vendor matches.
        XCTAssertTrue(ResidualScanner.audioDriverBelongs(driverId: "com.vendor.ABC.Driver", driverName: "ABC Device",
                                                          bundleId: "com.vendor.ABC.App", appName: "ABC"))
        // Same vendor, different product.
        XCTAssertFalse(ResidualScanner.audioDriverBelongs(driverId: "com.example.meeting.Audio", driverName: "MeetingAudio",
                                                           bundleId: "com.example.chat2", appName: "Example Chat"))
        // Different vendor with a matching word.
        XCTAssertFalse(ResidualScanner.audioDriverBelongs(driverId: "com.other.chat.Audio", driverName: "ChatAudio",
                                                           bundleId: "com.example.chat", appName: "Chat"))
        // Apple drivers are never claimed.
        XCTAssertFalse(ResidualScanner.audioDriverBelongs(driverId: "com.apple.audio.Plugin", driverName: "Plugin",
                                                           bundleId: "com.apple.audio", appName: "Audio"))
    }

    func testDriverPathsAreDeletableOnlyInsideHAL() {
        XCTAssertTrue(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/Example.driver")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/Audio/Plug-Ins/Components/Example.component")))
    }

    func testPrivilegedScriptRestartsAudioOnlyWhenAsked() {
        let pair = (URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/Example.driver"), URL(fileURLWithPath: "/tmp/Example.driver"), nil as String?)
        XCTAssertTrue(Uninstaller.privilegedMoveScript([pair], restartAudio: true).contains("killall coreaudiod"))
        XCTAssertFalse(Uninstaller.privilegedMoveScript([pair]).contains("killall"))
    }
}

final class SystemInspectionTests: XCTestCase {
    func testParseSystemExtensions() {
        let sample = """
        2 extension(s)
        --- com.apple.system_extension.driver_extension (Go to 'System Settings')
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        \t*\tABCDE12345\tcom.example.driver (1.0/1)\tExample Driver\t[activated waiting for user]
        *\t*\tFGHIJ67890\tcom.other.net-ext (2.0/2)\tOther Net\t[activated enabled]
        """
        let parsed = SystemInspector.parseSystemExtensions(sample)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].id, "com.example.driver")
        XCTAssertEqual(parsed[0].teamID, "ABCDE12345")
        XCTAssertEqual(parsed[0].state, "activated waiting for user")
        XCTAssertFalse(parsed[0].isEnabled)
        XCTAssertTrue(parsed[1].isEnabled)
    }

    func testVendorOrphanRules() {
        XCTAssertEqual(CodeSignature.vendorPrefix("com.example.mouse.driver"), "com.example")
        XCTAssertNil(CodeSignature.vendorPrefix("com.example"))
        // No installed app from the vendor and no matching team → orphan.
        XCTAssertTrue(CodeSignature.isOrphanedVendorBundle(bundleId: "com.example.hid", teamID: "T1",
                                                           installedBundleIds: ["com.other.app"], installedTeams: ["T2"]))
        // Same team still installed → kept.
        XCTAssertFalse(CodeSignature.isOrphanedVendorBundle(bundleId: "com.example.hid", teamID: "T2",
                                                            installedBundleIds: ["com.other.app"], installedTeams: ["T2"]))
        // Same vendor prefix still installed → kept.
        XCTAssertFalse(CodeSignature.isOrphanedVendorBundle(bundleId: "com.example.hid", teamID: nil,
                                                            installedBundleIds: ["com.example.app"], installedTeams: []))
        // Apple is never orphaned.
        XCTAssertFalse(CodeSignature.isOrphanedVendorBundle(bundleId: "com.apple.driver.x", teamID: nil,
                                                            installedBundleIds: [], installedTeams: []))
    }

    func testGhostRule() {
        let home = "/Users/someone"
        XCTAssertTrue(SystemInspector.isGhost(path: "/Applications/Gone.app", bundleGone: true, ownerGone: false, home: home))
        XCTAssertTrue(SystemInspector.isGhost(path: "/Library/Application Support/Vendor/Helper.app", bundleGone: false, ownerGone: true, home: home))
        XCTAssertTrue(SystemInspector.isGhost(path: home + "/Library/Application Support/Vendor/Menu.app", bundleGone: false, ownerGone: true, home: home))
        // Apps run from a project or Downloads folder are deliberate.
        XCTAssertFalse(SystemInspector.isGhost(path: home + "/code/build/My.app", bundleGone: false, ownerGone: true, home: home))
        // Helper whose vendor still has an installed app.
        XCTAssertFalse(SystemInspector.isGhost(path: "/Library/Application Support/Vendor/Helper.app", bundleGone: false, ownerGone: false, home: home))
    }

    func testKextAndFrameworkPaths() {
        XCTAssertTrue(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/Extensions/ExampleHid.kext")))
        XCTAssertTrue(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/Frameworks/ExampleSDK.framework")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/Extensions")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/Extensions/A.kext/Contents/Info.plist")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/Frameworks/notes.txt")))
        XCTAssertFalse(PathUtils.isSafeToDelete(url: URL(fileURLWithPath: "/Library/SystemExtensions/X/com.example.dext")))
    }
}

final class SiblingAppTests: XCTestCase {
    func testSiblingAppFilesAreSkipped() {
        let installed: Set<String> = ["com.example.browser", "com.example.browser.canary"]
        let id = "com.example.browser"
        // Files of the installed Canary build are not ours.
        XCTAssertTrue(ResidualScanner.belongsToSibling("com.example.browser.canary.plist", bundleId: id, installedBundleIds: installed))
        XCTAssertTrue(ResidualScanner.belongsToSibling("com.example.browser.canary", bundleId: id, installedBundleIds: installed))
        XCTAssertTrue(ResidualScanner.belongsToSibling("TEAM123.com.example.browser.canary", bundleId: id, installedBundleIds: installed))
        // Our own files, and a dotted child of ours that no installed app claims, stay.
        XCTAssertFalse(ResidualScanner.belongsToSibling("com.example.browser.plist", bundleId: id, installedBundleIds: installed))
        XCTAssertFalse(ResidualScanner.belongsToSibling("com.example.browser.helper.plist", bundleId: id, installedBundleIds: installed))
        // "canaryx" is not on a dot boundary.
        XCTAssertFalse(ResidualScanner.belongsToSibling("com.example.browser.canaryx", bundleId: id, installedBundleIds: installed))
        // Uninstalling the Canary build is unaffected by the main app being installed.
        XCTAssertFalse(ResidualScanner.belongsToSibling("com.example.browser.canary.plist", bundleId: "com.example.browser.canary", installedBundleIds: installed))
    }
}

final class LaunchdUnloadTests: XCTestCase {
    func testServiceTargetByLocation() {
        let home = PathUtils.homeDirectory.path
        XCTAssertEqual(Uninstaller.launchdServiceTarget(plistURL: URL(fileURLWithPath: "\(home)/Library/LaunchAgents/com.example.agent.plist"),
                                                        uid: 501, label: "com.example.agent"), "gui/501/com.example.agent")
        XCTAssertEqual(Uninstaller.launchdServiceTarget(plistURL: URL(fileURLWithPath: "/Library/LaunchAgents/com.example.a.plist"),
                                                        uid: 501, label: "com.example.a"), "gui/501/com.example.a")
        XCTAssertEqual(Uninstaller.launchdServiceTarget(plistURL: URL(fileURLWithPath: "/Library/LaunchDaemons/com.example.d.plist"),
                                                        uid: 501, label: "com.example.d"), "system/com.example.d")
        // Not a launchd job definition.
        XCTAssertNil(Uninstaller.launchdServiceTarget(plistURL: URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.example.helper"), uid: 501))
        XCTAssertNil(Uninstaller.launchdServiceTarget(plistURL: URL(fileURLWithPath: "\(home)/Library/Preferences/com.example.plist"), uid: 501))
    }

    func testServiceTargetRejectsOddLabels() {
        let url = URL(fileURLWithPath: "/Library/LaunchDaemons/com.example.d.plist")
        for bad in ["../evil", "a b", "x;rm", "", ".hidden", "a/b", "com.apple.Finder", "COM.apple.Finder"] {
            XCTAssertNil(Uninstaller.launchdServiceTarget(plistURL: url, uid: 501, label: bad), bad)
        }
    }

    func testServiceTargetReadsLabelFromPlist() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TracelessLaunchd-\(UUID().uuidString)/LaunchAgents")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let plist = dir.appendingPathComponent("file-name.plist")
        XCTAssertTrue(NSDictionary(dictionary: ["Label": "com.example.real-label"]).write(to: plist, atomically: true))
        XCTAssertEqual(Uninstaller.launchdServiceTarget(plistURL: plist, uid: 501), "gui/501/com.example.real-label")
    }

    /// Runs the generated shell text without privileges, with `launchctl bootout` replaced by `echo`.
    func testPrivilegedScriptBootsOutOnlyWhatWasReallyMoved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Traceless it's $(x) \(UUID().uuidString)")
        let trash = root.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var moves = ["moved", "kept"].map { name -> (URL, URL, String?) in
            let src = root.appendingPathComponent("\(name).plist")
            FileManager.default.createFile(atPath: src.path, contents: Data("x".utf8))
            return (src, trash.appendingPathComponent("\(name).plist"), "system/com.example.\(name)")
        }
        // A file with this name reached the Trash first: `mv -n` moves nothing.
        FileManager.default.createFile(atPath: moves[1].1.path, contents: Data("other".utf8))
        // The same for a link whose target is gone: `-e` alone would call it moved.
        let link = root.appendingPathComponent("link.plist"), taken = trash.appendingPathComponent("link.plist")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nonexistent-target")
        FileManager.default.createFile(atPath: taken.path, contents: Data("other".utf8))
        moves.append((link, taken, "system/com.example.link"))

        let script = Uninstaller.privilegedMoveScript(moves)
        XCTAssertTrue(script.contains("/bin/launchctl bootout"))
        let harmless = script.replacingOccurrences(of: "/bin/launchctl bootout", with: "/bin/echo")
            .replacingOccurrences(of: " with administrator privileges", with: "")
        guard !harmless.contains("launchctl"), !harmless.contains("administrator") else { return XCTFail("unsafe script") }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", harmless]
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(output.trimmingCharacters(in: .whitespacesAndNewlines), "system/com.example.moved")
        XCTAssertTrue(FileManager.default.fileExists(atPath: moves[1].0.path))
        XCTAssertFalse(Uninstaller.privilegedMoveScript([(moves[0].0, moves[0].1, nil)]).contains("launchctl"))
    }

    /// A link in LaunchAgents to a plist kept elsewhere is what makes launchd load it: removing it stops the job.
    func testLinkToPlistOutsideLaunchdFoldersSelectsItsJob() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TracelessLink-\(UUID().uuidString)")
        // An app bundle may hold a folder of the same name; launchd does not scan it.
        let dir = root.appendingPathComponent("LaunchAgents")
        let support = root.appendingPathComponent("Foo.app/Contents/Library/LaunchAgents")
        for folder in [dir, support] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: root) }
        let real = support.appendingPathComponent("a.plist"), link = dir.appendingPathComponent("a.plist")
        XCTAssertTrue(FileManager.default.createFile(atPath: real.path, contents: Data()))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertNotNil(Uninstaller.job(target: "gui/501/a", printOutput: "a = {\n\tpath = \(real.path)\n}\n", plistURL: link, launchdFolders: [dir]))
    }

    func testExistsSeesTheLinkItselfAndNotACachedAnswer() throws {
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("TracelessDangling-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nonexistent-target")
        XCTAssertTrue(Uninstaller.exists(link))
        XCTAssertEqual(unlink(link.path), 0)
        XCTAssertFalse(Uninstaller.exists(link))
    }

    func testTrashNameTakenByADanglingLinkIsNotReused() throws {
        let trash = FileManager.default.temporaryDirectory.appendingPathComponent("TracelessTrash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: trash) }
        try FileManager.default.createSymbolicLink(atPath: trash.appendingPathComponent("a.plist").path, withDestinationPath: "/nonexistent-target")
        XCTAssertEqual(Uninstaller.uniqueTrashURL(for: URL(fileURLWithPath: "/x/a.plist"), in: trash).lastPathComponent, "a 2.plist")
    }

    func testAgentsAreHandledBeforeTheirData() {
        let items = ["/a/data", "/a/agent.plist", "/a/daemon.plist", "/a/cache"].map {
            ResidualItem(url: URL(fileURLWithPath: $0), category: .applicationSupport)
        }
        let ordered = Uninstaller.agentsFirst(items, jobs: [items[1].url: "gui/501/x", items[2].url: "system/y"])
        XCTAssertEqual(ordered.map(\.url.path), ["/a/agent.plist", "/a/data", "/a/daemon.plist", "/a/cache"])
    }

    func testJobMustComeFromThisPlist() {
        let plist = URL(fileURLWithPath: "/Library/LaunchAgents/com.example.a.plist")
        func output(_ path: String) -> String {
            "gui/501/com.example.a = {\n\tactive count = 1\n\tpath = \(path)\n\tprogram = /Applications/Example.app/Contents/MacOS/Example\n\tendpoints = {\n\t\tpath = \(plist.path)\n\t}\n}\n"
        }
        let own = Uninstaller.job(target: "gui/501/com.example.a", printOutput: output(plist.path), plistURL: plist)
        XCTAssertEqual(own?.target, "gui/501/com.example.a")
        XCTAssertEqual(own?.runsInside(appPaths: ["/Applications/Example.app"]), true)
        XCTAssertEqual(own?.runsInside(appPaths: ["/Applications/Exam"]), false)
        XCTAssertNil(Uninstaller.job(target: "gui/501/com.example.a", printOutput: output("/Library/LaunchAgents/com.other.plist"), plistURL: plist))
        XCTAssertNil(Uninstaller.job(target: "gui/501/com.example.a", printOutput: "", plistURL: plist))
    }

    /// Real launchd: a second plist that carries the label of a running job must not select that job.
    func testPlistWithSomeoneElsesLabelDoesNotSelectTheRunningJob() throws {
        let label = "com.example.traceless-test-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(label)
        let dir = root.appendingPathComponent("LaunchAgents")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let job = NSDictionary(dictionary: ["Label": label, "ProgramArguments": ["/bin/sleep", "60"], "RunAtLoad": true])
        let real = dir.appendingPathComponent("real.plist"), impostor = dir.appendingPathComponent("impostor.plist")
        XCTAssertTrue(job.write(to: real, atomically: true) && job.write(to: impostor, atomically: true))

        let target = "gui/\(getuid())/\(label)"
        guard Uninstaller.runLaunchctl(["bootstrap", "gui/\(getuid())", real.path]).status == 0 else {
            throw XCTSkip("no gui launchd domain here")
        }
        defer { Uninstaller.runLaunchctl(["bootout", target]) }

        XCTAssertNil(Uninstaller.loadedJob(plistURL: impostor, uid: getuid()))
        // Trashing a link leaves the job's own plist in LaunchAgents.
        let link = dir.appendingPathComponent("link.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertNil(Uninstaller.loadedJob(plistURL: link, uid: getuid(), launchdFolders: [dir]))
        XCTAssertEqual(Uninstaller.loadedJob(plistURL: real, uid: getuid()), .init(target: target, program: "/bin/sleep"))

        // Unloading by label still works once the plist has moved away.
        try FileManager.default.removeItem(at: real)
        XCTAssertEqual(Uninstaller.runLaunchctl(["bootout", target]).status, 0)
        XCTAssertNotEqual(Uninstaller.runLaunchctl(["print", target]).status, 0)
    }
}
