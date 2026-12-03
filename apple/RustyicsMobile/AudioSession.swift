import AVFoundation

/// The phone's audio session, in one place.
///
/// `.playback` is what keeps a beat going when the screen locks, which is how
/// this app is actually used in a studio: the phone dark, the line big on a
/// stand. The session is only held while something is playing, so another app
/// gets the speakers back the moment Rustyics pauses.
enum AudioSession {
    static func activate() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            // Playback still gets a chance; AVAudioPlayer reports a real
            // failure to the session that asked for it.
        }
        #endif
    }

    static func deactivate() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}
