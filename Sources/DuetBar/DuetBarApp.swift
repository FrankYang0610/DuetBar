import SwiftUI

@main
struct DuetBarApp: App {
    @State private var mixer = Mixer()

    var body: some Scene {
        MenuBarExtra {
            MixerPanel(mixer: mixer)
        } label: {
            Label(mixer.paused ? "DuetBar paused for AirPods" : "DuetBar",
                  systemImage: mixer.paused ? "airpods" : "slider.horizontal.3")
                .labelStyle(.iconOnly)
        }
        .menuBarExtraStyle(.window)
    }
}
