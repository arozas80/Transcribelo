import Foundation

/// Which hotkey engine backs the current trigger.
///
/// - `.carbon`:   classic Carbon `RegisterEventHotKey` (Option/Control + key).
/// - `.fnAlone`:  the Mac 🌐/fn key alone, captured via a CGEventTap.
/// - `.fnWithKey`: fn used as a modifier with another key (e.g. fn+Space), via a CGEventTap.
enum HotkeyKind: String, Codable, Equatable {
    case carbon, fnAlone, fnWithKey, doubleTapOption
}

/// Persisted user settings, stored in UserDefaults as JSON.
struct SettingsModel: Codable, Equatable {
    /// Model file name (without `.bin`), e.g. "ggml-small-q5_1".
    var modelName: String = "ggml-small-q5_1"
    /// Whisper language code: "auto" for detection, or "es"/"en"/...
    var language: String = "auto"
    /// Hotkey configuration. `hotkeyKeyCode`/`hotkeyModifiers` are Carbon event
    /// constants (used by the `.carbon` backend); the `.fn*` backends use
    /// `hotkeyKeyCode` as the secondary key (0 = globe key alone).
    var hotkeyKeyCode: UInt32 = 49      // kVK_Space
    var hotkeyModifiers: UInt32 = 0x800 // optionKey
    /// Which hotkey backend is active. Stored **optional** so that settings saved
    /// by older builds (which never wrote this key) decode cleanly to `nil`
    /// instead of throwing `keyNotFound` and falling back to `.default` — which
    /// would silently reset the user's language/model/GPU/injection choices.
    /// `nil` means `.carbon` (the original default).
    var hotkeyKind: HotkeyKind? = nil
    /// Resolved hotkey backend (defaults to `.carbon`).
    var hotkey: HotkeyKind { hotkeyKind ?? .carbon }
    /// Use Metal GPU acceleration.
    var useGPU: Bool = true
    /// Launch at login.
    var launchAtLogin: Bool = false
    /// How transcribed text is delivered to other apps.
    var injectionMode: InjectionMode = .keyEvent

    enum InjectionMode: String, Codable, CaseIterable, Identifiable {
        case keyEvent   // CGEvent unicode keystrokes (default)
        case clipboard  // pasteboard + Cmd+V (uses the clipboard briefly)
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .keyEvent:  return "Simulación de teclado (recomendado)"
            case .clipboard: return "Pegar desde portapapeles (compatibilidad)"
            }
        }
    }

    static let `default` = SettingsModel()

    private static let key = "com.alvarorozas.Transcribelo.settings.v1"

    static func load() -> SettingsModel {
        guard let data = UserDefaults.standard.data(forKey: key) else { return .default }
        return (try? JSONDecoder().decode(SettingsModel.self, from: data)) ?? .default
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: SettingsModel.key)
        }
    }
}