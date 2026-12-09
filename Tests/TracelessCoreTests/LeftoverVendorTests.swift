import XCTest
@testable import TracelessCore

/// Shared vendor components must not be offered as orphans while an app from that vendor is installed.
final class LeftoverVendorTests: XCTestCase {
    private var library: URL!

    override func setUpWithError() throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("TracelessVendor-\(UUID().uuidString)")
        let support = library.appendingPathComponent("Application Support")
        for path in ["Adobe/CameraRaw", "Adobe/Dunamis", "Contoso Labs Leftover"] {
            try makeOldFolder(support.appendingPathComponent(path))
        }
        let prefs = library.appendingPathComponent("Preferences")
        try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
        for name in ["com.adobe.dunamis.plist", "com.fabrikam.gonetool.plist", "com.github.someotherdev.tool.plist"] {
            try makeOldFile(prefs.appendingPathComponent(name))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: library)
    }

    private func makeOldFile(_ url: URL) throws {
        try Data("x".utf8).write(to: url)
        try age(url)
    }

    private func makeOldFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try makeOldFile(url.appendingPathComponent("data.bin"))
        try age(url)
    }

    /// Older than the "recently used" window, so only ownership decides.
    private func age(_ url: URL) throws {
        let old = Date().addingTimeInterval(-90 * 86400)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
    }

    private func app(_ name: String, _ id: String) -> AppInfo {
        AppInfo(name: name, bundleIdentifier: id, url: URL(fileURLWithPath: "/Applications/\(name).app"), version: "1.0")
    }

    private func scan(_ apps: [AppInfo]) async -> Set<String> {
        let groups = await LeftoverScanner().scanLeftovers(installedApps: apps, library: library, isDeletable: { _ in true })
        return Set(groups.flatMap { $0.items.map(\.name) })
    }

    func testVendorComponentsKeptWhileVendorAppInstalled() async {
        let names = await scan([app("Adobe Lightroom Classic", "com.adobe.LightroomClassicCC7"),
                                app("GitHub Thing", "com.github.somedev.thing")])
        XCTAssertFalse(names.contains("CameraRaw"))
        XCTAssertFalse(names.contains("Dunamis"))
        XCTAssertFalse(names.contains("com.adobe.dunamis.plist"))
        // Unrelated vendors and shared hosting prefixes are still reported.
        XCTAssertTrue(names.contains("com.fabrikam.gonetool.plist"))
        XCTAssertTrue(names.contains("com.github.someotherdev.tool.plist"))
        XCTAssertTrue(names.contains("Contoso Labs Leftover"))
    }

    func testVendorComponentsReportedWhenNoVendorAppInstalled() async {
        let names = await scan([app("Fictional Editor", "com.fictional.editor")])
        XCTAssertTrue(names.contains("CameraRaw"))
        XCTAssertTrue(names.contains("Dunamis"))
        XCTAssertTrue(names.contains("com.adobe.dunamis.plist"))
    }

    func testVendorMatchingRules() {
        XCTAssertTrue(LeftoverScanner.vendorHasInstalledApp(vendorFolder: "Blackmagic Design",
                                                            installedIDs: ["com.blackmagic-design.fictionalapp"], normalizedNames: []))
        XCTAssertFalse(LeftoverScanner.vendorHasInstalledApp(vendorFolder: "Adobe", installedIDs: ["com.fabrikam.x"], normalizedNames: ["fabrikam"]))
        XCTAssertEqual(LeftoverScanner.vendorPrefix(ofBundleID: "com.Adobe.Dunamis"), "com.adobe")
        XCTAssertNil(LeftoverScanner.vendorPrefix(ofBundleID: "com.github.dev.tool"))
        XCTAssertNil(LeftoverScanner.vendorPrefix(ofBundleID: "com.adobe"))
    }
}
