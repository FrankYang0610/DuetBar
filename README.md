# DuetBar

A native macOS 27 menu bar mixer written in Swift 6.4. The SwiftUI panel uses Liquid Glass controls and a layered Icon Composer app icon. No third-party dependencies or login items.

## Using DuetBar

Open the three-slider menu bar item. The chevron beside the Mac speaker name opens settings, Music connection options and Quit.

- **Mac speakers** use Core Audio. Drag to change volume immediately. Click the speaker icon to toggle mute when supported. Raising the level also unmutes a muted speaker.
- **HomePod** appears only when connected. A writable HomePod selected for system output takes priority. Otherwise DuetBar shows the first available HomePod selected in Music’s AirPlay menu. Nearby rooms and other AirPlay devices stay hidden. A read-only system route is labeled when Music cannot provide a control.
- **Music** provides previous track, play/pause and next track. Using a playback button or choosing Connect Music enables the integration and opens Music if needed. Allow the Automation request so DuetBar can read the player state and control the selected HomePod. To revoke access use System Settings > Privacy & Security > Automation.
- **AirPods** pause volume and playback controls as soon as a matching output appears, even if another device is the default. Disconnecting resumes control. If macOS hides the model of renamed AirPods, mark them once under Treat as AirPods. The device identifier is saved locally.

DuetBar does not change output routes or synchronize playback across speakers. Music requests run on a dedicated actor. Dragging starts a write immediately and sends the latest level up to 30 times per second as Music responds. The final value is retained when you release the slider. AirPlay buffering may add audible latency.

## Build and test

Use Xcode 27.3 with the macOS 27 SDK and Swift 6.4. From the project folder run

    swift test
    ./build.sh
    open build/DuetBar.app

Run the app bundle for Music integration. It carries the Automation usage description. The Swift Testing suite uses simulated devices and does not change volume or playback. The generated bundle and SwiftPM caches are excluded from Git.
