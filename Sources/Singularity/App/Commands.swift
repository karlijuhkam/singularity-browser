import SwiftUI

/// The menu bar. Keyboard shortcuts are attached to menu items, which is the standard
/// macOS way: they work wherever focus is, and they are discoverable in the menus.
///
/// While the welcome flow covers the window (`state.welcomeCoversWindow`), every command that
/// acts on the hidden tab, page or sidebar is off, and Close Tab (⌘W) closes the flow instead
/// (unless a sheet is open over it: `AppState.closeTabCommand`).
/// Commands that leave the flow on purpose and go somewhere (New Tab, New Terminal, the palette,
/// Open Location, picking a Space, New Space) keep working: they close the flow themselves.
///
/// While a little window has the keyboard (`state.little.frontWindow`), the page commands act on its
/// page, ⌘W closes it and ⌘O opens it in the chosen Space; commands for the main window's tab,
/// sidebar or layout are off. Commands that go somewhere in the main window bring it forward.
/// A private window in front (`state.privateWindows.frontWindow`) is treated the same way, except
/// that ⌘L puts the cursor in its address field and ⌘O stays Open File….
struct SingularityCommands: Commands {
    let state: AppState

    var body: some Commands {
        // Under "About Singularity": Check for Updates… (off while Sparkle is busy, and in copies that
        // don't update themselves) and Welcome to Singularity… (the welcome flow again).
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { state.updates.checkNow() }
                .disabled(!state.updates.canCheck)
            Button("Welcome to Singularity…") { inMainWindow { state.showWelcome() } }
        }

        // Replaces SwiftUI's File → New Window with ours (a window on the front window's Space).
        CommandGroup(replacing: .newItem) {
            Button("New Window") { state.newWindow() }
                .keyboardShortcut("n")
            Button("New Tab") { inMainWindow { state.openHome() } }
                .keyboardShortcut("t")
            Button("New Terminal") { inMainWindow { state.leaveOverview(); state.openTerminal() } }
                .keyboardShortcut("t", modifiers: [.command, .option])
            // Shows the project picker even inside a folder that has a project. In a Space
            // without projects there is nothing to pick, and it opens a terminal like New Terminal.
            Button("New Terminal in…") { inMainWindow { state.leaveOverview(); state.openTerminalChoosingProject() } }
                .keyboardShortcut("t", modifiers: [.command, .option, .shift])
            Button("New Note") { inMainWindow { state.leaveOverview(); state.newNote() } }
                .keyboardShortcut("n", modifiers: [.command, .control])
            // The day's journal note (notes/Journal/<date>.md), made when it isn't there yet.
            Button("Today's Note") { inMainWindow { state.leaveOverview(); state.openTodayNote() } }
                .keyboardShortcut("n", modifiers: [.command, .option])
            // An untitled topic, shown where the owner is (classic topic view or focus), the keyboard
            // in its chat box (needs the Space's Topics).
            // ⇧⌥⌘N: the spec's ⌥⌘N is Today's Note.
            Button("New Chat") { inMainWindow { state.leaveOverview(); state.newChat(in: nil) } }
                .keyboardShortcut("n", modifiers: [.command, .option, .shift])
                .disabled(covered || littleInFront || !state.newChatAvailable(in: nil))
            // From anywhere: also over a little window or the welcome flow.
            Button("New Private Window") { state.openPrivateWindow() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Command Palette") { inMainWindow { state.showPalette(.newTab) } }
                .keyboardShortcut("k")
            // Changes the main window's selected tab, so it is off while a little window is in front.
            // With no tab selected (an empty Space) it opens the home, as New Tab does.
            Button("Open Location…") {
                if let front = state.privateWindows.frontWindow {
                    front.chrome?.focusAddress()
                } else if state.selectedTab == nil { state.openHome() } else { state.showPalette(.navigateCurrent) }
            }
                .keyboardShortcut("l")
                .disabled(state.little.frontWindow != nil)
            // The selected web tab's address (the address row's copy button does the same).
            Button("Copy Link") { state.copySelectedAddress() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(covered || littleInFront || state.selectedAddress == nil)
            // One shortcut, two meanings. A little window in front: its page becomes a tab of the
            // Space chosen in its title bar. Otherwise: open Markdown files from the disk as notes.
            Button(state.little.frontWindow != nil ? openInSpaceTitle : "Open File…") {
                if let key = state.little.frontWindow { state.little.openInSpace(key) } else { inMainWindow { state.openMarkdownFilePanel() } }
            }
            .keyboardShortcut("o")
            Divider()
            // Adds a folder to the hidden sidebar, so it waits until the flow is closed.
            Button("New Folder…") { state.promptNewFolder() }
                .disabled(covered || littleInFront)
            Button("New Space…") { inMainWindow { state.showSpaceEditor(spaceID: nil) } }
            Divider()
            // The flow's step 1 offers the same import; it stays open for it.
            Button("Import from Arc…") { inMainWindow { state.isImportingFromArc = true } }
        }

        // Replaces File → Close (which would close the whole window) with Close Tab.
        CommandGroup(replacing: .saveItem) {
            Button(littleInFront ? "Close Window" : "Close Tab") {
                // ⌘W on a little window closes that window. On the welcome flow it closes the
                // flow, never the tab hidden behind it, and nothing while a sheet is open over it.
                state.closeTabCommand()
            }
            .keyboardShortcut("w")
            .disabled(littleInFront ? false : (covered ? state.welcomeSheetIsOpen
                : state.selectedTab == nil && !state.commandWClosesWindow))
            // A window with its sidebar hidden has no close button: this is how it is closed.
            Button("Close Window") { state.closeWindowCommand() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(!littleInFront && state.mainWindow == nil)
        }

        // Edit → Find. Web pages only; WKWebView has no find bar, so the tab draws its own (FindBar).
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find…") { selectedController?.showFindBar() }
                .keyboardShortcut("f")
                .disabled(selectedController == nil)
            Button("Find Next") { selectedController?.find() }
                .keyboardShortcut("g")
                .disabled(selectedController?.findText.isEmpty != false)
            Button("Find Previous") { selectedController?.find(backwards: true) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(selectedController?.findText.isEmpty != false)
        }

        CommandGroup(replacing: .printItem) {
            Button("Print…") { selectedController?.printPage() }
                .keyboardShortcut("p")
                .disabled(selectedController == nil)
        }

        // Threads (spec 2026-11-30, "Keyboard"). The overview's own keys (X, N, W, …) are plain
        // letters handled by its list only: as menu shortcuts they would fire in terminals and
        // text fields too, so these items have none. Close Thread (⌃⌘⌫) also works outside the
        // overview, on the thread the owner is in.
        CommandMenu("Thread") {
            let inOverview = state.showsOverview(in: nil) && !littleInFront && !covered
            let overview = state.overview
            Button("Go to Thread") { overview.press(.go) }
                .disabled(!inOverview)
            Button("Close Thread") {
                if inOverview { overview.press(.close) } else { state.closeThreadInFront() }
            }
                .keyboardShortcut(.delete, modifiers: [.control, .command])
                .disabled(littleInFront || covered || (!inOverview && state.threadToClose() == nil))
            Divider()
            Button("Next Step…") { overview.press(.next) }
                .disabled(!inOverview)
            Button("Waiting On…") { overview.press(.waitingOn) }
                .disabled(!inOverview)
            Button("Mine") { overview.press(.mine) }
                .disabled(!inOverview)
            Button("Not Now") { overview.press(.snooze) }
                .disabled(!inOverview)
            Button("Open as Note") { overview.press(.openNote) }
                .disabled(!inOverview)
            Divider()
            Button(overview.detailShown ? "Hide Details" : "Show Details") { overview.press(.detail) }
                .disabled(!inOverview)
            Button("Filter…") { overview.press(.filter) }
                .disabled(!inOverview)
        }

        // Spaces: ⌘1…⌘8 pick that Space, ⌘9 the last one (as tabs do in other browsers).
        CommandMenu("Spaces") {
            ForEach(Array(state.spaces.enumerated()), id: \.element.id) { index, space in
                if let key = Self.spaceShortcut(index: index, count: state.spaces.count) {
                    Button(space.name) { inMainWindow { state.userSelectSpace(space.id) } }
                        .keyboardShortcut(key)
                } else {
                    Button(space.name) { inMainWindow { state.userSelectSpace(space.id) } }
                }
            }
            Divider()
            // Topic mode: back and forward through the topics visited, and up and down the sidebar.
            // (⌘[ and ⌘] stay the page's Back and Forward.)
            Button("Previous Topic") { state.topicBack(in: nil) }
                .keyboardShortcut("[", modifiers: [.control, .command])
                .disabled(topicOff || !state.canTopicBack(in: nil))
            Button("Next Topic") { state.topicForward(in: nil) }
                .keyboardShortcut("]", modifiers: [.control, .command])
                .disabled(topicOff || !state.canTopicForward(in: nil))
            Button("Topic Above") { state.selectAdjacentTopic(-1, in: nil) }
                .keyboardShortcut(.upArrow, modifiers: [.control, .command])
                .disabled(topicOff || !state.canSelectAdjacentTopic(-1, in: nil))
            Button("Topic Below") { state.selectAdjacentTopic(1, in: nil) }
                .keyboardShortcut(.downArrow, modifiers: [.control, .command])
                .disabled(topicOff || !state.canSelectAdjacentTopic(1, in: nil))
            Divider()
            Button("Next Tab") { state.selectAdjacentTab(1) }
                .keyboardShortcut(.tab, modifiers: [.control])
                .disabled(covered || littleInFront)
            Button("Previous Tab") { state.selectAdjacentTab(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(covered || littleInFront)
        }

        CommandGroup(before: .toolbar) {
            // Opened by the owner, so the panel takes the keyboard (Tab moves through its buttons).
            Button("Show Inbox") { state.inbox.showPanel(takingFocus: true) }
                .keyboardShortcut("i", modifiers: [.control, .command])
            // The threads across all Spaces, in place of this window's tab list and page.
            Button(state.showsOverview(in: nil) ? "Hide Overview" : "Show Overview") {
                inMainWindow { state.closeWelcome(); state.toggleOverview() }
            }
                .keyboardShortcut("o", modifiers: [.control, .command])
            // Hidden, the sidebar slides out while the pointer is at the window's left edge.
            Button(state.settings.sidebarHidden ? "Show Sidebar" : "Hide Sidebar") { state.toggleSidebar() }
                .keyboardShortcut("s")
                .disabled(covered || littleInFront)
            // A plugin's page in the right-hand panel (or its tab, when the page is a tab).
            // With none installed, "Show Assistant" opens Settings → Plugins, which offers it.
            Button(state.pluginPanelCommandTitle) { inMainWindow { state.togglePluginPanel() } }
                .keyboardShortcut("j", modifiers: [.control, .command])
                .disabled(!state.pluginPanelCommandEnabled)
            // Focus on the topic classic shows (else the selected tab's folder's, else the window's last), or
            // back to classic. Needs the Space's Topics switch.
            Button(state.windowModeToggleTitle(in: nil)) { inMainWindow { state.closeWelcome(); state.toggleWindowMode(in: nil) } }
                .keyboardShortcut("t", modifiers: [.control, .command])
                .disabled(covered || littleInFront || !state.windowModeToggleEnabled(in: nil))
            Divider()
            Button("Split with Previous Tab") { state.splitWithPrevious() }
                .keyboardShortcut("\\")
                .disabled(covered || littleInFront || state.selectedTab == nil)
            Button("Remove from Split") { if let id = state.selectedTab?.id { state.removeFromSplit(id) } }
                .keyboardShortcut("\\", modifiers: [.command, .shift])
                .disabled(!isInSplit)
            Menu("Focus Pane") {
                Button("Left") { state.moveFocus(.left) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Right") { state.moveFocus(.right) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Up") { state.moveFocus(.up) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Down") { state.moveFocus(.down) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            }
            .disabled(!isInSplit)
            Divider()
            Button("Reload Page") { selectedController?.reload() }
                .keyboardShortcut("r")
                .disabled(selectedController == nil)
            Button("Back") { selectedController?.goBack() }
                .keyboardShortcut("[")
                .disabled(selectedController?.canGoBack != true)
            Button("Forward") { selectedController?.goForward() }
                .keyboardShortcut("]")
                .disabled(selectedController?.canGoForward != true)
            Divider()
            Button("Zoom In") { selectedController?.zoom(larger: true) }
                .keyboardShortcut("+")
                .disabled(selectedController == nil)
            Button("Zoom Out") { selectedController?.zoom(larger: false) }
                .keyboardShortcut("-")
                .disabled(selectedController == nil)
            Button("Actual Size") { selectedController?.resetZoom() }
                .keyboardShortcut("0")
                .disabled(selectedController == nil)
            Divider()
        }
    }

    /// ⌘1…⌘8 for the first eight Spaces, ⌘9 for the last one.
    private static func spaceShortcut(index: Int, count: Int) -> KeyEquivalent? {
        if index == count - 1 { return "9" }
        guard index < 8 else { return nil }
        return KeyEquivalent(Character(String(index + 1)))
    }

    /// The welcome flow hides the sidebar and the tab (see the type's comment).
    private var covered: Bool { state.welcomeCoversWindow }

    /// A little or private window is the app's main window (see the type's comment).
    private var littleInFront: Bool { state.little.frontWindow != nil || state.privateWindows.frontWindow != nil }

    private var openInSpaceTitle: String {
        guard let key = state.little.frontWindow,
              let space = state.space(key.chosenSpaceID) ?? state.space(key.homeSpaceID) else { return "Open in Space" }
        return "Open in \(space.name)"
    }

    /// For commands that go somewhere in the browser window: brings it forward first when a
    /// little window is in front (which stays open behind it).
    private func inMainWindow(_ action: () -> Void) {
        if littleInFront { state.showMainWindow() }
        action()
    }

    private var isInSplit: Bool {
        guard !covered, !littleInFront, let space = state.selectedSpace, let id = space.selectedTabID else { return false }
        return space.splitGroup(containing: id) != nil
    }

    /// The page in front: a little window's when one has the keyboard, else the selected tab's
    /// (nil while the welcome flow hides it). Every page command (Find, Print, Reload, Back,
    /// Forward, Zoom) goes through this.
    /// In topic mode with the stage closed no page is in front, though the stage tab is still selected.
    private var selectedController: WebTabController? {
        littleInFront || state.pageCommandsAvailable(in: nil) ? state.frontController : nil
    }

    /// The topic commands are off outside topic mode, under the welcome flow and in little or private windows.
    private var topicOff: Bool { covered || littleInFront || !state.topicCommandsAvailable(in: nil) }
}
