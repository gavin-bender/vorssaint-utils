// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Reads account-wide Gemini / Antigravity quota allowances from `agy usage --json`.
/// `agy` manages its own sign-in and only reports bucket percentages and reset times;
/// no model request or user prompt is sent.
enum AgentAntigravityServer {
    enum Failure: Error, Equatable {
        case missing, needsSignIn, unreachable
    }

    static let timeout: TimeInterval = 20
    /// While the AI page is on screen a reading this old is asked again.
    static let freshness: TimeInterval = 60
    /// Otherwise `agy` runs at most this often, matching Claude and Codex checks.
    static let backgroundFreshness: TimeInterval = 5 * 60
    static let retryAfter: TimeInterval = 5 * 60
    /// Only the person can install or sign in to `agy`.
    static let settledRetry: TimeInterval = 30 * 60

    static func interval(after failure: Failure?, repeated: Int = 1, pageVisible: Bool) -> TimeInterval {
        switch failure {
        case nil: return pageVisible ? freshness : backgroundFreshness
        case .unreachable?: return min(settledRetry, retryAfter * Double(1 << min(3, max(0, repeated - 1))))
        case .missing?, .needsSignIn?: return settledRetry
        }
    }

    static func candidates(home: URL, searchPath: String? = nil) -> [URL] {
        var folders: [String] = [
            home.appending(path: ".local/bin").path,
            home.appending(path: ".gemini/antigravity-cli/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        folders += (searchPath ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        var seen = Set<String>()
        return folders.compactMap { folder in
            guard seen.insert(folder).inserted else { return nil }
            return URL(fileURLWithPath: folder, isDirectory: true).appending(path: "agy")
        }
    }

    static func executable(home: URL, searchPath: String? = nil) -> URL? {
        candidates(home: home, searchPath: searchPath).first {
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &directory) && !directory.boolValue
                && FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }

    /// Parses `agy usage --json` output into `AgentLimits` for `.antigravity`.
    static func limits(from data: Data, observed: Date) -> AgentLimits? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let status = root["status"] as? String, status.uppercased() != "SUCCESS" { return nil }
        guard let command = root["command"] as? [String: Any],
              let commandData = command["data"] as? [String: Any],
              let groups = commandData["groups"] as? [[String: Any]] else { return nil }

        let showScope = groups.count > 1
        var windows: [AgentLimitWindow] = []
        for group in groups {
            let groupName = (group["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let scope = showScope && groupName?.isEmpty == false ? groupName : nil
            guard let buckets = group["buckets"] as? [[String: Any]] else { continue }
            for bucket in buckets {
                guard let id = (bucket["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty,
                      let remaining = number(bucket["remaining_fraction"]) else { continue }
                let resetRaw = bucket["reset_time"].flatMap { $0 is NSNull ? nil : $0 }
                let resetsAt = (resetRaw as? String).flatMap(AgentTimestamp.parse)
                if let resetsAt, resetsAt <= observed { continue }

                let windowTag = (bucket["window"] as? String ?? "").lowercased()
                let kind: AgentLimitWindow.Kind
                let minutes: Int?
                switch windowTag {
                case "5h", "five_hour", "session":
                    kind = .session
                    minutes = 300
                case "weekly", "7d", "seven_day", "week":
                    kind = .weekly
                    minutes = 10_080
                default:
                    kind = .other
                    minutes = nil
                }

                let clampedRemaining = min(1, max(0, remaining))
                let usedPercent = min(100, max(0, (1 - clampedRemaining) * 100))
                windows.append(AgentLimitWindow(
                    id: "antigravity.\(id)",
                    kind: kind,
                    minutes: minutes,
                    scope: scope,
                    usedPercent: usedPercent,
                    resetsAt: resetsAt
                ))
            }
        }
        guard !windows.isEmpty else { return nil }
        windows.sort {
            let left = $0.minutes ?? .max
            let right = $1.minutes ?? .max
            return left != right ? left < right : $0.id < $1.id
        }
        return AgentLimits(provider: .antigravity, windows: windows, observedAt: observed, source: .account)
    }

    /// Expires each window without inventing zero usage after a reset.
    static func current(_ reading: AgentLimits?, now: Date) -> AgentLimits? {
        guard var reading else { return nil }
        let age = now.timeIntervalSince(reading.observedAt)
        reading.windows.removeAll { window in
            if let resets = window.resetsAt { return resets <= now }
            return age >= (window.kind == .session ? TimeInterval(window.minutes ?? 300) * 60 : 86_400)
        }
        return reading.windows.isEmpty ? nil : reading
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// A cancellable, short-lived `agy usage --json` invocation.
    final class Request {
        private let lock = NSLock()
        private var cancelled = false
        private var process: Process?

        func cancel() {
            let active = lock.withLock { () -> Process? in
                cancelled = true
                return process
            }
            if let active, active.isRunning { active.terminate() }
        }

        func run(_ executable: URL, environment: [String: String],
                 timeout: TimeInterval = AgentAntigravityServer.timeout) -> Result<AgentLimits, Failure> {
            guard !lock.withLock({ cancelled }) else { return .failure(.unreachable) }

            let proc = Process()
            proc.executableURL = executable
            proc.arguments = ["usage", "--json"]
            proc.environment = environment
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe
            proc.standardInput = FileHandle.nullDevice

            let accepted = lock.withLock { () -> Bool in
                guard !cancelled else { return false }
                process = proc
                return true
            }
            guard accepted else { return .failure(.unreachable) }
            defer { lock.withLock { process = nil } }

            do {
                try proc.run()
            } catch {
                return .failure(.unreachable)
            }

            let timeoutWork = DispatchWorkItem { [weak proc] in
                if let proc, proc.isRunning { proc.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
            defer { timeoutWork.cancel() }

            var stderrData = Data()
            let stderrGroup = DispatchGroup()
            stderrGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                stderrGroup.leave()
            }
            let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            stderrGroup.wait()
            proc.waitUntilExit()

            guard !lock.withLock({ cancelled }) else { return .failure(.unreachable) }
            guard proc.terminationStatus == 0 else {
                let errorText = (String(data: stderrData, encoding: .utf8) ?? "")
                    + " " + (String(data: stdoutData, encoding: .utf8) ?? "")
                let lower = errorText.lowercased()
                if lower.contains("login") || lower.contains("sign in") || lower.contains("auth")
                    || lower.contains("unauthenticated") || lower.contains("credential") {
                    return .failure(.needsSignIn)
                }
                return .failure(.unreachable)
            }

            guard let reading = AgentAntigravityServer.limits(from: stdoutData, observed: Date()) else {
                return .failure(.unreachable)
            }
            return .success(reading)
        }
    }
}
