import AppKit
import Combine
import CoreAudio
import Darwin
import Foundation

struct AppAudioEntry: Identifiable, Equatable {
    let id: String
    let name: String
    let bundleID: String?
    let icon: NSImage
    var processObjectIDs: [AudioObjectID]
    var isPlaying: Bool
    var volume: Float
    var isMuted: Bool
    var peakLevel: Float
    var isTapped: Bool

    static func == (lhs: AppAudioEntry, rhs: AppAudioEntry) -> Bool {
        lhs.id == rhs.id &&
        lhs.name == rhs.name &&
        lhs.bundleID == rhs.bundleID &&
        lhs.processObjectIDs == rhs.processObjectIDs &&
        lhs.isPlaying == rhs.isPlaying &&
        lhs.volume == rhs.volume &&
        lhs.isMuted == rhs.isMuted &&
        lhs.peakLevel == rhs.peakLevel &&
        lhs.isTapped == rhs.isTapped
    }
}

private struct SavedAppSettings: Codable {
    var volume: Float
    var isMuted: Bool
}

@available(macOS 14.2, *)
@MainActor
final class AudioMixerManager: ObservableObject {
    @Published private(set) var apps: [AppAudioEntry] = []
    @Published private(set) var outputDeviceName: String = "出力デバイスなし"
    @Published var masterVolume: Float = 1.0
    @Published var isMasterMuted: Bool = false
    @Published var permissionError: String?
    @Published var showAllApps: Bool = false

    private var controllers: [String: ProcessTapController] = [:]
    private var savedSettings: [String: SavedAppSettings] = [:]
    private var currentOutputDeviceID: AudioDeviceID?
    private var currentOutputDeviceUID: String?

    private var processListListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    private var refreshTimer: Timer?
    private var isPopoverOpen: Bool = false

    private let defaultsKey = "com.inaharu.17Volume.savedAppSettings"
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    init() {
        loadSavedSettings()
        refreshOutputDevice()
        refreshProcesses()
        installCoreAudioListeners()
        startTimer(interval: 2.0)
    }

    func setPopoverOpen(_ open: Bool) {
        isPopoverOpen = open
        if open {
            refreshOutputDevice()
            refreshProcesses()
            startTimer(interval: 0.12)
        } else {
            startTimer(interval: 2.0)
        }
    }

    func manualRefresh() {
        refreshOutputDevice()
        refreshProcesses()
    }

    func setMasterVolume(_ volume: Float) {
        let clamped = max(0.0, min(1.0, volume))
        masterVolume = clamped
        if let deviceID = currentOutputDeviceID {
            CoreAudioHelpers.setDeviceVolume(clamped, for: deviceID)
            if clamped > 0 && isMasterMuted {
                isMasterMuted = false
                CoreAudioHelpers.setDeviceMute(false, for: deviceID)
            }
        }
    }

    func toggleMasterMute() {
        let next = !isMasterMuted
        isMasterMuted = next
        if let deviceID = currentOutputDeviceID {
            CoreAudioHelpers.setDeviceMute(next, for: deviceID)
        }
    }

    func setVolume(_ volume: Float, for appID: String) {
        let clamped = max(0.0, min(1.0, volume))
        guard let index = apps.firstIndex(where: { $0.id == appID }) else { return }

        apps[index].volume = clamped
        if clamped > 0 && apps[index].isMuted {
            apps[index].isMuted = false
        }

        let effectiveGain = apps[index].isMuted ? 0.0 : clamped
        saveSetting(for: appID, volume: clamped, isMuted: apps[index].isMuted)
        applyGain(effectiveGain, for: apps[index], index: index)
    }

    func toggleMute(for appID: String) {
        guard let index = apps.firstIndex(where: { $0.id == appID }) else { return }
        let nextMuted = !apps[index].isMuted
        apps[index].isMuted = nextMuted

        let effectiveGain = nextMuted ? 0.0 : apps[index].volume
        saveSetting(for: appID, volume: apps[index].volume, isMuted: nextMuted)
        applyGain(effectiveGain, for: apps[index], index: index)
    }

    func resetApp(_ appID: String) {
        savedSettings.removeValue(forKey: appID)
        persistSavedSettings()

        if let controller = controllers.removeValue(forKey: appID) {
            controller.teardown()
        }
        if let index = apps.firstIndex(where: { $0.id == appID }) {
            apps[index].volume = 1.0
            apps[index].isMuted = false
            apps[index].isTapped = false
            apps[index].peakLevel = 0.0
        }
    }

    func resetAllApps() {
        savedSettings.removeAll()
        persistSavedSettings()

        for controller in controllers.values {
            controller.teardown()
        }
        controllers.removeAll()

        for index in apps.indices {
            apps[index].volume = 1.0
            apps[index].isMuted = false
            apps[index].isTapped = false
            apps[index].peakLevel = 0.0
        }
        permissionError = nil
    }

    func teardownAll() {
        refreshTimer?.invalidate()
        refreshTimer = nil

        for controller in controllers.values {
            controller.teardown()
        }
        controllers.removeAll()
    }

    // MARK: - Private Audio Control

    private func applyGain(_ gain: Float, for entry: AppAudioEntry, index: Int) {
        if let existing = controllers[entry.id] {
            existing.setGain(gain)
            apps[index].isTapped = existing.isActive
            return
        }

        // Only create a tap when volume is modified or muted
        guard gain < 0.999 else { return }
        guard let outputUID = currentOutputDeviceUID else { return }

        let controller = ProcessTapController(
            appKey: entry.id,
            processObjectIDs: entry.processObjectIDs,
            outputDeviceUID: outputUID,
            initialGain: gain
        )
        do {
            try controller.start()
            controllers[entry.id] = controller
            apps[index].isTapped = true
            permissionError = nil
        } catch {
            controller.teardown()
            permissionError = "システムオーディオ録音権限が必要です。システム設定から許可してください。\n(\(error.localizedDescription))"
        }
    }

    private func startTimer(interval: TimeInterval) {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isPopoverOpen {
                    self.updateMetersAndPlayingState()
                } else {
                    self.refreshProcesses()
                }
            }
        }
    }

    private func updateMetersAndPlayingState() {
        let processIDs = CoreAudioHelpers.processObjectList()
        var playingByPID: [AudioObjectID: Bool] = [:]
        for objID in processIDs {
            playingByPID[objID] = CoreAudioHelpers.processIsRunningOutput(for: objID)
        }

        // If the set of process objects changed, do a full refresh
        let currentSet = Set(apps.flatMap(\.processObjectIDs))
        let newSet = Set(processIDs.filter { objID in
            guard let pid = CoreAudioHelpers.processPID(for: objID) else { return false }
            return pid > 0 && pid != ownPID
        })
        if newSet != currentSet {
            refreshProcesses()
            return
        }

        for index in apps.indices {
            let isPlaying = apps[index].processObjectIDs.contains { playingByPID[$0] == true }
            apps[index].isPlaying = isPlaying
            if let controller = controllers[apps[index].id] {
                apps[index].peakLevel = controller.currentPeakLevel()
                apps[index].isTapped = controller.isActive
            } else {
                apps[index].peakLevel = 0.0
                apps[index].isTapped = false
            }
        }

        refreshOutputDevice()
    }

    private func refreshOutputDevice() {
        guard let deviceID = CoreAudioHelpers.defaultOutputDeviceID(),
              let uid = CoreAudioHelpers.deviceUID(for: deviceID) else {
            outputDeviceName = "出力デバイスなし"
            currentOutputDeviceID = nil
            currentOutputDeviceUID = nil
            return
        }

        let deviceChanged = currentOutputDeviceUID != uid
        currentOutputDeviceID = deviceID
        currentOutputDeviceUID = uid
        outputDeviceName = CoreAudioHelpers.deviceName(for: deviceID) ?? "不明なデバイス"

        if let vol = CoreAudioHelpers.deviceVolume(for: deviceID) {
            masterVolume = vol
        }
        isMasterMuted = CoreAudioHelpers.deviceMute(for: deviceID)

        if deviceChanged {
            for (appID, controller) in controllers {
                do {
                    try controller.update(processObjectIDs: controller.processObjectIDs, outputDeviceUID: uid)
                } catch {
                    controller.teardown()
                    controllers.removeValue(forKey: appID)
                }
            }
        }
    }

    private func refreshProcesses() {
        let rawProcessObjects = CoreAudioHelpers.processObjectList()

        struct GroupAccumulator {
            let key: String
            let name: String
            let bundleID: String?
            let icon: NSImage
            var objectIDs: [AudioObjectID]
            var isPlaying: Bool
        }

        var grouped: [String: GroupAccumulator] = [:]

        for objectID in rawProcessObjects {
            guard let pid = CoreAudioHelpers.processPID(for: objectID),
                  pid > 0,
                  pid != ownPID else {
                continue
            }

            let isPlaying = CoreAudioHelpers.processIsRunningOutput(for: objectID)
            let resolved = resolveApplication(for: pid, processObjectID: objectID)

            // Skip anonymous background system processes unless they are actively playing audio
            if resolved.isAnonymous && !isPlaying {
                continue
            }

            if var existing = grouped[resolved.key] {
                existing.objectIDs.append(objectID)
                existing.isPlaying = existing.isPlaying || isPlaying
                grouped[resolved.key] = existing
            } else {
                grouped[resolved.key] = GroupAccumulator(
                    key: resolved.key,
                    name: resolved.name,
                    bundleID: resolved.bundleID,
                    icon: resolved.icon,
                    objectIDs: [objectID],
                    isPlaying: isPlaying
                )
            }
        }

        // Tear down controllers for apps that have quit
        let activeKeys = Set(grouped.keys)
        for (key, controller) in controllers where !activeKeys.contains(key) {
            controller.teardown()
            controllers.removeValue(forKey: key)
        }

        var updatedApps: [AppAudioEntry] = []
        for acc in grouped.values {
            let saved = savedSettings[acc.key]
            let volume = saved?.volume ?? 1.0
            let isMuted = saved?.isMuted ?? false
            let gain = isMuted ? 0.0 : volume

            var isTapped = false
            var peak: Float = 0.0

            if let controller = controllers[acc.key] {
                if let uid = currentOutputDeviceUID {
                    try? controller.update(processObjectIDs: acc.objectIDs, outputDeviceUID: uid)
                }
                controller.setGain(gain)
                isTapped = controller.isActive
                peak = controller.currentPeakLevel()
            } else if gain < 0.999, let uid = currentOutputDeviceUID {
                let controller = ProcessTapController(
                    appKey: acc.key,
                    processObjectIDs: acc.objectIDs,
                    outputDeviceUID: uid,
                    initialGain: gain
                )
                do {
                    try controller.start()
                    controllers[acc.key] = controller
                    isTapped = true
                    permissionError = nil
                } catch {
                    controller.teardown()
                }
            }

            updatedApps.append(
                AppAudioEntry(
                    id: acc.key,
                    name: acc.name,
                    bundleID: acc.bundleID,
                    icon: acc.icon,
                    processObjectIDs: acc.objectIDs,
                    isPlaying: acc.isPlaying,
                    volume: volume,
                    isMuted: isMuted,
                    peakLevel: peak,
                    isTapped: isTapped
                )
            )
        }

        // Sort: Playing first, then modified/tapped, then alphabetical
        updatedApps.sort { lhs, rhs in
            if lhs.isPlaying != rhs.isPlaying {
                return lhs.isPlaying && !rhs.isPlaying
            }
            if lhs.isTapped != rhs.isTapped {
                return lhs.isTapped && !rhs.isTapped
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        self.apps = updatedApps
    }

    private struct ResolvedApp {
        let key: String
        let name: String
        let bundleID: String?
        let icon: NSImage
        let isAnonymous: Bool
    }

    private func resolveApplication(for pid: pid_t, processObjectID: AudioObjectID) -> ResolvedApp {
        let regularApps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }

        // 1. Check executable path via proc_pidpath to find the outermost .app bundle (handles Chrome/Electron/Arc/Discord XPC helpers even when ppid == 1)
        if let execPath = executablePath(for: pid),
           let outerAppPath = outermostAppBundlePath(from: execPath) {
            let outerURL = URL(fileURLWithPath: outerAppPath).standardizedFileURL
            if let matchedApp = regularApps.first(where: { $0.bundleURL?.standardizedFileURL == outerURL }) {
                let bundleID = matchedApp.bundleIdentifier
                let name = matchedApp.localizedName ?? bundleID ?? outerURL.deletingPathExtension().lastPathComponent
                let icon = matchedApp.icon ?? NSWorkspace.shared.icon(forFile: outerAppPath)
                let key = bundleID ?? outerAppPath
                return ResolvedApp(key: key, name: name, bundleID: bundleID, icon: icon, isAnonymous: false)
            }
        }

        // 2. Walk up process tree to find an owning .regular NSRunningApplication
        var cursorPID = pid
        var fallbackApp: NSRunningApplication?

        for _ in 0..<8 {
            if let runningApp = NSRunningApplication(processIdentifier: cursorPID) {
                if runningApp.activationPolicy == .regular {
                    let bundleID = runningApp.bundleIdentifier
                    let name = runningApp.localizedName ?? bundleID ?? "App (\(cursorPID))"
                    let icon = runningApp.icon ?? defaultAppIcon()
                    let key = bundleID ?? "pid-\(cursorPID)"
                    return ResolvedApp(key: key, name: name, bundleID: bundleID, icon: icon, isAnonymous: false)
                }
                if fallbackApp == nil {
                    fallbackApp = runningApp
                }
            }
            let parent = parentPID(of: cursorPID)
            if parent <= 1 || parent == cursorPID {
                break
            }
            cursorPID = parent
        }

        let coreBundle = CoreAudioHelpers.processBundleID(for: processObjectID)

        // 3. Map Safari WebKit GPU / Media helper processes to Safari when Safari is running
        let candidateBundle = fallbackApp?.bundleIdentifier ?? coreBundle ?? ""
        let candidateName = fallbackApp?.localizedName ?? ""
        if candidateBundle.hasPrefix("com.apple.WebKit.") || candidateName.hasPrefix("Safari") {
            if let safari = regularApps.first(where: {
                $0.bundleIdentifier == "com.apple.Safari" || $0.bundleIdentifier == "com.apple.SafariTechnologyPreview"
            }) {
                let bid = safari.bundleIdentifier ?? "com.apple.Safari"
                let name = safari.localizedName ?? "Safari"
                let icon = safari.icon ?? defaultAppIcon()
                return ResolvedApp(key: bid, name: name, bundleID: bid, icon: icon, isAnonymous: false)
            }
        }

        if let app = fallbackApp {
            let rawBundle = app.bundleIdentifier
            if let rawBundle, let parentMatch = findParentRunningApp(forHelperBundleID: rawBundle, in: regularApps) {
                let key = parentMatch.bundleIdentifier ?? rawBundle
                let name = parentMatch.localizedName ?? key
                let icon = parentMatch.icon ?? defaultAppIcon()
                return ResolvedApp(key: key, name: name, bundleID: parentMatch.bundleIdentifier, icon: icon, isAnonymous: false)
            }
            let key = rawBundle ?? "pid-\(app.processIdentifier)"
            let name = app.localizedName ?? rawBundle ?? "App (\(app.processIdentifier))"
            let icon = app.icon ?? defaultAppIcon()
            return ResolvedApp(key: key, name: name, bundleID: rawBundle, icon: icon, isAnonymous: false)
        }

        let key = coreBundle ?? "pid-\(pid)"
        let name = coreBundle?.components(separatedBy: ".").last ?? "Process \(pid)"
        return ResolvedApp(key: key, name: name, bundleID: coreBundle, icon: defaultAppIcon(), isAnonymous: true)
    }

    private func executablePath(for pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let ret = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard ret > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(ret)), as: UTF8.self)
    }

    private func outermostAppBundlePath(from path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<range.upperBound].dropLast())
    }

    private func findParentRunningApp(
        forHelperBundleID helperBundleID: String,
        in regularApps: [NSRunningApplication]
    ) -> NSRunningApplication? {
        regularApps.first { app in
            guard let bid = app.bundleIdentifier else { return false }
            return helperBundleID.hasPrefix(bid + ".")
        }
    }

    private func parentPID(of pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let result = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard result == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }

    private func defaultAppIcon() -> NSImage {
        NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
    }

    // MARK: - CoreAudio Listeners

    private func installCoreAudioListeners() {
        var processListAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let processBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshProcesses()
            }
        }
        self.processListListenerBlock = processBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &processListAddress,
            DispatchQueue.main,
            processBlock
        )

        var outputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let outputBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshOutputDevice()
            }
        }
        self.defaultOutputListenerBlock = outputBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &outputAddress,
            DispatchQueue.main,
            outputBlock
        )
    }

    // MARK: - Persistence

    private func saveSetting(for appID: String, volume: Float, isMuted: Bool) {
        if volume >= 0.999 && !isMuted {
            savedSettings.removeValue(forKey: appID)
        } else {
            savedSettings[appID] = SavedAppSettings(volume: volume, isMuted: isMuted)
        }
        persistSavedSettings()
    }

    private func loadSavedSettings() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: SavedAppSettings].self, from: data) else {
            return
        }
        savedSettings = decoded
    }

    private func persistSavedSettings() {
        if let data = try? JSONEncoder().encode(savedSettings) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
