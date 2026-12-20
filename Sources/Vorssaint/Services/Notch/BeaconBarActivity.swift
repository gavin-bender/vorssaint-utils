// SPDX-License-Identifier: GPL-3.0-or-later
#if BEACON
import AppKit

/// The B1 reply to a registered OmniWM workspace bar. Never send full logs,
/// notification contents, local paths or the original full-resolution image.
struct BeaconBarActivity: Encodable, Equatable {
    struct Choice: Encodable, Equatable {
        var id, label: String
    }
    struct Metric: Encodable, Equatable {
        var id, label, value: String
        var fraction: Double?
        var used: Double?
        var reset: String?
    }

    var displays: [UInt32] = []
    var expandedDisplay: UInt32?
    var kind = "", symbol = "", title = "", detail = "", value = ""
    var choices: [Choice] = []
    var metrics: [Metric] = []
    var selected: String?
    var artwork: Data?
    var template: Bool?
    var playing: Bool?
    var fraction: Double?
    var provider: String?

    static let metricKey = "beaconBarMetric"

    mutating func agents(now: Date) {
        let snapshot = AgentUsageService.shared.snapshot
        let active = AgentProvider.allCases.filter { p in snapshot.live.contains { $0.provider == p } }
        guard let first = active.first else { return }
        provider = first.rawValue
        symbol = first.symbol
        title = active.map(\.displayName).joined(separator: " + ")
        let display = NotchAgentSupport.limitDisplay()
        let limits = snapshot.limits[first]
        for (mode, label) in [(NotchAgentReadout.elapsed, "Elapsed"), (.tokens, "Output tokens"), (.cost, "Est. cost")] {
            metrics.append(Metric(id: mode.rawValue, label: label,
                value: NotchAgentSupport.stripReading(snapshot, readout: mode, display: display, now: now)))
        }
        for kind in [AgentLimitWindow.Kind.session, .weekly] {
            guard let raw = limits?.windows.first(where: { $0.kind == kind && $0.scope == nil }) else { continue }
            let window = AgentLimitSupport.current(raw, at: now)
            let share = display == .used ? window.usedFraction : window.remainingFraction
            let remaining = window.resetsAt.map { $0.timeIntervalSince(now) } ?? 0
            let reset = remaining > 0 ? "Resets in " + AgentFormat.duration(remaining, locale: .current, units: 1) : nil
            metrics.append(Metric(id: kind.rawValue, label: kind == .session ? "Session" : "Weekly",
                value: AgentFormat.percent(share) + (display == .used ? " used" : " left"),
                fraction: share, used: window.usedFraction, reset: reset))
        }
        // Keep the bar choice independent of the physical island's readout.
        let key = UserDefaults.standard.string(forKey: Self.metricKey)
        let binding = metrics.filter { $0.used != nil }.max { ($0.used ?? 0) < ($1.used ?? 0) }
        guard let item = metrics.first(where: { $0.id == key }) ?? binding ?? metrics.first else { return }
        selected = item.id
        value = item.value + (item.id == "tokens" ? " out" : item.id == "cost" ? " est." : "")
        detail = item.fraction == nil ? "" : item.label
        fraction = item.fraction
    }
}

final class BeaconBarPublisher {
    private(set) var drops: [UInt32: CGFloat] = [:]
    private var last = BeaconBarActivity()
    private var clock: Timer?
    private weak var source: NSImage?
    private var thumbnail: Data?
    private let queue = DispatchQueue(label: "Beacon.bar.replies")

    func register(_ id: UInt32, drop: Int) {
        drops[id] = drop > 0 ? CGFloat(drop) : nil
    }

    func clear() {
        clock?.invalidate()
        clock = nil
        source = nil
        thumbnail = nil
        send(BeaconBarActivity())
    }

    private func image(_ image: NSImage?) -> Data? {
        guard let image else { return nil }
        if source === image { return thumbnail }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: CGRect(x: 0, y: 0, width: 48, height: 48))
        NSGraphicsContext.restoreGraphicsState()
        source = image
        thumbnail = bitmap.representation(using: .png, properties: [:])
        return thumbnail
    }

    func publish(_ service: NotchService, displays: [UInt32], notice: NotchNotice?, expandedDisplay: UInt32?) {
        guard !displays.isEmpty, notice != nil || service.compactActivity != nil else { clear(); return }
        let now = Date()
        let language = L10n.shared.language
        var frame = BeaconBarActivity(displays: displays.sorted(), expandedDisplay: expandedDisplay)
        if let notice {
            frame.kind = "notice"
            frame.title = notice.title
            frame.symbol = notice.symbol
            if notice.notification == nil { frame.detail = notice.detail }
            frame.fraction = notice.level
        } else if let activity = service.compactActivity {
            let companion = service.compactCompanion
            frame.kind = companion.map { activity.rawValue + "+" + $0.rawValue } ?? activity.rawValue
            frame.title = activity.title(language)
            frame.symbol = activity.symbol
            let singles = service.compactActivities.map { BeaconBarActivity.Choice(id: $0.rawValue, label: $0.title(language)) }
            let pairs = service.compactActivityCombinations.map { BeaconBarActivity.Choice(id: $0.id, label: $0.title(language)) }
            frame.choices = singles + pairs
            switch activity {
            case .timer:
                let timer = NotchTimerService.shared
                frame.title = FeatureStrings.notchActivities(language).phase(timer.session.phase)
                frame.value = NotchTimerSupport.clockText(for: timer.session, at: timer.now)
                if timer.session.isPaused { frame.symbol = "pause.circle" }
            case .music:
                let music = NotchMusicService.shared
                frame.artwork = image(music.artwork)
                frame.title = music.playback?.track.title ?? frame.title
                frame.detail = music.playback?.track.artist ?? ""
                frame.playing = music.playback?.isPlaying
            case .calendar:
                if let event = NotchCalendarService.shared.countdown {
                    frame.title = NotchCapsuleLayout.calendarTitle(event, language: language)
                    frame.detail = NotchCalendarSupport.timeText(event, locale: language.formattingLocale())
                    let countdown = NotchCalendarSupport.countdownText(until: event.target, now: now)
                    frame.value = (event.ongoing ? "Ends in " : "In ") + countdown
                }
            case .watch:
                let watch = NotchWatchService.shared
                if watch.state == .hidden { frame.symbol = "eye.slash" }
                else if !watch.headline.isEmpty { frame.title = watch.headline }
            case .downloads:
                if let file = NotchDownloadService.shared.items.first(where: { $0.active && !$0.completed }) {
                    frame.title = file.name
                    frame.fraction = file.fraction
                    frame.value = file.fraction?.formatted(NotchDownloadSupport.percentFormat(language)) ?? ""
                }
            case .keepAwake:
                frame.symbol = NotchKeepAwakeSupport.symbol
                frame.value = KeepAwakeManager.shared.endDate.map {
                    NotchKeepAwakeSupport.compactText(until: $0, now: now, locale: language.formattingLocale())
                } ?? "∞"
            case .agents:
                frame.agents(now: now)
                if let raw = frame.provider, let provider = AgentProvider(rawValue: raw) {
                    switch AgentMarks.mark(for: provider) {
                    case .template(let mark): frame.artwork = image(mark); frame.template = true
                    case .icon(let mark): frame.artwork = image(mark)
                    case nil: break
                    }
                }
            }
            if let companion {
                frame.symbol = companion.symbol
                frame.detail = activity.title(language)
                frame.title = companion.title(language)
                if companion == .music {
                    let music = NotchMusicService.shared
                    frame.artwork = image(music.artwork)
                    frame.title = music.playback?.track.title ?? frame.title
                }
            }
        }
        frame.title = String(decoding: frame.title.utf8.prefix(512), as: UTF8.self)
        frame.detail = String(decoding: frame.detail.utf8.prefix(256), as: UTF8.self)
        send(frame)
        // The island's own periodic SwiftUI readings aren't running in the bar.
        let needsClock = service.compactActivity.map { [.timer, .calendar, .keepAwake, .agents].contains($0) } ?? false
        if !needsClock {
            clock?.invalidate()
            clock = nil
        } else if clock == nil {
            clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak service] _ in
                service?.publishBarActivity()
            }
            clock?.tolerance = 0.12
        }
    }

    private func send(_ frame: BeaconBarActivity) {
        guard last != frame, var data = try? JSONEncoder().encode(frame) else { return }
        last = frame
        data.insert(contentsOf: "B1 ".utf8, at: 0)
        data.append(10)
        let payload = data
        queue.async { try? FileHandle.standardOutput.write(contentsOf: payload) }
    }
}
#endif
