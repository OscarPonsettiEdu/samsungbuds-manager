import Foundation

/// System-wide play and pause for whichever app is Now Playing, such as Spotify,
/// Music or a browser tab. macOS has no public API for this, so it uses the
/// private MediaRemote framework and does nothing if Apple removes it.
enum MediaPlayback {
    private typealias SendCommand = @convention(c) (Int32, CFDictionary?) -> Bool
    private static let sendCommand: SendCommand? = {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let library = dlopen(path, RTLD_NOW),
              let symbol = dlsym(library, "MRMediaRemoteSendCommand") else { return nil }
        return unsafeBitCast(symbol, to: SendCommand.self)
    }()

    @discardableResult
    static func send(_ command: MicPausePolicy.Command) -> Bool {
        sendCommand?(command == .play ? 0 : 1, nil) ?? false
    }

    /// Playback state is only readable by Apple's own binaries, hence osascript.
    /// The result holds an app identifier and a flag, never titles or artists.
    static func current() async -> MicPausePolicy.Playback? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-l", "JavaScript", "-e", script]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { _ in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: parse(String(decoding: data, as: UTF8.self)))
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(returning: nil)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { process.terminate() }
            }
        }
    }

    private static func parse(_ text: String) -> MicPausePolicy.Playback? {
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|")
        guard fields.count == 2, fields[0] == "playing" || fields[0] == "paused" else { return nil }
        return .init(app: String(fields[1]), playing: fields[0] == "playing")
    }

    private static let script = """
    function run() {
      ObjC.import('Foundation');
      $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework').load;
      const request = $.NSClassFromString('MRNowPlayingRequest');
      const path = request.localNowPlayingPlayerPath;
      if (path.isNil() || path.client.isNil()) return 'paused|none';
      const client = path.client;
      const id = ObjC.unwrap(client.bundleIdentifier) || 'unknown';
      return (request.localIsPlaying ? 'playing' : 'paused') + '|' + id + '#' + client.processIdentifier;
    }
    """
}
