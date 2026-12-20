// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
#if BEACON
import OSLog
#endif

// Select backup mode before cleanup and diagnostic arguments can act. Invalid
// backup commands must leave files, input mappings and recovery journals alone.
if let command = SettingsBackupSupport.command(in: CommandLine.arguments) {
    SettingsBackup.runCommandAndExit(command)
}

SuperKeyMappingGuard.runIfRequestedAndExit()
Defaults.register()
#if BEACON
// Keep the launcher independent of the installed utility suite. Other modules
// remain available through Settings, without registering their shortcuts at launch.
let launcherFeatures = BeaconIslandProfile.features.union([.textSnippets])
var launcherDefaults = AppFeature.allCases.reduce(into: [String: Any]()) {
    $0[$1.availabilityKey] = launcherFeatures.contains($1)
}
launcherDefaults[DefaultsKey.hasOnboarded] = true
launcherDefaults[DefaultsKey.commandBarShortcutEnabled] = true
launcherDefaults[DefaultsKey.commandBarCompactMode] = true
launcherDefaults[DefaultsKey.commandBarSpotlight] = true
launcherDefaults[DefaultsKey.clipboardHistoryShortcutEnabled] = false
launcherDefaults.merge(BeaconIslandProfile.preferences) { _, value in value }
// Older launcher builds ran the suite's legacy glass migration while the
// island was unavailable. Only repair that generated value on first use.
let settings = UserDefaults.standard
let profileKey = "beaconIslandProfileInstalled"
if !settings.bool(forKey: profileKey) {
    if let domain = Bundle.main.bundleIdentifier,
       settings.persistentDomain(forName: domain)?[DefaultsKey.notchEnabled] == nil {
        settings.set(true, forKey: DefaultsKey.notchLiquidGlassEnabled)
    }
    settings.set(true, forKey: profileKey)
}
settings.register(defaults: launcherDefaults)
#endif
NotchControlItem.keyboardLightIsSupported = { BrightnessService.keyboardLightIsSupported }
MouseAccelerationGuard.runIfRequestedAndExit()
MouseAccelerationService.recoverPendingAtLaunch()

if CommandLine.arguments.contains("--selftest") {
    SelfTest.runAndExit()
}
if CommandLine.arguments.contains("--sensors") {
    SensorDump.runAndExit()
}
if CommandLine.arguments.contains("--uninstall") {
    Uninstaller.runAndExit()
}

#if VORSSAINT_DEVELOPMENT
// A probe mode on its own would otherwise launch the whole app, and TCC kills
// that from a shell whose host app lacks a Bluetooth usage description. The
// commands above come first, so `--selftest` beside a probe mode runs the
// selftest, not the probe.
if NotchPresentationProbe.isRequested(by: CommandLine.arguments) {
    NotchPresentationProbe.runAndExit()
}
#endif

#if BEACON
// LaunchServices may find the nested app by name. Only OmniWM can start a
// hosted session with the command pipe and the right Accessibility identity.
if !AppInfo.isHostedByOmniWM {
    let helpers = Bundle.main.bundleURL.deletingLastPathComponent()
    let host = helpers.deletingLastPathComponent().deletingLastPathComponent()
    if helpers.lastPathComponent == "Helpers",
       Bundle(url: host)?.bundleIdentifier == "com.barut.OmniWM.dev" {
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.barut.OmniWM.dev").isEmpty {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: host, configuration: config) { _, error in
                if let error { NSLog("Could not start OmniWM Dev: %@", error.localizedDescription) }
                exit(error == nil ? 0 : 1)
            }
            RunLoop.main.run()
        }
        exit(0)
    }
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
#if BEACON
if AppInfo.isHostedByOmniWM {
    // OmniWM owns the write end. EOF also covers an unexpected host exit.
    FileHandle.standardInput.readabilityHandler = { handle in
        let commands = handle.availableData
        if commands.isEmpty {
            handle.readabilityHandler = nil
            DispatchQueue.main.async { NSApp.terminate(nil) }
        } else {
            DispatchQueue.main.async {
                if BeaconTheme.shared.receive(commands, bar: NotchService.shared.barCommand) {
                    (NSApp.delegate as? AppDelegate)?.openHostedSettings()
                }
            }
        }
    }
    let logger = Logger(subsystem: "dev.gavinbender.beacon.dev", category: "Host")
    logger.notice("Hosted by OmniWM, Accessibility trusted = \(AXIsProcessTrusted(), privacy: .public)")
}
#endif
app.run()
