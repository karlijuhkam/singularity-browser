import AppKit
// The only file that imports Carbon: `RegisterEventHotKey` is the one way for an unsandboxed app
// to get a global shortcut without the Accessibility permission (an `NSEvent` global monitor
// needs it, and can't swallow the key). Carbon's event API is old but still in the SDK (checked
// in MacOSX27.2.sdk's HIToolbox headers, CarbonEvents.h and CarbonEventsCore.h).
import Carbon
import Observation
import SingularityCore

/// Registers one global shortcut and calls back when it is pressed. A protocol so tests never
/// register a real one (`RecordingHotKeyRegistrar`).
@MainActor
protocol HotKeyRegistrar: AnyObject {
    /// Registers `chord` (replacing any chord registered before) and returns nil, or a sentence
    /// saying why it couldn't be registered. `onPress` runs on the main actor at each press.
    func register(_ chord: KeyChord, onPress: @escaping @MainActor () -> Void) -> String?
    /// Takes the chord off again (nothing happens when none is registered).
    func unregister()
}

/// The capture hotkey as the settings say (spec "Capture" → "The hotkey"): registered while the
/// setting names a chord and this copy may register one (`HotKeyPolicy`), re-registered when the
/// setting changes, unregistered at quit.
@MainActor
@Observable
final class CaptureHotKey {
    /// Why the chord in the settings isn't registered (another holder, a chord that can't be one),
    /// for Settings to show; nil when it is registered, or off.
    private(set) var problem: String?
    /// The chord registered now; nil when none is.
    private(set) var registered: KeyChord?
    /// What a press does (AppState shows the capture panel).
    @ObservationIgnored var onPress: @MainActor () -> Void = {}
    /// nil when this copy may not register a hotkey at all (a bare binary, a test copy).
    @ObservationIgnored let registrar: HotKeyRegistrar?

    /// This copy has a hotkey at all (false for a bare binary or a copy with `SINGULARITY_HOME`).
    var isAvailable: Bool { registrar != nil }

    init(registrar: HotKeyRegistrar?) {
        self.registrar = registrar
    }

    /// The registrar this copy uses: Carbon's when `HotKeyPolicy` allows it, else none.
    static func defaultRegistrar() -> HotKeyRegistrar? {
        let bundle = Bundle.main
        let isBundle = bundle.bundleURL.pathExtension == "app" && bundle.bundleIdentifier != nil
        guard HotKeyPolicy.mayRegister(environment: ProcessInfo.processInfo.environment, isBundle: isBundle) else {
            return nil
        }
        return CarbonHotKeyRegistrar()
    }

    /// Registers the chord the setting names (`AppSettings.captureHotKey`). nil or empty = off.
    /// Text that can't be a chord is a problem, not "off": the owner asked for a shortcut.
    func apply(_ setting: String?) {
        let text = setting?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let registrar else {
            registered = nil
            problem = nil
            return
        }
        guard !text.isEmpty else {
            registrar.unregister()
            registered = nil
            problem = nil
            return
        }
        guard let chord = KeyChord.hotKey(text) else {
            registrar.unregister()
            registered = nil
            problem = "“\(text)” can't be used as a shortcut."
            return
        }
        if chord == registered, problem == nil { return }
        if let failure = registrar.register(chord, onPress: { [weak self] in self?.onPress() }) {
            registered = nil
            problem = failure
        } else {
            registered = chord
            problem = nil
        }
    }

    /// Unregisters (quitting).
    func stop() {
        registrar?.unregister()
        registered = nil
    }
}

/// The real one, with Carbon. Signatures as declared in the SDK (MacOSX27.2.sdk, HIToolbox):
/// - `RegisterEventHotKey(UInt32 inHotKeyCode, UInt32 inHotKeyModifiers, EventHotKeyID inHotKeyID,
///   EventTargetRef inTarget, OptionBits inOptions, EventHotKeyRef *outRef) -> OSStatus` (CarbonEvents.h)
/// - `UnregisterEventHotKey(EventHotKeyRef inHotKey) -> OSStatus` (CarbonEvents.h)
/// - `InstallEventHandler(EventTargetRef inTarget, EventHandlerUPP inHandler, ItemCount inNumTypes,
///   const EventTypeSpec *inList, void *inUserData, EventHandlerRef *outRef) -> OSStatus` (CarbonEventsCore.h)
/// - `RemoveEventHandler(EventHandlerRef) -> OSStatus`, `GetEventParameter(...)` (CarbonEventsCore.h)
///
/// Registered without `kEventHotKeyExclusive`: hotkeys are shared, so another app holding the same
/// chord does not make this fail (both are told). Only a chord another app registered
/// *exclusively* returns an error (`eventHotKeyExistsErr`), and a chord macOS itself uses may
/// simply never arrive. So "registered" means Carbon took it, not that it will fire.
@MainActor
final class CarbonHotKeyRegistrar: HotKeyRegistrar {
    /// "SgCp": our hotkey's signature, so the handler knows the press is ours.
    nonisolated private static let signature: OSType = 0x5367_4370
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var onPress: (@MainActor () -> Void)?

    func register(_ chord: KeyChord, onPress: @escaping @MainActor () -> Void) -> String? {
        unregister()
        self.onPress = onPress
        if let problem = installHandler() { return problem }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(UInt32(chord.keyCode), chord.carbonModifiers, id,
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyNoOptions), &ref)
        guard status == noErr, let ref else {
            removeHandler()
            if status == OSStatus(eventHotKeyExistsErr) {
                return "Another app holds this shortcut. Choose another."
            }
            return "macOS didn't accept this shortcut (error \(status))."
        }
        hotKey = ref
        return nil
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        removeHandler()
        onPress = nil
    }

    /// The handler for "hotkey pressed" events on the application's event target. Carbon calls a
    /// C function, which can't capture anything, so `self` travels as the user-data pointer
    /// (unretained: `unregister` removes the handler before this object can go away).
    private func installHandler() -> String? {
        guard handler == nil else { return nil }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        var ref: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                         nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard read == noErr, id.signature == CarbonHotKeyRegistrar.signature else {
                return OSStatus(eventNotHandledErr)
            }
            // Carbon delivers application events on the main thread (the main run loop).
            MainActor.assumeIsolated {
                let registrar = Unmanaged<CarbonHotKeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
                registrar.onPress?()
            }
            return noErr
        }, 1, &spec, me, &ref)
        guard status == noErr, let ref else { return "macOS didn't accept the shortcut's handler (error \(status))." }
        handler = ref
        return nil
    }

    private func removeHandler() {
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}

/// For tests: records what would be registered and never touches Carbon. `press()` plays a press.
@MainActor
final class RecordingHotKeyRegistrar: HotKeyRegistrar {
    /// Every chord registered, in order.
    private(set) var registrations: [KeyChord] = []
    private(set) var unregisterCount = 0
    /// The chord registered now.
    private(set) var current: KeyChord?
    /// When set, the next registrations fail with this text.
    var failure: String?
    private var onPress: (@MainActor () -> Void)?

    init() {}

    func register(_ chord: KeyChord, onPress: @escaping @MainActor () -> Void) -> String? {
        unregister()
        if let failure { return failure }
        registrations.append(chord)
        current = chord
        self.onPress = onPress
        return nil
    }

    func unregister() {
        unregisterCount += 1
        current = nil
        onPress = nil
    }

    func press() {
        onPress?()
    }
}
