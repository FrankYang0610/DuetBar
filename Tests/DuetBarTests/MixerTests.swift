import CoreAudio
import Foundation
import os
import Testing
@testable import DuetBar

private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
}

@MainActor
private final class FakeAudio: AudioRouting {
    enum Write: Equatable {
        case volume(String, Double)
        case mute(String, Bool)
    }

    var connected: [AudioDevice] = []
    var writes: [Write] = []
    private var notify: (() -> Void)?
    func devices() -> [AudioDevice] { connected }
    func observe(_ onChange: @escaping () -> Void) { notify = onChange }
    func publish(_ outputs: [AudioDevice]) {
        connected = outputs
        notify?()
    }
    func setVolume(_ value: Double, for device: AudioDevice) -> Bool {
        writes.append(.volume(device.uid, value))
        return true
    }
    func setMuted(_ muted: Bool, for device: AudioDevice) -> Bool {
        writes.append(.mute(device.uid, muted))
        return true
    }
}

private actor FakeMusic: MusicRouting {
    private nonisolated let status = OSAllocatedUnfairLock(initialState: true)
    nonisolated var running: Bool {
        get { status.withLock { $0 } }
        set { status.withLock { $0 = newValue } }
    }
    nonisolated let room = MusicAirPlay.Device(id: "42", name: "Study", volume: 0.3, selected: true)
    private(set) var writes: [MusicAirPlay.Device] = []
    private(set) var started: [Double] = []
    private(set) var cancelled: [Double] = []
    private(set) var commands: [MusicAirPlay.Command] = []
    private var playing = false
    private var holdingWrites = false
    private var rooms: [MusicAirPlay.Device]?
    func publish(_ devices: [MusicAirPlay.Device]) { rooms = devices }
    func holdWrites(_ hold: Bool) { holdingWrites = hold }
    func setPlaying(_ value: Bool) { playing = value }
    func snapshot() async throws -> MusicAirPlay.Snapshot {
        .init(playing: playing, devices: rooms ?? [room])
    }
    func playback(_ command: MusicAirPlay.Command) async throws -> Bool {
        commands.append(command)
        if command == .playPause { playing.toggle() }
        return playing
    }
    func setVolume(_ volume: Double, for device: MusicAirPlay.Device) async throws {
        started.append(volume)
        do {
            while holdingWrites { try await Task.sleep(for: .milliseconds(2)) }
            try Task.checkCancellation()
        } catch {
            cancelled.append(volume)
            throw error
        }
        writes.append(.init(id: device.id, name: device.name, volume: volume, selected: device.selected))
    }
}

@Suite @MainActor
final class MixerTests {
    private let audio = FakeAudio()
    private let music = FakeMusic()
    private let defaults = MemoryDefaults()
    private lazy var mixer = Mixer(hardware: audio, music: music, defaults: defaults)

    private func output(_ id: UInt32, _ name: String, _ transport: UInt32,
                        uid: String? = nil, muted: Bool = false, isDefault: Bool? = nil,
                        writable: Bool = true) -> AudioDevice {
        AudioDevice(id: id, uid: uid ?? String(id), name: name, model: "", transport: transport,
                    isDefault: isDefault ?? (id == 1), volume: 0.25, canSetVolume: writable, isMuted: muted, canMute: writable)
    }
    private var mac: AudioDevice { output(1, "Mac", kAudioDeviceTransportTypeBuiltIn) }
    private var room: AudioDevice { output(2, "Study HomePod", kAudioDeviceTransportTypeAirPlay, isDefault: true) }
    private var local: AudioDevice { output(1, "Mac", kAudioDeviceTransportTypeBuiltIn, isDefault: false) }
    private var buds: AudioDevice { output(3, "AirPods Pro", kAudioDeviceTransportTypeBluetooth) }

    @Test func nonDefaultAirPodsPauseBothOutputsAndDisconnectResumes() async {
        audio.connected = [local, room]
        #expect(!mixer.paused)
        audio.publish([local, room, buds])
        #expect(mixer.paused)
        mixer.adjust(0.6, for: local)
        mixer.mute(room)
        #expect(audio.writes.isEmpty)
        audio.publish([local, room])
        #expect(!mixer.paused)
        mixer.adjust(0.6, for: room)
        mixer.mute(local)
        #expect(audio.writes == [.volume(room.uid, 0.6), .mute(local.uid, true)])
    }

    @Test func writesRecheckIdentityAndAirPodsBeforeNotificationsArrive() async {
        audio.connected = [local, room]
        #expect(mixer.systemHomePod == room)
        audio.connected = [local, output(room.id, room.name, room.transport, uid: "replacement", isDefault: true)]
        mixer.adjust(0.9, for: room)
        mixer.mute(room)
        audio.connected = [local, buds]
        mixer.adjust(0.9, for: local)
        #expect(mixer.paused)
        #expect(audio.writes.isEmpty)
    }

    @Test func airPlayRejectsReusedEndpointAndLostEligibility() async {
        let study = output(1, "Study HomePod", kAudioDeviceTransportTypeAirPlay)
        audio.connected = [study]
        #expect(mixer.systemHomePod == study)
        audio.connected = [output(study.id, "Kitchen HomePod", study.transport)]
        mixer.adjust(0.7, for: study)
        mixer.mute(study)
        audio.connected = [output(study.id, study.name, study.transport, isDefault: false)]
        mixer.adjust(0.7, for: study)
        mixer.mute(study)
        #expect(mixer.systemHomePod == nil)
        #expect(audio.writes.isEmpty)
    }

    @Test func manualIdentificationFollowsBluetoothUIDAcrossReconnectAndRestart() async {
        let renamed = output(7, "Buds", kAudioDeviceTransportTypeBluetooth)
        audio.connected = [mac, renamed]
        #expect(!mixer.paused)
        mixer.toggleMark(renamed)
        #expect(mixer.paused)
        audio.publish([mac, output(7, "Buds", renamed.transport, uid: "other")])
        #expect(!mixer.paused)
        let reconnected = output(9, "New name", renamed.transport, uid: renamed.uid)
        audio.publish([mac, reconnected])
        let restarted = Mixer(hardware: audio, music: music, defaults: defaults)
        #expect(restarted.paused)
        restarted.toggleMark(reconnected)
        #expect(!restarted.paused)
    }

    @Test func headphonesExcludedAndLevelsClampedBeforeUnmuting() async {
        var jack = mac
        jack.isHeadphoneJack = true
        let speaker = output(5, "Mac Speakers", mac.transport, muted: true)
        audio.connected = [jack, speaker]
        #expect(mixer.speakers == speaker)
        mixer.adjust(0.2, for: jack)
        mixer.adjust(.nan, for: speaker)
        mixer.adjust(2, for: speaker)
        #expect(audio.writes == [.volume(speaker.uid, 1), .mute(speaker.uid, false)])
    }

    private func waitForScan(expecting expected: MusicAirPlay.Device?) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while mixer.scanning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!mixer.scanning)
        #expect(mixer.musicError == nil)
        #expect(mixer.musicHomePod == expected)
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(3))
        }
        try #require(await condition())
    }

    @Test func playbackReflectsMusicStateAndSendsOneCommandPerAction() async throws {
        await music.setPlaying(true)
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        #expect(mixer.isPlaying)
        let sequence: [MusicAirPlay.Command] = [.previous, .next, .playPause, .playPause]
        for (command, expected) in zip(sequence, [true, true, false, true]) {
            mixer.perform(command)
            #expect(mixer.playbackBusy)
            try await waitUntil { !self.mixer.playbackBusy }
            try await waitForScan(expecting: music.room)
            #expect(mixer.isPlaying == expected)
        }
        let commands = await music.commands
        #expect(commands == sequence)
        await music.setPlaying(false)
        mixer.tick()
        try await waitForScan(expecting: music.room)
        #expect(!mixer.isPlaying)
    }

    @Test func playbackCommandsStayDisabledUntilAirPodsDisconnect() async throws {
        audio.connected = [mac]
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        mixer.perform(.playPause)
        #expect(mixer.playbackBusy)
        audio.publish([mac, buds])
        #expect(mixer.paused)
        mixer.perform(.previous)
        mixer.perform(.playPause)
        mixer.perform(.next)
        #expect(!mixer.playbackBusy)
        audio.publish([mac])
        try await waitForScan(expecting: music.room)
        #expect(await music.commands.isEmpty)
        mixer.perform(.playPause)
        try await waitUntil { !self.mixer.playbackBusy }
        let commands = await music.commands
        #expect(commands == [.playPause])
        #expect(mixer.isPlaying)
    }

    @Test func continuousDragSendsIntermediateLevelsAndExactFinalLevel() async throws {
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        // Keep moving the slider faster than Music's update interval.
        for percent in 31...50 {
            mixer.adjust(Double(percent) / 100, for: music.room)
            try await Task.sleep(for: .milliseconds(8))
        }
        let beforeRelease = await music.writes.map(\.volume)
        #expect(Set(beforeRelease).count >= 2)
        #expect(beforeRelease == beforeRelease.sorted())
        mixer.adjust(0.57, for: music.room)
        try await waitUntil { await self.music.writes.last?.volume == 0.57 }
        #expect(mixer.musicHomePod?.volume == 0.57)
        #expect(await music.cancelled.isEmpty)
    }

    private func beginSlowMusicWrite() async throws {
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        await music.holdWrites(true)
        mixer.adjust(0.4, for: music.room)
        try await waitUntil { await self.music.started == [0.4] }
        mixer.adjust(0.5, for: music.room)
        mixer.adjust(0.6, for: music.room)
        #expect(mixer.musicHomePod?.volume == 0.6)
    }

    @Test func slowMusicFinishesCurrentWriteAndKeepsOnlyLatestPendingLevel() async throws {
        try await beginSlowMusicWrite()
        await music.holdWrites(false)
        try await waitUntil { await self.music.writes.last?.volume == 0.6 }
        let applied = await music.writes.map(\.volume)
        #expect(applied == [0.4, 0.6])
        #expect(await music.cancelled.isEmpty)
    }

    @Test func airPodsCancelInFlightMusicWriteAndDiscardPendingLevel() async throws {
        audio.connected = [mac]
        try await beginSlowMusicWrite()
        audio.publish([mac, buds])
        #expect(mixer.paused)
        try await waitUntil { await self.music.cancelled == [0.4] }
        await music.holdWrites(false)
        #expect(await music.writes.isEmpty)
        audio.publish([mac])
        try await waitForScan(expecting: music.room)
        mixer.adjust(0.2, for: music.room)
        try await waitUntil { await self.music.writes.last?.volume == 0.2 }
        let attempts = await music.started
        #expect(attempts == [0.4, 0.2])
    }

    @Test func airPodsCancelPendingMusicWriteEvenAfterQuickDisconnect() async throws {
        audio.connected = [mac]
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        mixer.adjust(0.8, for: music.room)
        #expect(mixer.musicHomePod?.volume == 0.8)
        audio.publish([mac, buds])
        audio.publish([mac])
        #expect(mixer.musicHomePod == nil)
        mixer.adjust(0.9, for: music.room)
        #expect(mixer.scanning, "A stale slider must not cancel the new scan")
        try await waitForScan(expecting: music.room)
        try await Task.sleep(for: .milliseconds(250))
        let cancelled = await music.writes
        #expect(cancelled.isEmpty)
        mixer.adjust(0.1, for: music.room)
        mixer.adjust(0.456, for: music.room)
        let deadline = ContinuousClock.now + .seconds(2)
        while await music.writes.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let applied = await music.writes
        #expect(applied.map(\.id) == [music.room.id])
        #expect(applied.map(\.name) == [music.room.name])
        #expect(applied.map(\.volume) == [0.46])
    }

    @Test func coreAudioTakesOverBeforePendingMusicWrite() async throws {
        audio.connected = [mac]
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        mixer.adjust(0.8, for: music.room)
        // Simulate a route change that has not yet delivered a notification.
        audio.connected = [output(1, music.room.name, kAudioDeviceTransportTypeAirPlay)]
        try await Task.sleep(for: .milliseconds(250))
        let writes = await music.writes
        #expect(writes.isEmpty)
        #expect(mixer.musicHomePod == nil)
        #expect(mixer.systemHomePod?.name == music.room.name)
        audio.publish([mac])
        mixer.tick()
        #expect(mixer.scanning, "Skipped writes must release the scan lock")
        try await waitForScan(expecting: music.room)
    }

    @Test func musicQuittingCancelsPendingWriteAndAllowsRescan() async throws {
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        mixer.adjust(0.8, for: music.room)
        music.running = false
        try await Task.sleep(for: .milliseconds(250))
        let writes = await music.writes
        #expect(writes.isEmpty)
        music.running = true
        mixer.tick()
        #expect(mixer.scanning)
        try await waitForScan(expecting: music.room)
    }

    @Test func availableButUnselectedRoomsAreNeverTargets() async throws {
        let nearby = MusicAirPlay.Device(id: "21", name: "Study", volume: 0.4, selected: false)
        let idle = output(4, "Bedroom HomePod", kAudioDeviceTransportTypeAirPlay)
        let unconfirmed = output(1, nearby.name, kAudioDeviceTransportTypeAirPlay)
        audio.connected = [unconfirmed, idle]
        await music.publish([nearby])
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: nil)
        #expect(mixer.systemHomePod == nil)
        mixer.adjust(0.7, for: idle)
        mixer.adjust(0.7, for: unconfirmed)
        mixer.adjust(0.7, for: nearby)
        try await Task.sleep(for: .milliseconds(250))
        #expect(audio.writes.isEmpty)
        #expect(await music.writes.isEmpty)
    }

    @Test func onlyFirstSelectedMusicRoomIsControllable() async throws {
        let idle = MusicAirPlay.Device(id: "11", name: "Bedroom", volume: 0.25, selected: false)
        let other = MusicAirPlay.Device(id: "10", name: "Kitchen", volume: 0.4, selected: true)
        await music.publish([idle, music.room, other])
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        #expect(mixer.systemHomePod == nil)
        mixer.adjust(0.6, for: other)
        mixer.adjust(0.6, for: idle)
        try await Task.sleep(for: .milliseconds(250))
        #expect(await music.writes.isEmpty)
        await music.publish([other, music.room])
        mixer.tick()
        try await waitForScan(expecting: other)
    }

    @Test func systemAndMusicDuplicateProducesOnlyOneControl() async throws {
        let route = output(1, music.room.name, kAudioDeviceTransportTypeAirPlay)
        audio.connected = [route]
        #expect(mixer.systemHomePod == nil)
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: nil)
        #expect(mixer.systemHomePod == route)
        mixer.adjust(0.4, for: music.room)
        mixer.adjust(0.5, for: route)
        try await Task.sleep(for: .milliseconds(250))
        #expect(await music.writes.isEmpty)
        #expect(audio.writes == [.volume(route.uid, 0.5)])
    }

    @Test func unrelatedAirPlayOutputIsNotAHomePod() async throws {
        let tv = output(1, "Living Room TV", kAudioDeviceTransportTypeAirPlay)
        audio.connected = [tv]
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        #expect(mixer.systemHomePod == nil)
        mixer.adjust(0.5, for: tv)
        mixer.mute(tv)
        #expect(audio.writes.isEmpty)
    }

    @Test func writableSystemHomePodTakesPriorityOverAnotherSelectedRoom() async throws {
        audio.connected = [room]
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: nil)
        #expect(mixer.systemHomePod == room)
    }

    @Test func readOnlyRouteFallsBackToMusic() async throws {
        audio.connected = [output(1, music.room.name, kAudioDeviceTransportTypeAirPlay, writable: false)]
        mixer.show()
        mixer.connectMusic()
        try await waitForScan(expecting: music.room)
        #expect(mixer.systemHomePod == nil)
    }
}
