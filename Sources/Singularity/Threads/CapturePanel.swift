import AppKit
import Observation
import SingularityCore
import SwiftUI

/// The capture field (spec "Capture" → "The field"): a small floating panel that the global hotkey
/// opens over whatever app is in front. One line, the place it will attach to, and four keys:
/// Return saves, ⌘Return saves and opens the overview, Tab toggles the place, Esc closes and keeps
/// the text as a draft for 10 minutes (in memory only).
///
/// Why an `NSPanel` with `.nonactivatingPanel`: such a panel can become the key window (take the
/// keyboard) *without* activating Singularity. The owner's app stays the active app, and when the
/// panel goes away the keyboard is back where it was. A normal window would bring Singularity
/// forward with all its windows.
///
/// The panel has no buttons: it never answers anything, and Return is only ever its own Save.
@MainActor
@Observable
final class CapturePanelController {
    static let width: CGFloat = 560
    static let height: CGFloat = 112
    /// How long a draft (Esc) is kept.
    static let draftLifetime: TimeInterval = 600
    /// How long the "will move when it's back" note stays before the panel closes by itself.
    static let defaultPendingCloseDelay: Duration = .milliseconds(1500)

    /// The line as typed (always one line, at most `CaptureRules.lineLimit` characters).
    private(set) var text = ""
    /// Where Singularity was when the hotkey fired (nil when another app was in front).
    private(set) var place: CapturePlace?
    /// Tab's switch: the line goes to `place` (true) or to no place.
    private(set) var usesPlace = true
    /// A note under the place line (a capture that waits in the pending folder).
    private(set) var note: String?
    /// What went wrong (nothing could be written); the line stays in the field.
    private(set) var error: String?
    private(set) var isShown = false
    /// Bumped at every show, so the field takes the focus again.
    private(set) var showCount = 0

    /// What the line under the field says.
    var placeLine: String {
        guard usesPlace, let place else { return "→ no place" }
        if let folder = place.folderName { return "→ \(place.spaceName) › \(folder)" }
        return "→ \(place.spaceName)"
    }

    @ObservationIgnored weak var state: AppState?
    /// Tests: the panel is put far off screen and never becomes key.
    @ObservationIgnored var staysOffScreen = false
    /// The clock (draft expiry; tests move it).
    @ObservationIgnored var now: () -> Date = Date.init
    /// How long a pending note shows before the panel closes (tests shorten it).
    @ObservationIgnored var pendingCloseDelay: Duration = CapturePanelController.defaultPendingCloseDelay
    /// Brings Singularity forward (⌘Return). Tests replace it: a test never activates the app.
    @ObservationIgnored var activateApp: () -> Void = { NSApplication.shared.activate() }
    /// Whether Singularity is the active app (read when the hotkey fires). Tests replace it.
    @ObservationIgnored var appIsActive: () -> Bool = { NSApplication.shared.isActive }
    /// Runs after every close, when the panel is off screen (tests watch it).
    @ObservationIgnored var onClose: () -> Void = {}

    @ObservationIgnored private var panel: CaptureWindow?
    /// The panel's window (tests deliver key events to it).
    var window: CaptureWindow? { panel }
    @ObservationIgnored private var draft: (text: String, at: Date)?
    @ObservationIgnored private var pendingClose: Task<Void, Never>?
    /// The window that had the keyboard when the panel opened over Singularity itself.
    @ObservationIgnored private weak var previousKey: NSWindow?
    /// The panel's "resigned key" observation (see `makePanel`).
    @ObservationIgnored private var resignObserver: NSObjectProtocol?

    // MARK: Opening

    /// The hotkey was pressed: is Singularity in front, and where? Then show.
    func hotKeyPressed() {
        show(wasActive: appIsActive())
    }

    /// Shows the panel. `wasActive`: Singularity was the active app when the hotkey fired, so the
    /// line gets the front window's Space and the selected tab's folder as its place.
    /// Pressed again while open, it only takes the keyboard again (text and place stay).
    func show(wasActive: Bool) {
        if isShown {
            if !staysOffScreen { panel?.makeKeyAndOrderFront(nil) }
            return
        }
        place = wasActive ? state?.capturePlace() : nil
        usesPlace = place != nil
        if let draft, now().timeIntervalSince(draft.at) < Self.draftLifetime {
            text = draft.text
        } else {
            text = ""
        }
        draft = nil
        note = nil
        error = nil
        showCount += 1
        previousKey = wasActive ? NSApplication.shared.keyWindow : nil

        let panel = self.panel ?? makePanel()
        self.panel = panel
        // A fresh SwiftUI view each time: its field takes the focus when it appears.
        // Decided at every show, so a test flag set after the first show still holds.
        panel.allowsKey = !staysOffScreen
        panel.contentView = Self.contentView(for: self)
        panel.setFrame(frame(), display: false)
        isShown = true
        if staysOffScreen {
            panel.orderFront(nil)
        } else {
            // Key without activating Singularity (the panel is `.nonactivatingPanel`).
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: What the keys do

    /// The field's text changed (typing or pasting): newlines become spaces, cut at the limit.
    func setText(_ newText: String) {
        // Saved and waiting to close (pending note): the line is no longer the owner's to change.
        guard pendingClose == nil else { return }
        let line = Self.oneLine(newText)
        if line != text { text = line }
        error = nil
    }

    /// Tab: between the place and no place. With no place to offer, nothing changes.
    func togglePlace() {
        guard isShown, place != nil, pendingClose == nil else { return }
        usesPlace.toggle()
    }

    /// Return (and ⌘Return with `openingOverview`): the line is written before the panel closes.
    /// - Saved: the panel closes (⌘Return then brings Singularity forward on the overview).
    /// - Empty after cleaning: nothing is saved; the panel closes (no draft: there is nothing to keep).
    /// - Pending (the threads folder can't be written): saved in Singularity's own folder; the
    ///   panel says so for `pendingCloseDelay`, then closes by itself.
    /// - Failed (neither folder could be written): the panel stays open with the line and an error.
    func save(openingOverview: Bool = false) {
        guard isShown, pendingClose == nil else { return }
        guard let state else {
            error = "Couldn't save the line: Singularity isn't ready. It's still here."
            return
        }
        let outcome = state.threads.capture(line: text, place: usesPlace ? place : nil)
        switch outcome {
        case .saved(let path):
            draft = nil
            close()
            if openingOverview { openOverview(focus: path) }
        case .nothing:
            draft = nil
            close()
        case .pending:
            draft = nil
            note = "Saved to Singularity; will move to \(Self.pendingTargetName(state.threads)) when it's back"
            let delay = pendingCloseDelay
            pendingClose = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                self.pendingClose = nil
                self.close()
                if openingOverview { self.openOverview(focus: nil) }
            }
        case .failed:
            error = "Couldn't save the line anywhere. It's still here: try again, or copy it."
        }
    }

    /// Esc: closes without saving; the text waits as a draft for 10 minutes.
    func cancel() {
        guard isShown else { return }
        if pendingClose != nil { return }  // already saved; it closes by itself
        draft = CaptureRules.clean(text) == nil ? nil : (text, now())
        close()
    }

    /// The panel lost the keyboard (the owner clicked into another app or window): it goes away
    /// as Esc would, and the line waits as a draft for 10 minutes, so nothing is lost. The
    /// keyboard is not handed back to the window that had it before: the owner just chose where
    /// it goes. Not while a saved line waits to close (pending note): it closes by itself.
    func panelResignedKey() {
        guard isShown, pendingClose == nil else { return }
        draft = CaptureRules.clean(text) == nil ? nil : (text, now())
        close(restoringKey: false)
    }

    /// Where a pending capture will go: the threads folder, or during a folder change the folder
    /// being changed to (the next center moves the pending captures in); "the threads folder"
    /// when that isn't known.
    static func pendingTargetName(_ center: ThreadCenter) -> String {
        let target = center.isRetired ? center.retiredTarget : center.folder
        guard let target else { return "the threads folder" }
        return (target.path as NSString).abbreviatingWithTildeInPath
    }

    private func openOverview(focus path: String?) {
        activateApp()
        state?.showOverview(focus: path)
    }

    private func close(restoringKey: Bool = true) {
        pendingClose?.cancel()
        pendingClose = nil
        guard isShown else { return }
        isShown = false
        // Off screen, never `close()`: closing a window can end the app when it is the last one.
        panel?.orderOut(nil)
        panel?.contentView = nil
        // Opened over Singularity itself: the keyboard goes back to the window that had it.
        if restoringKey, !staysOffScreen, let previousKey, previousKey.isVisible { previousKey.makeKey() }
        previousKey = nil
        onClose()
    }

    /// A key reached the panel. Returns true when it was ours (and goes nowhere else).
    fileprivate func handleKey(_ event: NSEvent, fieldIsComposing: Bool) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        switch event.keyCode {
        case 36, 76:  // Return, keypad Enter
            // An input method composing text (Japanese, Chinese…) takes Return to confirm it.
            if fieldIsComposing { return false }
            save(openingOverview: command)
            return true
        case 53:  // Esc
            if fieldIsComposing { return false }
            cancel()
            return true
        case 48:  // Tab (also with Shift)
            if fieldIsComposing { return false }
            togglePlace()
            return true
        default:
            return false
        }
    }

    // MARK: The window

    /// One line: CR LF, LF and CR become a space; at most `CaptureRules.lineLimit` characters.
    static func oneLine(_ text: String) -> String {
        let line = text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return line.count > CaptureRules.lineLimit ? String(line.prefix(CaptureRules.lineLimit)) : line
    }

    private func makePanel() -> CaptureWindow {
        let panel = CaptureWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.height),
                                  styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        // Singularity is usually *not* the active app here: the panel must not hide with it.
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Above other apps' ordinary windows, on every desktop and over a full-screen app.
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .utilityWindow
        panel.onKey = { [weak self] event, composing in self?.handleKey(event, fieldIsComposing: composing) ?? false }
        // The panel floats over every app on every desktop and doesn't hide with Singularity, so
        // when the owner clicks elsewhere it would stay up (and Esc would no longer reach it).
        // AppKit posts this notification on the main thread when the panel stops being the key
        // window; the panel then closes as with Esc. A test panel never becomes key, so it is
        // ignored there (tests call `panelResignedKey()` directly).
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.staysOffScreen else { return }
                self.panelResignedKey()
            }
        }
        return panel
    }

    private static func contentView(for controller: CapturePanelController) -> NSView {
        // The same translucent material as Spotlight and menus, light and dark.
        let background = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        let hosting = NSHostingView(rootView: CapturePanelView(controller: controller))
        // The panel's size is ours, not the SwiftUI content's.
        hosting.sizingOptions = []
        hosting.frame = background.bounds
        hosting.autoresizingMask = [.width, .height]
        background.addSubview(hosting)
        return background
    }

    /// Centred across the screen with the mouse pointer, its middle a quarter of the way down
    /// (in the upper third). Tests: far off screen.
    private func frame() -> NSRect {
        let size = NSSize(width: Self.width, height: Self.height)
        if staysOffScreen { return NSRect(origin: NSPoint(x: -5000, y: -5000), size: size) }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return NSRect(origin: .zero, size: size) }
        let middleY = area.maxY - area.height / 4
        return NSRect(x: (area.midX - size.width / 2).rounded(), y: (middleY - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }
}

/// The panel window. Borderless windows can't become key by default; this one can (except in
/// tests). Return, Esc and Tab are caught in `sendEvent`, before the field; ⌘-keys are caught in
/// `performKeyEquivalent` (and again in `sendEvent`), so they never reach Singularity's menu
/// (⌘W would close a tab in the browser window behind).
final class CaptureWindow: NSPanel {
    var allowsKey = true
    /// (event, the field is composing text with an input method) → handled.
    var onKey: (NSEvent, Bool) -> Bool = { _, _ in false }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { return super.sendEvent(event) }
        let composing = isComposing
        if onKey(event, composing) { return }
        if !composing, handleCommandKey(event) { return }
        super.sendEvent(event)
    }

    /// AppKit offers ⌘-keys here (and then to the main menu) *before* `sendEvent`'s key-down
    /// reaches the field. The panel never becomes main, so the browser window stays main and the
    /// menu's ⌘W, ⌘Q, ⌘T, ⌘K would act on it while the owner types here: every ⌘-key stops here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        // ⌘Return saves and opens the overview, as in `sendEvent`. (Plain keys are left to `sendEvent`.)
        let command = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        if command, onKey(event, isComposing) { return true }
        if handleCommandKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// The field editor is composing text with an input method (Japanese, Chinese…).
    private var isComposing: Bool { (firstResponder as? NSTextView)?.hasMarkedText() ?? false }

    /// A ⌘-key: the editing chords go straight to the field, every other one is dropped. Returns
    /// false only for keys without ⌘.
    func handleCommandKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) else { return false }
        if let action = Self.editingAction(event), let editor = firstResponder as? NSTextView {
            _ = editor.tryToPerform(Selector(action), with: nil)
        }
        return true
    }

    /// The field's own action for an editing chord (⌘A, ⌘C, ⌘X, ⌘V, ⌘Z, ⇧⌘Z); nil for any other key.
    static func editingAction(_ event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), !flags.contains(.control), !flags.contains(.option) else { return nil }
        let shift = flags.contains(.shift)
        switch event.charactersIgnoringModifiers?.lowercased() ?? "" {
        case "a" where !shift: return "selectAll:"
        case "c" where !shift: return "copy:"
        case "x" where !shift: return "cut:"
        case "v" where !shift: return "paste:"
        case "z": return shift ? "redo:" : "undo:"
        default: return nil
        }
    }

    override func cancelOperation(_ sender: Any?) {
        // Esc is handled in `sendEvent`; nothing else may close the panel this way.
    }
}

/// The field, the place line, and a note or error line. No buttons.
private struct CapturePanelView: View {
    let controller: CapturePanelController
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Capture a thread", text: Binding(get: { controller.text }, set: { controller.setText($0) }))
                .textFieldStyle(.plain)
                .font(.system(size: 20))
                .lineLimit(1)
                .focused($focused)
            Text(verbatim: controller.placeLine)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let note = controller.note {
                Text(verbatim: note).font(.callout).lineLimit(1).truncationMode(.middle)
            }
            if let error = controller.error {
                Text(verbatim: error).font(.callout).foregroundStyle(.red).lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { focused = true }
        .onChange(of: controller.showCount) { focused = true }
    }
}
