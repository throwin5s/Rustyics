import Foundation

/// The keys the app keeps its settings under, in the standard defaults, so the
/// settings window, the backdrop and the store all read the same value without
/// passing anything between them.
enum Preference {
    /// *Living backdrop*: whether the glow behind the window breathes. The
    /// palette is fixed either way — this only moves light, never colour.
    static let livingGradient = "livingGradient"

    /// Off everywhere: the window is completely still until it is asked to move.
    /// On the phone that is also the cheapest thing the app can draw.
    static let livingGradientDefault = false

    /// *Snap to beat*: whether a stamp lands on the beat grid.
    static let snapToBeat = "snapToBeat"

    /// *Lead-in*: seconds of audio heard before a loop's first bar when the loop
    /// starts. Zero plays the loop exactly as it was set.
    static let loopLeadIn = "loopLeadIn"
}

/// One-time resets, run once at launch before anything reads a setting.
///
/// A default only applies to a key nobody has stored, so changing
/// `livingGradientDefault` cannot calm an install that already wrote the old
/// value. This is how the window in front of that install stops moving too.
enum PreferenceMigration {
    /// Version 2: the palette stopped turning and the backdrop's motion became
    /// opt-in, so any stored `livingGradient` from before is switched off once.
    private static let version = 2
    private static let key = "preferenceVersion"

    static func run() {
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: key) < version else { return }
        defaults.set(false, forKey: Preference.livingGradient)
        defaults.set(version, forKey: key)
    }
}
