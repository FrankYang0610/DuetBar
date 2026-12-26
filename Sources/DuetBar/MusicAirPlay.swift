import AppKit
import OSAKit

/// Music commands run serially off the UI thread, only after opt-in. A private
/// AppleScript instance keeps the compiled handlers alive throughout a drag.
actor MusicAirPlay {
    struct Device: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let volume: Double
        let selected: Bool
    }

    enum Command: String, Sendable {
        case previous, playPause, next
    }

    struct Snapshot: Sendable {
        let playing: Bool
        let devices: [Device]
    }

    static var isRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music")
            .contains { !$0.isTerminated }
    }

    enum Failure: LocalizedError {
        case closed, denied, unavailable, noChange, invalidResponse, timedOut

        var errorDescription: String? {
            switch self {
            case .closed: return "Open Music to use playback controls and AirPlay."
            case .denied: return "Allow DuetBar to control Music in System Settings → Privacy & Security → Automation."
            case .unavailable: return "This HomePod is no longer selected in Music."
            case .noChange: return "Music did not apply the volume. Check the HomePod in Music’s AirPlay menu."
            case .invalidResponse: return "Couldn’t get a response from Music."
            case .timedOut: return "Music took too long to respond. Try again."
            }
        }
    }

    private var cachedScript: OSAScript?

    func snapshot() async throws -> Snapshot {
        let result = try call("readstate")
        guard let playing = result.atIndex(1)?.booleanValue else { throw Failure.invalidResponse }
        if result.numberOfItems == 1 { return Snapshot(playing: playing, devices: []) }
        guard let id = result.atIndex(2)?.stringValue, !id.isEmpty,
              let name = result.atIndex(3)?.stringValue,
              let level = result.atIndex(4)?.int32Value, (0...100).contains(level)
        else { throw Failure.invalidResponse }
        let speaker = Device(id: id, name: name, volume: Double(level) / 100, selected: true)
        return Snapshot(playing: playing, devices: [speaker])
    }

    func playback(_ command: Command) async throws -> Bool {
        try call("transport", [.init(string: command.rawValue)]).booleanValue
    }

    func setVolume(_ volume: Double, for device: Device) async throws {
        guard device.selected, !device.id.isEmpty, volume.isFinite else { throw Failure.unavailable }
        let level = Int32((min(1, max(0, volume)) * 100).rounded())
        let actual = try call("writelevel", [
            .init(string: device.id), .init(string: device.name), .init(int32: level)
        ]).int32Value
        guard (0...100).contains(actual), abs(actual - level) <= 1 else { throw Failure.noChange }
    }

    private func script() throws -> OSAScript {
        if let cachedScript { return cachedScript }
        guard let language = OSALanguage(forName: "AppleScript"), language.isThreadSafe else {
            throw Failure.invalidResponse
        }
        let instance = OSALanguageInstance(language: language)
        let compiled = OSAScript(source: Self.source, from: nil, languageInstance: instance, using: [])
        guard compiled.compileAndReturnError(nil) else { throw Failure.invalidResponse }
        cachedScript = compiled
        return compiled
    }

    private func call(_ handler: String, _ arguments: [NSAppleEventDescriptor] = []) throws -> NSAppleEventDescriptor {
        try Task.checkCancellation()
        guard Self.isRunning else { throw Failure.closed }
        let script = try script()
        var error: NSDictionary?
        try Task.checkCancellation()
        guard let result = script.executeHandler(withName: handler, arguments: arguments, error: &error) else {
            switch error?[OSAScriptErrorNumber] as? Int {
            case -1743: throw Failure.denied
            case -600, -609: throw Failure.closed
            case -1712: throw Failure.timedOut
            case -1728: throw Failure.unavailable
            default: throw handler == "writelevel" ? Failure.noChange : Failure.invalidResponse
            }
        }
        try Task.checkCancellation()
        return result
    }

    // Use the HomePod kind even for renamed rooms. Each write rechecks the
    // first selected speaker, as Music can reuse IDs after it restarts.
    private static let source = """
    on firstpod()
        tell application "/System/Applications/Music.app"
            set speakers to (get every AirPlay device whose kind is HomePod and available is true and selected is true)
            if speakers is {} then return missing value
            return item 1 of speakers
        end tell
    end firstpod

    on readstate()
        if application "/System/Applications/Music.app" is not running then error number -600
        with timeout of 3 seconds
            set speaker to my firstpod()
            tell application "/System/Applications/Music.app"
                set isPlaying to (player state is playing)
                if speaker is missing value then return {isPlaying}
                return {isPlaying, (id of speaker) as text, name of speaker, sound volume of speaker}
            end tell
        end timeout
    end readstate

    on writelevel(expectedID, expectedName, level)
        if application "/System/Applications/Music.app" is not running then error number -600
        with timeout of 3 seconds
            set speaker to my firstpod()
            if speaker is missing value then error number -1728
            tell application "/System/Applications/Music.app"
                considering case
                    if ((id of speaker) as text) is not expectedID then error number -1728
                    if (name of speaker) is not expectedName then error number -1728
                end considering
                if not (selected of speaker) then error number -1728
                set sound volume of speaker to level
                return sound volume of speaker
            end tell
        end timeout
    end writelevel

    on transport(actionName)
        if application "/System/Applications/Music.app" is not running then error number -600
        with timeout of 3 seconds
            tell application "/System/Applications/Music.app"
                if actionName is "previous" then
                    previous track
                else if actionName is "next" then
                    next track
                else if actionName is "playPause" then
                    playpause
                end if
                return (player state is playing)
            end tell
        end timeout
    end transport
    """
}
