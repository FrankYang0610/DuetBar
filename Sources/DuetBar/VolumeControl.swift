import SwiftUI

struct VolumeControl: View {
    let name: String
    let symbol: String
    let tint: Color
    let detail: String
    let level: Double?
    let writable: Bool
    let muted: Bool
    let mute: (() -> Void)?
    var options: MixerOptions? = nil
    let change: (Double) -> Void

    @State private var dragLevel: Double?
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 13) {
            device
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(name)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1).truncationMode(.middle).help(name)
                            options
                        }
                        Text(muted ? "Muted" : detail)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let value = dragLevel ?? level {
                        Text(value, format: .percent.precision(.fractionLength(0)))
                            .font(.system(size: 19, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: value * 100))
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                }
                if let level {
                    Slider(value: Binding(
                        get: { dragLevel ?? level },
                        set: { value in
                            if dragLevel != nil { dragLevel = value }
                            change(value)
                        }
                    ), in: 0...1) {
                        Text("\(name) volume")
                    } onEditingChanged: { editing in
                        dragLevel = editing ? level : nil
                    }
                    .labelsHidden()
                    .controlSize(.large)
                    .tint(muted ? .gray : tint)
                    .disabled(!writable)
                    .accessibilityValue((dragLevel ?? level).formatted(.percent.precision(.fractionLength(0))))
                }
            }
        }
    }

    @ViewBuilder private var device: some View {
        if let mute {
            Button(action: mute) {
                Image(systemName: muted || hovered ? "speaker.slash.fill" : symbol)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .foregroundStyle(muted ? Color.primary : Color.white)
            .glassEffect(.regular.tint(muted ? nil : tint).interactive(), in: .circle)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: hovered)
            .help(muted ? "Unmute" : "Mute")
            .accessibilityLabel((muted ? "Unmute " : "Mute ") + name)
        } else {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .glassEffect(.regular.tint(tint), in: .circle)
                .accessibilityHidden(true)
        }
    }
}
