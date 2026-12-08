import WebKit

/// Keeps a favorite's page running while no window shows it, so it can get its socket messages,
/// run its timers and notify.
///
/// WebKit holds back a web view that is in no window: with the default policy its timers and
/// socket messages arrive only every several seconds. `WKPreferences.inactiveSchedulingPolicy`
/// (macOS 14+) says what happens to "a web view [that] is idle and detached from all windows";
/// `.none` lets it "continue running normally". Measured in `FavoriteKeepAliveTests` (the favorites
/// plan's Task 1): with `.none` a windowless page got every socket message (largest gap about
/// 1.1 s) and its 1 s timer fired at least every 2 s; with the default policy, or in an off-screen
/// window that is never key, both stopped for 5 to 9 s at a time. So no parking window is needed.
@MainActor
enum FavoriteKeepAlive {
    /// Called on every favorite's configuration before its web view is made. WebKit copies the
    /// configuration into the web view, so this must happen first (a later change isn't documented
    /// to reach a live view). Each tab has its own configuration and preferences, so ordinary tabs
    /// keep the default policy.
    static func prepare(_ configuration: WKWebViewConfiguration) {
        configuration.preferences.inactiveSchedulingPolicy = .none
    }

    /// Called whenever a favorite's web view leaves a pane. Nothing to do: with the policy above a
    /// web view in no window keeps running.
    static func detached(_ webView: WKWebView) {}
}
