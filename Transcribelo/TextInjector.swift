import AppKit
import CoreGraphics

/// Types transcribed text into the frontmost app, mimicking a physical keyboard.
/// Requires Accessibility permission for the target app to receive the events.
final class TextInjector {

    enum Mode { case keyEvent, clipboard }

    /// Inject `text` using the given mode. Safe to call from any thread; key events
    /// are posted on the main thread to be reliably delivered to the frontmost app.
    func type(_ text: String, mode: Mode) {
        // Pure typed-string mechanism: type exactly what the caller passes. The
        // engine already trims transcription output, so not trimming here lets
        // AppState prepend a leading separator space that must survive injection.
        let cleaned = text
        guard !cleaned.isEmpty else { return }
        vfLog("injector: typing '\(cleaned)' mode=\(mode)")
        switch mode {
        case .keyEvent:
            DispatchQueue.main.async { self.postUnicode(cleaned) }
        case .clipboard:
            DispatchQueue.main.async { self.pasteViaClipboard(cleaned) }
        }
    }

    // MARK: - Unicode keystroke injection (default)

    /// Post `text` as Unicode key events in chunks small enough to fit a single
    /// CGEvent's unicode string (and without splitting surrogate pairs).
    private func postUnicode(_ text: String) {
        let source = CGEventSource(stateID: CGEventSourceStateID.hidSystemState)
        let maxUnits = 16
        var chunk: [UInt16] = []

        func flush() {
            guard !chunk.isEmpty else { return }
            // Attach the Unicode string ONLY to the keyDown event. Apple's dictation
            // path does the same: the character is delivered on keyDown, and keyUp
            // is a plain, empty event kept only to balance the keystroke. Setting the
            // Unicode string on keyUp too makes some targets (notably Electron/web
            // text fields like the Antigravity chat) insert the text a second time,
            // producing doubled/overlapped output even though the app injects once.
            let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
            down?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            down?.post(tap: CGEventTapLocation.cghidEventTap)

            let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            up?.post(tap: CGEventTapLocation.cghidEventTap)

            chunk.removeAll(keepingCapacity: true)
        }

        for ch in text {
            let units = Array(ch.utf16)
            if chunk.count + units.count > maxUnits { flush() }
            chunk.append(contentsOf: units)
        }
        flush()
    }

    // MARK: - Clipboard paste (compatibility fallback)

    /// Save the current clipboard, set it to `text`, send Cmd+V, then restore.
    private func pasteViaClipboard(_ text: String) {
        let pb = NSPasteboard.general
        
        // Backup all current pasteboard items (preserving all data types: images, files, RTF, etc.)
        var savedItems: [NSPasteboardItem] = []
        if let items = pb.pasteboardItems {
            for item in items {
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) {
                        copy.setData(data, forType: type)
                    }
                }
                savedItems.append(copy)
            }
        }
        
        pb.clearContents()
        pb.setString(text, forType: .string)
        let expectedChangeCount = pb.changeCount

        let source = CGEventSource(stateID: CGEventSourceStateID.hidSystemState)
        let vKey: CGKeyCode = 0x09 // ANSI 'v'
        let cmd: CGEventFlags = .maskCommand

        let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true)
        down?.flags = cmd
        down?.post(tap: CGEventTapLocation.cghidEventTap)
        let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
        up?.flags = cmd
        up?.post(tap: CGEventTapLocation.cghidEventTap)

        // Restore the user's clipboard after the paste is consumed,
        // but only if the user hasn't copied something new in the meantime.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if pb.changeCount == expectedChangeCount {
                pb.clearContents()
                pb.writeObjects(savedItems)
            }
        }
    }
}