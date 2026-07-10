import SwiftUI
import AppKit

@main
struct TranscribeloApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent()
                .environmentObject(state)
        } label: {
            Label(state.menuLabel, systemImage: state.menuIcon)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environmentObject(state)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let s = AppState.shared
        s.bootstrap()
        HotkeyManager.shared.install(kind: s.settings.hotkey,
                                      keyCode: s.settings.hotkeyKeyCode,
                                      modifiers: s.settings.hotkeyModifiers)
    }
}

/// The menu-bar dropdown contents.
struct MenuBarContent: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Text(state.statusText)

        Button(state.isRecording ? "Detener dictado" : "Iniciar dictado") {
            state.toggle()
        }
        .disabled(state.status == .needsModel)

        if case .needsModel = state.status {
            SettingsLink { Text("Descargar modelo…") }
        }

        if case .needsPermissions = state.status {
            Divider()
            SettingsLink { Text("Configurar permisos…") }
        }
        if case .error(let msg) = state.status {
            Divider()
            Text("Error: \(msg)")
            Button("Recargar modelo") { state.loadModel() }
        }

        Divider()
        SettingsLink { Text("Configuración…") }
        Divider()
        Button("Salir de Transcríbelo") { NSApp.terminate(nil) }
    }
}