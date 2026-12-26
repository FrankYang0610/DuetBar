import SwiftUI

/// The system owns the menu bar window, its glass background, focus and dismissal.
struct MixerPanel: View {
    let mixer: Mixer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            VStack(alignment: .leading, spacing: 15) {
                if mixer.paused {
                    paused
                } else {
                    controls
                    PlaybackControls(mixer: mixer)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 15)
            .frame(width: 350)
            .fixedSize(horizontal: false, vertical: true)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: mixer.paused)
        .onAppear { mixer.show() }
        .onDisappear { mixer.hide() }
        .task(id: mixer.musicEnabled && !mixer.paused) {
            // Core Audio publishes device changes. Only Music requires polling.
            guard mixer.musicEnabled, !mixer.paused else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(200)) }
                catch { return }
                mixer.tick()
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if let mac = mixer.speakers {
            row(for: mac)
        } else {
            HStack {
                Label("Mac speakers unavailable", systemImage: "speaker.slash")
                    .foregroundStyle(.secondary)
                MixerOptions(mixer: mixer)
            }
        }
        if let homePod = mixer.systemHomePod {
            row(for: homePod)
        } else if let homePod = mixer.musicHomePod {
            VolumeControl(name: homePod.name, symbol: "homepod.fill", tint: .indigo,
                          detail: "HomePod in Music", level: homePod.volume,
                          writable: true, muted: false, mute: nil) {
                mixer.adjust($0, for: homePod)
            }
            .id(homePod.id)
        }
        if let message = mixer.audioError { notice(message) }
        if let message = mixer.musicError { notice(message) }
    }

    private func row(for device: AudioDevice) -> some View {
        let fallbackName = device.isAirPlay ? "HomePod" : "Mac Speakers"
        let kind = device.isAirPlay ? "HomePod via AirPlay" : (device.isDefault ? "System output" : "Built-in speakers")
        return VolumeControl(
            name: device.name.isEmpty ? fallbackName : device.name,
            symbol: device.isAirPlay ? "homepod.fill" : "hifispeaker.2.fill",
            tint: device.isAirPlay ? .indigo : .blue,
            detail: device.canSetVolume ? kind : "Volume unavailable",
            level: device.volume, writable: device.canSetVolume, muted: device.isMuted,
            mute: device.canMute ? { mixer.mute(device) } : nil,
            options: device.isAirPlay ? nil : MixerOptions(mixer: mixer)
        ) { mixer.adjust($0, for: device) }
        .id(device.uid + device.name)
    }

    private var paused: some View {
        HStack(spacing: 13) {
            Image(systemName: "airpods")
                .font(.system(size: 22, weight: .medium))
                .frame(width: 46, height: 46)
                .glassEffect(.regular, in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("AirPods connected").font(.headline)
                    MixerOptions(mixer: mixer)
                }
                Text("Controls resume when you disconnect.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    private func notice(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct MixerOptions: View {
    let mixer: Mixer

    var body: some View {
        Menu {
            Button("Sound Settings…", systemImage: "speaker.wave.2") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            if mixer.musicEnabled {
                if !mixer.musicRunning || mixer.musicError != nil {
                    Button("Reconnect Music", systemImage: "music.note", action: mixer.connectMusic)
                        .disabled(mixer.paused)
                }
                Button("Disconnect Music", systemImage: "link.badge.minus", action: mixer.disconnectMusic)
            } else {
                Button("Connect Music…", systemImage: "music.note", action: mixer.connectMusic)
                    .disabled(mixer.paused)
            }
            if !mixer.otherBluetooth.isEmpty {
                Menu("Treat as AirPods", systemImage: "airpods") {
                    ForEach(mixer.otherBluetooth) { device in
                        Toggle(device.name, isOn: Binding(
                            get: { mixer.isMarked(device) }, set: { _ in mixer.toggleMark(device) }
                        ))
                    }
                }
            }
            Divider()
            Button("Quit DuetBar", systemImage: "power") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Label("DuetBar settings", systemImage: "chevron.down")
                .labelStyle(.iconOnly)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 19, height: 19)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("DuetBar settings")
    }
}
