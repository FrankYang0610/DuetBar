import SwiftUI

struct PlaybackControls: View {
    let mixer: Mixer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            skip(.previous, symbol: "backward.fill", label: "Previous track in Music")
            Button {
                mixer.perform(.playPause)
            } label: {
                Image(systemName: mixer.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .accessibilityLabel(mixer.isPlaying ? "Pause Music" : "Play in Music")
            .help(mixer.isPlaying ? "Pause Music" : "Play in Music")
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: mixer.isPlaying)
            .keyboardShortcut(.space, modifiers: [])
            skip(.next, symbol: "forward.fill", label: "Next track in Music")
        }
        .frame(maxWidth: .infinity)
        .disabled(mixer.playbackBusy || mixer.paused)
    }

    private func skip(_ command: MusicAirPlay.Command, symbol: String, label: String) -> some View {
        Button {
            mixer.perform(command)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 25, height: 23)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.regular)
        .accessibilityLabel(label)
        .help(label)
    }
}
