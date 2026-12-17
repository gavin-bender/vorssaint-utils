// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import OSLog

/// Routes only application rows. Explicit window results keep their own destination.
struct BeaconWorkspaceLaunch {
    let display: CGDirectDisplayID
    let bundleID: String
    let pids: Set<pid_t>
    let command: ([String]) -> String?
    let requestWindow: (pid_t) -> Bool

    private struct Workspace: Decodable {
        let id: String
        let rawName: String
    }

    private struct Window: Decodable {
        let id: String
        let pid: pid_t
        let workspace: Workspace
        let isScratchpad: Bool
    }

    private struct Reply: Decodable {
        struct Result: Decodable {
            struct Payload: Decodable {
                struct Display: Decodable { let activeWorkspace: Workspace }
                let displays: [Display]?
                let windows: [Window]?
            }
            let payload: Payload
        }
        let ok: Bool
        let result: Result
    }

    private func query(_ args: [String]) -> Reply.Result.Payload? {
        guard let output = command(["query"] + args),
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(output.utf8)),
              reply.ok else { return nil }
        return reply.result.payload
    }

    private func windows() -> [Window]? {
        query(["windows", "--bundle-id", bundleID, "--fields", "id,pid,workspace,is-scratchpad",
               "--sort", "mru"])?.windows?.filter { pids.contains($0.pid) }
    }

    /// False hands the launch back to Launch Services. Once a request succeeds
    /// never reopen the app again, even if window registration is delayed.
    func perform(savedDisplay: String? = nil) -> Bool {
        let args = ["query", "displays", "--display", "display:\(display)", "--fields", "active-workspace"]
        guard display != 0, let data = savedDisplay ?? command(args),
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(data.utf8)), reply.ok,
              let displays = reply.result.payload.displays,
              displays.count == 1, let target = displays.first?.activeWorkspace,
              let before = windows() else { return false }
        let regular = before.filter { !$0.isScratchpad }
        if let local = regular.first(where: { $0.workspace.id == target.id }) {
            return command(["window", "focus", local.id]) != nil
        }
        guard let remote = regular.first else { return false }
        let pid = remote.pid
        // Prefer the window manager's trusted, PID-scoped File > New Window
        // action. Older OmniWM builds and apps with other menus use the fallback.
        guard command(["window", "new-window", remote.id]) != nil || requestWindow(pid) else { return false }

        // Some apps create alongside their last window. Move only a single
        // new window of that process, and require continuity of the old IDs.
        let old = Set(before.filter { $0.pid == pid }.map(\.id))
        for _ in 0..<24 {
            // Search can report the window before it finishes activating the
            // old workspace. Let that transition settle before placing it.
            Thread.sleep(forTimeInterval: 0.1)
            guard let snapshot = windows() else { continue }
            let current = snapshot.filter { $0.pid == pid }
            guard old.isSubset(of: current.map(\.id)) else { break }
            let added = current.filter { !old.contains($0.id) }
            if !added.isEmpty {
                guard added.count == 1, let new = added.first, !new.isScratchpad else { break }
                // move-to-workspace accepts the raw workspace number, not its UUID.
                if new.workspace.id != target.id,
                   command(["window", "move-to-workspace", new.id, target.rawName]) == nil { break }
                _ = command(["window", "navigate", new.id])
                break
            }
        }
        return true
    }
}

#if BEACON
extension BeaconWorkspaceLaunch {
    private static let queue = DispatchQueue(label: "Beacon.appLaunch", qos: .userInitiated)

    private static let log = Logger(subsystem: "dev.gavinbender.beacon.dev", category: "Workspace")

    // Both the capture and the launch run on the same serial queue. Even
    // an immediate Return is ordered behind the initial workspace query.
    final class Invocation {
        let display: CGDirectDisplayID
        fileprivate var snapshot: String?

        init(display: CGDirectDisplayID) {
            self.display = display
            guard let cli = managerCLI() else { return }
            queue.async { [weak self] in
                let reply = Shell.run(cli, ["query", "displays", "--display", "display:\(display)",
                                            "--fields", "active-workspace"], timeout: 1.5)
                if reply.status == 0 { self?.snapshot = reply.output }
            }
        }
    }

    private static func managerCLI() -> String? {
        if CommandLine.arguments.contains("--omniwm-host"),
           let host = NSRunningApplication(processIdentifier: getppid()),
           host.bundleIdentifier == "com.barut.OmniWM.dev",
           let cli = host.bundleURL?.appendingPathComponent("Contents/MacOS/omniwmctl").path {
            return cli
        }
        for manager in ["com.barut.OmniWM.dev", "com.barut.OmniWM"] {
            if let wm = NSRunningApplication.runningApplications(withBundleIdentifier: manager).first,
               let cli = wm.bundleURL?.appendingPathComponent("Contents/MacOS/omniwmctl").path,
               FileManager.default.isExecutableFile(atPath: cli) { return cli }
        }
        return nil
    }

    static func open(url: URL, bundleID: String?, invocation: Invocation?, fallback: @escaping () -> Void) {
        guard let bundleID = bundleID ?? Bundle(url: url)?.bundleIdentifier,
              let display = invocation?.display ?? NSScreen.withMouse?.displayID else { return fallback() }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard !apps.isEmpty else { return fallback() }
        let path = url.resolvingSymlinksInPath().path
        let matches = apps.filter { !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == path }
        guard !matches.isEmpty, let cli = managerCLI() else {
            log.notice("No matching running installation or window manager for workspace launch")
            return fallback()
        }
        let launch = Self(display: display, bundleID: bundleID, pids: Set(matches.map(\.processIdentifier)),
                          command: { args in
            let result = Shell.run(cli, args, timeout: 2)
            if result.status != 0 {
                log.notice("Workspace command \(args.prefix(2).joined(separator: " "), privacy: .public) returned \(result.status)")
            }
            return result.status == 0 ? result.output : nil
        }, requestWindow: { pid in
            guard let app = matches.first(where: { $0.processIdentifier == pid }), !app.isTerminated else { return false }
            if CommandBarMenus.pressNewWindow(for: pid) { return true }
            guard apps.count == 1 else { return false }
            return requestNativeWindow(bundleID: bundleID, url: url)
        })
        queue.async {
            if !launch.perform(savedDisplay: invocation?.snapshot) {
                log.notice("Workspace launch unavailable, using normal activation")
                DispatchQueue.main.async { fallback() }
            }
        }
    }

    private static func requestNativeWindow(bundleID: String, url: URL) -> Bool {
        let script: String
        switch bundleID {
        case "dev.zed.Zed":
            return Shell.run(url.appendingPathComponent("Contents/MacOS/cli").path, ["-n"], timeout: 2).status == 0
        case "com.microsoft.VSCode":
            return Shell.run(url.appendingPathComponent("Contents/Resources/app/bin/code").path,
                             ["--new-window"], timeout: 3).status == 0
        case "com.apple.Safari":
            script = #"tell application id "com.apple.Safari" to make new document"#
        case "com.apple.finder":
            script = #"tell application id "com.apple.finder" to make new Finder window"#
        case "com.apple.Terminal":
            script = #"tell application id "com.apple.Terminal" to do script """#
        case "com.apple.TextEdit":
            script = #"tell application id "com.apple.TextEdit" to make new document"#
        case "com.google.Chrome":
            script = #"tell application id "com.google.Chrome" to make new window"#
        default:
            return false
        }
        return DispatchQueue.main.sync { AppleScriptRunner.run(script).ok }
    }
}
#endif
