import AppKit
import Observation

@MainActor
protocol AudioRouting: AnyObject {
    func devices() -> [AudioDevice]
    func observe(_ onChange: @escaping () -> Void)
    func setVolume(_ value: Double, for device: AudioDevice) -> Bool
    func setMuted(_ muted: Bool, for device: AudioDevice) -> Bool
}

extension AudioHardware: AudioRouting {}

protocol MusicRouting: Sendable {
    var running: Bool { get }
    func snapshot() async throws -> MusicAirPlay.Snapshot
    func playback(_ command: MusicAirPlay.Command) async throws -> Bool
    func setVolume(_ volume: Double, for device: MusicAirPlay.Device) async throws
}

extension MusicAirPlay: MusicRouting {
    nonisolated var running: Bool { Self.isRunning }
}

@MainActor @Observable
final class Mixer {
    private let hardware: AudioRouting
    private let music: MusicRouting
    private let defaults: UserDefaults
    private var outputs: [AudioDevice] = []
    private var selectedPod: MusicAirPlay.Device?
    private var additionalPods: Set<String>
    private(set) var musicEnabled: Bool
    private(set) var musicRunning = false
    private(set) var musicError: String?
    private(set) var audioError: String?
    private(set) var isPlaying = false
    private(set) var playbackBusy = false
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var pendingLevel: Double?

    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var write: Task<Void, Never>?
    @ObservationIgnored private var visible = false
    var scanning: Bool { scan != nil }

    init(hardware: AudioRouting = AudioHardware(), music: MusicRouting = MusicAirPlay(),
         defaults: UserDefaults = .standard) {
        self.hardware = hardware
        self.music = music
        self.defaults = defaults
        musicEnabled = defaults.bool(forKey: "musicEnabled")
        additionalPods = Set(defaults.stringArray(forKey: "airPodsUIDs") ?? [])
        hardware.observe { [weak self] in self?.refreshOutputs() }
        refreshOutputs()
    }

    var paused: Bool {
        outputs.contains { $0.isAirPods || isMarked($0) }
    }

    var speakers: AudioDevice? {
        let candidates = outputs.filter(\.isBuiltInSpeaker)
        return candidates.first(where: \.isDefault) ?? candidates.first
    }

    // A default AirPlay endpoint may expose only the room's name. Accept it
    // when Music independently identifies that selected room as a HomePod.
    var systemHomePod: AudioDevice? {
        guard !paused, let route = outputs.first(where: { $0.isAirPlay && $0.isDefault }) else { return nil }
        let matchesMusic = selectedPod.map {
            !$0.name.isEmpty && $0.name.caseInsensitiveCompare(route.name) == .orderedSame
        } ?? false
        guard route.isHomePod || matchesMusic else { return nil }
        return route.canSetVolume || selectedPod == nil ? route : nil
    }

    var musicHomePod: MusicAirPlay.Device? {
        guard !paused, musicEnabled, musicRunning, systemHomePod == nil else { return nil }
        return selectedPod
    }

    var otherBluetooth: [AudioDevice] {
        outputs.filter { $0.isBluetooth && !$0.isAirPods && !$0.uid.isEmpty }
    }

    func isMarked(_ device: AudioDevice) -> Bool {
        device.isBluetooth && additionalPods.contains(device.uid)
    }

    func toggleMark(_ device: AudioDevice) {
        guard otherBluetooth.contains(where: { $0.uid == device.uid }) else { return }
        if isMarked(device) { additionalPods.remove(device.uid) }
        else { additionalPods.insert(device.uid) }
        defaults.set(Array(additionalPods), forKey: "airPodsUIDs")
        handlePause()
    }

    private func refreshOutputs() {
        let devices = hardware.devices()
        guard devices != outputs else { return }
        let wasPaused = paused
        outputs = devices
        if wasPaused != paused { handlePause() }
    }

    private func handlePause() {
        if paused {
            resetMusic()
            audioError = nil
        } else if visible {
            refreshMusic()
        }
    }

    func show() {
        visible = true
        audioError = nil
        refreshOutputs()
        refreshMusic()
    }

    func hide() {
        visible = false
        // Allow a final adjustment to settle when the panel closes.
        scan?.cancel()
        scan = nil
        if write == nil { selectedPod = nil }
    }

    func tick() {
        guard visible else { return }
        refreshOutputs()
        if musicError == nil || !music.running { refreshMusic() }
    }

    private func checkedTarget(_ previous: AudioDevice) -> AudioDevice? {
        refreshOutputs()
        guard !paused else { return nil }
        let current = previous.isAirPlay ? systemHomePod : speakers
        guard let current, current.uid == previous.uid, current.id == previous.id,
              current.name == previous.name else { return nil }
        return current
    }

    func adjust(_ value: Double, for device: AudioDevice) {
        guard value.isFinite, let live = checkedTarget(device), live.canSetVolume else { return }
        let level = min(1, max(0, value))
        var ok = hardware.setVolume(level, for: live)
        if ok, level > 0, live.isMuted, live.canMute, checkedTarget(live) != nil {
            ok = hardware.setMuted(false, for: live)
        }
        audioError = ok ? nil : "Could not adjust \(live.name). Check Sound settings."
        refreshOutputs()
    }

    func mute(_ device: AudioDevice) {
        guard let live = checkedTarget(device), live.canMute else { return }
        let ok = hardware.setMuted(!live.isMuted, for: live)
        audioError = ok ? nil : "Could not change mute for \(live.name)."
        refreshOutputs()
    }

    func connectMusic() {
        startMusic(command: nil)
    }

    func perform(_ command: MusicAirPlay.Command) {
        startMusic(command: command)
    }

    private func startMusic(command: MusicAirPlay.Command?) {
        refreshOutputs()
        guard !paused, !playbackBusy else { return }
        musicEnabled = true
        musicError = nil
        defaults.set(true, forKey: "musicEnabled")
        if command == nil && music.running {
            refreshMusic()
            return
        }
        scan?.cancel()
        scan = nil
        playbackBusy = true
        playbackTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    playbackBusy = false
                    playbackTask = nil
                    if visible && musicError == nil { refreshMusic() }
                }
            }
            do {
                refreshOutputs()
                try Task.checkCancellation()
                if !music.running {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = false
                    _ = try await NSWorkspace.shared.openApplication(
                        at: URL(fileURLWithPath: "/System/Applications/Music.app"), configuration: config)
                }
                refreshOutputs()
                try Task.checkCancellation()
                guard musicEnabled, !paused else { return }
                musicRunning = music.running
                if let command {
                    let playing = try await music.playback(command)
                    try Task.checkCancellation()
                    isPlaying = playing
                }
            } catch {
                if !Task.isCancelled { musicError = error.localizedDescription }
            }
        }
    }

    func disconnectMusic() {
        musicEnabled = false
        defaults.set(false, forKey: "musicEnabled")
        resetMusic()
    }

    private func resetMusic() {
        scan?.cancel()
        scan = nil
        write?.cancel()
        write = nil
        pendingLevel = nil
        playbackTask?.cancel()
        playbackTask = nil
        playbackBusy = false
        isPlaying = false
        musicRunning = false
        selectedPod = nil
        musicError = nil
    }

    private func refreshMusic() {
        guard musicEnabled, !paused, !playbackBusy else { return }
        musicRunning = music.running
        guard musicRunning else {
            resetMusic()
            return
        }
        guard scan == nil, write == nil else { return }
        scan = Task { [weak self, music] in
            do {
                let result = try await music.snapshot()
                guard !Task.isCancelled, let self else { return }
                self.isPlaying = result.playing
                self.selectedPod = result.devices.first(where: \.selected)
                self.musicError = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.selectedPod = nil
                self.musicError = error.localizedDescription
            }
            self?.scan = nil
        }
    }

    private func isCurrent(_ pod: MusicAirPlay.Device) -> Bool {
        refreshOutputs()
        guard pod.selected, music.running, let active = musicHomePod else { return false }
        return active.id == pod.id && active.name == pod.name
    }

    func adjust(_ value: Double, for pod: MusicAirPlay.Device) {
        guard value.isFinite, isCurrent(pod) else { return }
        scan?.cancel()
        scan = nil
        let level = (min(1, max(0, value)) * 100).rounded() / 100
        guard level != selectedPod?.volume else { return }
        selectedPod = .init(id: pod.id, name: pod.name, volume: level, selected: true)
        pendingLevel = level

        // One writer per gesture. New samples only replace the unsent value.
        // Never restart a countdown or cancel an in-flight event during a drag.
        guard write == nil else { return }
        write = Task { [weak self] in
            await self?.sendLevels(to: pod)
        }
    }

    private func sendLevels(to pod: MusicAirPlay.Device) async {
        defer {
            if !Task.isCancelled {
                write = nil
                pendingLevel = nil
                if !visible { selectedPod = nil }
            }
        }
        let clock = ContinuousClock()
        while !Task.isCancelled, let level = pendingLevel {
            guard isCurrent(pod), !Task.isCancelled else {
                if !Task.isCancelled && systemHomePod == nil { selectedPod = nil }
                return
            }
            pendingLevel = nil
            let next = clock.now + .milliseconds(33)
            do {
                try await music.setVolume(level, for: pod)
                try Task.checkCancellation()
                musicError = nil
                // Cap the event rate while preserving the last value on release.
                try await clock.sleep(until: next)
            } catch {
                guard !Task.isCancelled else { return }
                selectedPod = nil
                musicError = error.localizedDescription
                return
            }
        }
    }
}
