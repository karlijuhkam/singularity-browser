import Foundation
@testable import Singularity
import SingularityCore

/// A real `AppState` for tests, on a temporary data folder. Every app test that needs one builds
/// it here and stops it with `shutDown`.
///
/// It can never reach the user's real Trash: `deleteSpace` (also called by an Arc import during
/// the welcome flow) removes the Space's folder inside the temporary folder instead, and refuses
/// any folder outside it.
@MainActor
enum TestAppState {
    /// A short path: the agent socket lives under it, and Unix sockets allow ~100 characters.
    static func makeRoot() -> URL {
        URL(filePath: "/private/tmp/sg-t-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    }

    /// `plugins`: a manager of the test's own (with the repository's Bun), instead of the app
    /// bundle's, which a test run doesn't have.
    /// Apps' Workers run with the repository's Bun and host scripts (a test run has no app
    /// bundle), and their keys live in `keys` (memory), never in the keychain.
    /// `launchedAt`: nil skips "first launch of the day" (a fresh root has no last launch, and every
    /// window would open in the overview); the launch tests pass a date.
    static func make(root: URL, plugins: PluginManager? = nil, keys: AppKeyStore = MemoryAppKeyStore(),
                     launchedAt: Date? = nil) -> AppState {
        let state = AppState(paths: Paths(root: root), discardFolder: removeInside(root), pluginManager: plugins,
                             appRuntime: (repositoryBun, repositoryHostFolder), appKeyStore: keys,
                             hotKeyRegistrar: RecordingHotKeyRegistrar(), launchedAt: launchedAt)
        // Never reach Chrome Web Store from a test.
        state.extensions.automaticUpdates = false
        // The leave machine's 30 s timer (also Today's tick): tests call `threadLeaveTick` and
        // `todayTick` themselves.
        state.leaveTimer?.invalidate()
        state.leaveTimer = nil
        // Never look for (or run) the owner's `hc`: a test that needs one hands in a fake path.
        state.herdrLocator = { nil }
        state.herdrLookup = { _, _ in false }
        return state
    }

    /// The repository's root, found from this file's location.
    nonisolated static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    nonisolated static let repositoryBun = repositoryRoot.appending(path: "Vendor/bun/bun")
    nonisolated static let repositoryHostFolder = repositoryRoot.appending(path: "Resources/plugin-host", directoryHint: .isDirectory)
    nonisolated static var hasBun: Bool { FileManager.default.isExecutableFile(atPath: repositoryBun.path) }

    /// Stops what `AppState.init` started (agent socket, plugin watcher, artifact servers). Pending
    /// saves are written now and no server starts afterwards (`stopAll`), so nothing recreates the
    /// data folder after the test has removed it (the debounced save and a queued server start both
    /// run later on the main actor).
    static func shutDown(_ state: AppState) {
        state.web.answerHeldModals()
        state.flushSaves()
        state.mcp?.stop()
        state.hookSocket?.stop()
        state.plugins.terminateAll()
        // A test that switched herdr-core on (with a fake `hc`) leaves no listener retrying.
        state.herdr.stop()
        state.artifacts.stopAll()
        state.threads.stop()
        state.captureHotKey.stop()
        // The topic checks' scheduled tasks hold the state weakly, but would still wake up later.
        state.topicRefreshCheck?.cancel()
        state.topicRefreshCheck = nil
        state.topicTerminalCheck?.cancel()
        state.topicTerminalCheck = nil
        state.todayCurrentCheck?.cancel()
        state.todayCurrentCheck = nil
    }

    private struct OutsideTheTestFolder: Error, CustomStringConvertible {
        let folder: URL
        var description: String { "refused to remove \(folder.path): not inside the test's folder" }
    }

    /// Removes a folder for good, but only one inside `root`. Compared as written, without
    /// standardizing (Foundation may drop the "/private" of one path and not the other); the
    /// app builds Space folders by appending to `root`, and ".." is refused.
    private static func removeInside(_ root: URL) -> SpaceStore.DiscardFolder {
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return { folder in
            guard folder.path.hasPrefix(prefix), !folder.pathComponents.contains("..") else {
                throw OutsideTheTestFolder(folder: folder)
            }
            try FileManager.default.removeItem(at: folder)
        }
    }
}

private struct TimedOut: Error, CustomStringConvertible {
    let description: String
}

/// Polls `condition` every 20 ms until it holds; throws (failing the test) after `limit`.
@MainActor
func waitUntil(_ what: String, limit: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < deadline else { throw TimedOut(description: "waited \(limit) for \(what)") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Starts a fixture server whose first line on stdout is its port (or ports), and returns that line.
/// This process's ends of the pipe are closed again: kept open, each server would cost the test
/// process two files for the rest of the run, and past 256 open files (launchd's default limit)
/// WebKit can't load pages any more. The servers print nothing after that first line.
func startFixtureServer(_ process: Process) throws -> String {
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    // The server has its own copy of the write end.
    try? pipe.fileHandleForWriting.close()
    var line = ""
    while !line.hasSuffix("\n") {
        let data = pipe.fileHandleForReading.availableData
        if data.isEmpty { break }
        line += String(decoding: data, as: UTF8.self)
    }
    try? pipe.fileHandleForReading.close()
    return line
}
