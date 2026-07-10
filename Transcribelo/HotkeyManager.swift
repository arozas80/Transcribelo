import Carbon
import AppKit
import CoreGraphics

/// Registers a global hotkey via one of two backends:
/// - Carbon `RegisterEventHotKey` for classic modifier+key combos (Option/Control + key).
/// - A capturing `CGEventTap` for the Mac `fn`/🌐 key — alone, or fn+key — which Carbon
///   cannot capture. The tap reads `maskSecondaryFn` from event flags.
///
/// No Accessibility is needed to register Carbon hotkeys; the fn tap needs the
/// **Input Monitoring** privilege (requested on demand). Toggling the dictation
/// pipeline happens on main.
final class HotkeyManager {
    static let shared = HotkeyManager()

    // Carbon backend
    private var hotKeyRef: EventHotKeyRef?
    private var handler: EventHandlerRef?
    // CGEventTap backend
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var lastFnDown = false

    // Double-tap Option backend
    private var lastOptionUpTime: Date = .distantPast
    private var optionWasDown = false
    private let doubleTapInterval: TimeInterval = 0.4 // max seconds between taps

    private var currentKind: HotkeyKind = .carbon
    private var keyCode: UInt32 = 49       // kVK_Space
    private var modifiers: UInt32 = 0x800 // optionKey

    private var lastKeyDownTime: Date?

    private init() {}

    /// Install the hotkey backend for `kind`. Tears down any prior backend first.
    func install(kind: HotkeyKind = .carbon, keyCode: UInt32 = 49, modifiers: UInt32 = 0x800) {
        self.currentKind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers
        uninstall()
        switch kind {
        case .carbon:           registerCarbon()
        case .fnAlone,
             .fnWithKey:        registerEventTap()
        case .doubleTapOption:  registerDoubleTapOption()
        }
    }

    // MARK: - Carbon backend (Option / Control + key)

    private func registerCarbon() {
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]

        // @convention(c) closure: must not capture context; `self` is passed via userData.
        let proc: @convention(c) (EventHandlerCallRef?, EventRef?, UnsafeMutableRawPointer?) -> OSStatus = { _, event, userData in
            guard let userData = userData, let event = event else { return noErr }
            let me = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            let kind = GetEventKind(event)
            let isDown = (kind == UInt32(kEventHotKeyPressed))
            me.fire(isDown: isDown)
            return noErr
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), proc, 2, &specs, selfPtr, &handler)

        var hotKeyID = EventHotKeyID(signature: OSType(0x56464C57), id: UInt32(1)) // 'VFLW'
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // MARK: - CGEventTap backend (fn / 🌐 key)

    private func registerEventTap() {
        guard Permissions.inputMonitoringGranted else {
            vfLog("install fn: input monitoring NOT granted → requesting")
            Permissions.requestInputMonitoring()
            AppState.shared.reportNeedsPermissions(
                "Se requiere el permiso de Monitoreo de entrada para el atajo de Fn. Habilita Transcríbelo en Ajustes del Sistema › Privacidad y seguridad › Monitoreo de entrada, luego vuelve a seleccionar el atajo.")
            return
        }

        // Listen for flag changes (fn up/down) and key presses (fn+key) and releases.
        let mask = (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
                 | (CGEventMask(1) << CGEventType.keyDown.rawValue)
                 | (CGEventMask(1) << CGEventType.keyUp.rawValue)

        // @convention(c) callback: must not capture context; `self` comes via userInfo.
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
            return me.handleTapEvent(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            vfLog("install fn: CGEventTapCreate returned nil (input monitoring denied?)")
            return
        }
        eventTap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        runLoopSource = src
        lastFnDown = false
        vfLog("install fn: kind=\(currentKind) keyCode=\(keyCode) tap installed")
    }

    /// Tap callback (runs on the main run loop). Returns nil to consume/suppress the
    /// event, or the event to pass it through unchanged.
    private func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // The system disables the tap after a timeout / user input; re-enable it.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        switch type {
        case .flagsChanged: return handleFlagsChanged(event)
        case .keyDown:      return handleKeyDown(event, isDown: true)
        case .keyUp:        return handleKeyDown(event, isDown: false)
        default:            return Unmanaged.passUnretained(event)
        }
    }

    /// fn up/down transitions. Fires on the bare-fn down-edge (fnAlone only) and
    /// consumes bare-fn events so the emoji / input-source picker doesn't pop up.
    /// Passes through every other modifier change so Shift/Ctrl/Opt/Cmd keep working.
    private func handleFlagsChanged(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let fnDown = event.flags.contains(.maskSecondaryFn)
        let fnChanged = (fnDown != lastFnDown)
        lastFnDown = fnDown
        guard fnChanged else { return Unmanaged.passUnretained(event) }

        let otherMods: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        guard event.flags.intersection(otherMods).isEmpty else {
            // fn held together with another modifier → leave it to the system.
            return Unmanaged.passUnretained(event)
        }
        // Bare fn transition: fire (fnAlone) and consume (suppress 🌐 action).
        if currentKind == .fnAlone {
            fire(isDown: fnDown)
        }
        return nil
    }

    /// fn + key (fnWithKey only). Fires + consumes only when the key matches, fn is
    /// held, and no other standard modifiers are down — so system shortcuts survive.
    private func handleKeyDown(_ event: CGEvent, isDown: Bool) -> Unmanaged<CGEvent>? {
        guard currentKind == .fnWithKey else { return Unmanaged.passUnretained(event) }
        if isDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return Unmanaged.passUnretained(event) // ignore key repeats
        }
        let kc = UInt32(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        if kc == 179 { return Unmanaged.passUnretained(event) } // synthetic globe event

        let flags = event.flags
        let otherMods: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        if kc == keyCode && flags.contains(.maskSecondaryFn) && flags.intersection(otherMods).isEmpty {
            fire(isDown: isDown)
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: - Double-tap Option backend

    /// Installs a **transparent** (listen-only) CGEventTap that watches for two
    /// rapid Option-key releases. Unlike the fn tap this does NOT consume events,
    /// so Option+Tab, Option+letter, etc. keep working normally. Needs Input
    /// Monitoring just like the fn tap.
    private func registerDoubleTapOption() {
        guard Permissions.inputMonitoringGranted else {
            vfLog("install doubleTapOption: input monitoring NOT granted → requesting")
            Permissions.requestInputMonitoring()
            AppState.shared.reportNeedsPermissions(
                "Se requiere el permiso de Monitoreo de entrada para el atajo de doble toque de Option. Habilita Transcríbelo en Ajustes del Sistema › Privacidad y seguridad › Monitoreo de entrada, luego vuelve a seleccionar el atajo.")
            return
        }

        let mask = CGEventMask(1) << CGEventType.flagsChanged.rawValue

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
            return me.handleDoubleTapFlags(type: type, event: event)
        }

        // `.listenOnly` — the tap observes but never blocks/consumes events.
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .listenOnly,
                                          eventsOfInterest: mask,
                                          callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            vfLog("install doubleTapOption: CGEventTapCreate returned nil (input monitoring denied?)")
            return
        }
        eventTap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        runLoopSource = src
        lastOptionUpTime = .distantPast
        optionWasDown = false
        vfLog("install doubleTapOption: tap installed (listen-only)")
    }

    /// Detects two rapid Option key releases (up-edges). Fires on the second
    /// release if it happens within `doubleTapInterval` of the first, and only
    /// when no other standard modifiers are held simultaneously. Always returns
    /// the event unchanged (transparent).
    private func handleDoubleTapFlags(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Re-enable the tap if the system disabled it.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .flagsChanged else { return Unmanaged.passUnretained(event) }

        let flags = event.flags
        let optDown = flags.contains(.maskAlternate)

        // Ignore if other modifiers are held (Cmd, Ctrl, Shift).
        let otherMods: CGEventFlags = [.maskCommand, .maskControl, .maskShift]
        if !flags.intersection(otherMods).isEmpty {
            optionWasDown = false
            return Unmanaged.passUnretained(event)
        }

        if optDown {
            // Option pressed down.
            optionWasDown = true
        } else if optionWasDown {
            // Option released (up-edge).
            optionWasDown = false
            let now = Date()
            if now.timeIntervalSince(lastOptionUpTime) < doubleTapInterval {
                // Second tap detected — fire and reset.
                lastOptionUpTime = .distantPast
                fire(isDown: true)
            } else {
                // First tap detected.
                lastOptionUpTime = now
            }
        }
        // Always pass through — never consume Option events.
        return Unmanaged.passUnretained(event)
    }

    // MARK: - Teardown

    func uninstall() {
        if let src = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let ref = hotKeyRef { UnregisterEventHotKey(ref); hotKeyRef = nil }
        if let h = handler { RemoveEventHandler(h); handler = nil }
        lastFnDown = false
        lastOptionUpTime = .distantPast
        optionWasDown = false
        lastKeyDownTime = nil
    }

    private func fire(isDown: Bool) {
        vfLog("hotkey fired isDown=\(isDown)")
        DispatchQueue.main.async {
            if self.currentKind == .doubleTapOption {
                if isDown {
                    AppState.shared.toggle()
                }
                return
            }

            if isDown {
                // Key down
                if !AppState.shared.isRecording {
                    self.lastKeyDownTime = Date()
                    AppState.shared.start()
                } else {
                    // Already recording: a second keydown (in toggle mode) stops it
                    AppState.shared.stop()
                    self.lastKeyDownTime = nil
                }
            } else {
                // Key up
                if let downTime = self.lastKeyDownTime {
                    let duration = Date().timeIntervalSince(downTime)
                    self.lastKeyDownTime = nil
                    if duration > 0.4 {
                        // User held it down for longer than 0.4s: stop recording now
                        vfLog("hotkey released after hold of \(duration)s → stopping")
                        AppState.shared.stop()
                    } else {
                        // User tapped it quickly: keep it recording (locked mode)
                        vfLog("hotkey tapped quickly (\(duration)s) → locking recording on")
                    }
                }
            }
        }
    }

    deinit { uninstall() }
}