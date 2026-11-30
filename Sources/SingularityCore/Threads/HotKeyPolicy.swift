import Foundation

/// Whether this copy of the app may register the global capture hotkey (spec "Capture" →
/// "The hotkey"). A hotkey is one chord for the whole Mac: two copies (the owner's daily one and a
/// test or development copy) would fight over it, and a test run must never take it at all.
public enum HotKeyPolicy {
    /// - `isBundle`: the app runs from an `.app` bundle with a bundle identifier. A bare binary
    ///   (`swift test`, a debug build run by hand) never registers, whatever the environment says.
    /// - A copy started with `SINGULARITY_HOME` (its own data folder: a test or development copy)
    ///   registers only when `SINGULARITY_REAL_HOTKEY` is exactly "1", which is set by hand only.
    public static func mayRegister(environment: [String: String], isBundle: Bool) -> Bool {
        guard isBundle else { return false }
        if environment["SINGULARITY_HOME"] != nil {
            return environment["SINGULARITY_REAL_HOTKEY"] == "1"
        }
        return true
    }
}
