import Foundation
import Testing
@testable import CoreEngine

struct StartupTests {
    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url)
    }

    private func scanner(_ sandbox: Sandbox, existing: Set<String> = []) -> StartupScanner {
        StartupScanner(
            locations: [
                .init(url: sandbox.home.appending(path: "Library/LaunchAgents"), kind: .userAgent),
                .init(url: sandbox.root.appending(path: "Library/LaunchDaemons"), kind: .systemDaemon),
            ],
            fileExists: { existing.contains($0) }
        )
    }

    @Test("Elenca gli elementi di terze parti, mai quelli Apple")
    func listsThirdPartyOnly() throws {
        let sandbox = try Sandbox()
        let agents = sandbox.home.appending(path: "Library/LaunchAgents")
        try writePlist(["Label": "com.google.keystone.agent", "ProgramArguments": ["/Users/x/Library/Google/GoogleSoftwareUpdate/Agent"],
                        "StartInterval": 3600], to: agents.appending(path: "com.google.keystone.agent.plist"))
        try writePlist(["Label": "com.apple.something", "Program": "/usr/libexec/thing", "RunAtLoad": true],
                       to: agents.appending(path: "com.apple.something.plist"))
        try writePlist(["Label": "org.fake.helper", "Program": "/usr/libexec/fake", "RunAtLoad": true],
                       to: agents.appending(path: "org.fake.helper.plist"))
        try writePlist(["Label": "com.vendor.vpn.daemon", "Program": "/Library/VPN/daemon", "KeepAlive": true],
                       to: sandbox.root.appending(path: "Library/LaunchDaemons/com.vendor.vpn.daemon.plist"))
        try Data("non un plist".utf8).write(to: agents.appending(path: "rotto.plist"))

        let items = scanner(sandbox, existing: ["/Library/VPN/daemon"]).scan()
        #expect(items.map(\.label) == ["com.google.keystone.agent", "com.vendor.vpn.daemon"])
        let google = try #require(items.first)
        #expect(google.kind == .userAgent)
        #expect(google.schedule == .periodic)
        #expect(google.isLeftover)
        #expect(!google.requiresAdmin)
        let vpn = try #require(items.last)
        #expect(vpn.schedule == .alwaysRunning)
        #expect(vpn.requiresAdmin)
        #expect(!vpn.isLeftover)
    }

    @Test("Riconosce l'app dal percorso del programma o dal Bundle ID")
    func appNames() {
        let app = InstalledApp(url: URL(filePath: "/Applications/Zoom.app"), bundleIdentifier: "us.zoom.xos", name: "zoom.us")
        #expect(StartupScanner.appName(label: "us.zoom.updater", program: "/Applications/Zoom.app/Contents/MacOS/up", installed: [app]) == "zoom.us")
        #expect(StartupScanner.appName(label: "us.zoom.xos.helper", program: "/Library/x", installed: [app]) == "zoom.us")
        #expect(StartupScanner.appName(label: "us.zoomer", program: nil, installed: [app]) == nil)
        #expect(StartupScanner.appName(label: "x", program: "/Applications/Gone.app/Contents/MacOS/Gone", installed: []) == "Gone")
    }

    @Test("Quando parte")
    func schedules() {
        #expect(StartupScanner.schedule(of: ["KeepAlive": true]) == .alwaysRunning)
        #expect(StartupScanner.schedule(of: ["KeepAlive": ["SuccessfulExit": false]]) == .alwaysRunning)
        #expect(StartupScanner.schedule(of: ["KeepAlive": false, "RunAtLoad": true]) == .atLogin)
        #expect(StartupScanner.schedule(of: ["StartCalendarInterval": ["Hour": 3]]) == .periodic)
        #expect(StartupScanner.schedule(of: ["WatchPaths": ["/tmp"]]) == .onDemand)
    }

    @Test("Legge i processi attivi da launchctl list")
    func launchctlParsing() {
        let output = "PID\tStatus\tLabel\n123\t0\tcom.vendor.agent\n-\t0\tcom.vendor.idle\n456\t-9\tcom.other\n"
        #expect(StartupScanner.parseLaunchctlList(output) == ["com.vendor.agent", "com.other"])
    }

    @Test("Disattivare è reversibile: Cestino per l'utente, quarantena per il sistema")
    func disableAndRestore() async throws {
        let sandbox = try Sandbox()
        let agentURL = sandbox.home.appending(path: "Library/LaunchAgents/com.vendor.agent.plist")
        try writePlist(["Label": "com.vendor.agent", "Program": "/Applications/Vendor.app/Contents/MacOS/agent", "RunAtLoad": true], to: agentURL)
        let daemonURL = sandbox.root.appending(path: "Library/LaunchDaemons/com.vendor.daemon.plist")
        try writePlist(["Label": "com.vendor.daemon", "Program": "/Library/Vendor/daemon", "KeepAlive": true], to: daemonURL)

        let items = scanner(sandbox).scan()
        let plan = try #require(StartupPlanner.plan(disabling: items))
        #expect(plan.module == .startup)
        #expect(plan.items.map(\.action) == [.trash, .trash])
        #expect(plan.items.filter(\.requiresAdmin).map(\.source) == [daemonURL])

        let (layer, _) = try sandbox.makeLayer()
        let result = try await layer.execute(plan)
        #expect(result.succeeded == 2)
        #expect(scanner(sandbox).scan().isEmpty)

        #expect(try await layer.undo(batchID: plan.id).restored == 2)
        #expect(scanner(sandbox).scan().count == 2)
    }

    @Test("Gli elementi dentro le app si mostrano ma non si disattivano")
    func appManagedNotDisableable() throws {
        let sandbox = try Sandbox()
        let appURL = sandbox.root.appending(path: "Applications/Tool.app")
        try writePlist(["CFBundleIdentifier": "com.tool.app", "CFBundleName": "Tool"], to: appURL.appending(path: "Contents/Info.plist"))
        try writePlist(["Label": "com.tool.app.agent", "BundleProgram": "Contents/MacOS/agent"],
                       to: appURL.appending(path: "Contents/Library/LaunchAgents/com.tool.app.agent.plist"))
        let app = try #require(PlistParser.app(at: appURL))

        let items = scanner(sandbox).scan(installed: [app])
        #expect(items.count == 1)
        #expect(items.first?.kind == .appManaged)
        #expect(items.first?.title == "Tool")
        #expect(StartupPlanner.plan(disabling: items) == nil)
    }
}
