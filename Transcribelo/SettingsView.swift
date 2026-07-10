import SwiftUI
import AppKit
import ServiceManagement

/// Predefined global hotkey combos. The Option/Control presets use Carbon event
/// constants; the Fn presets use a CGEventTap (the `fn`/🌐 key is not a Carbon modifier).
enum HotkeyPreset: String, CaseIterable, Identifiable {
    case optionSpace = "Option + Espacio"
    case doubleTapOption = "Doble toque de Option (⌥⌥)"
    case controlSpace = "Control + Espacio"
    case fnGlobe = "Tecla Fn / Globo (🌐)"
    case fnSpace = "Fn + Espacio"

    var id: String { rawValue }
    var label: String { rawValue }
    var keyCode: UInt32 {
        switch self {
        case .fnGlobe: return 0   // globe key alone — no secondary key
        default:       return 49  // kVK_Space
        }
    }
    var modifiers: UInt32 {
        switch self {
        case .controlSpace: return 0x1000 /* controlKey */
        case .optionSpace:  return 0x800  /* optionKey */
        case .fnGlobe, .fnSpace, .doubleTapOption: return 0
        }
    }
    var kind: HotkeyKind {
        switch self {
        case .optionSpace, .controlSpace: return .carbon
        case .fnGlobe:         return .fnAlone
        case .fnSpace:         return .fnWithKey
        case .doubleTapOption: return .doubleTapOption
        }
    }
    static func `from`(_ s: SettingsModel) -> HotkeyPreset {
        switch s.hotkey {
        case .fnAlone:         return .fnGlobe
        case .fnWithKey:       return .fnSpace
        case .doubleTapOption: return .doubleTapOption
        case .carbon:          return s.hotkeyModifiers == 0x1000 ? .controlSpace : .optionSpace
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        TabView {
            GeneralTab().tabItem { Label("General", systemImage: "gear") }
            ModelsTab().tabItem { Label("Modelos", systemImage: "waveform") }
            PermissionsTab().tabItem { Label("Permisos", systemImage: "lock.shield") }
            StatsTab().tabItem { Label("Estadísticas", systemImage: "chart.bar") }
            AboutTab().tabItem { Label("Acerca de", systemImage: "info.circle") }
        }
        .frame(width: 460, height: 420)
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.async {
                if let window = NSApp.windows.first(where: { 
                    $0.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" || 
                    $0.title.contains("Settings") || 
                    $0.title.contains("Configuración") 
                }) {
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

// MARK: - General

private struct GeneralTab: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section("Transcripción") {
                Picker("Idioma", selection: Binding(get: { state.settings.language },
                                                      set: { state.settings.language = $0 })) {
                    Text("Auto-detectar").tag("auto")
                    Text("Español").tag("es")
                    Text("Inglés").tag("en")
                    Text("Francés").tag("fr")
                    Text("Alemán").tag("de")
                    Text("Portugués").tag("pt")
                    Text("Italiano").tag("it")
                }

                Picker("Atajo de teclado", selection: Binding(get: { HotkeyPreset.from(state.settings) },
                                                     set: { applyHotkey($0) })) {
                    ForEach(HotkeyPreset.allCases) { Text($0.label).tag($0) }
                }

                if [HotkeyKind.fnAlone, .fnWithKey, .doubleTapOption].contains(HotkeyPreset.from(state.settings).kind) {
                    Text(HotkeyPreset.from(state.settings).kind == .doubleTapOption
                         ? "Otorga el permiso de Monitoreo de entrada en Ajustes › Permisos."
                         : "Configura Ajustes del Sistema › Teclado › \"Presionar 🌐 para\" › \"No hacer nada\", y otorga Monitoreo de entrada en Ajustes › Permisos.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Toggle("Usar aceleración GPU Metal", isOn: Binding(get: { state.settings.useGPU },
                                                                    set: { state.settings.useGPU = $0; state.loadModel() }))

                Picker("Inyección de texto", selection: Binding(get: { state.settings.injectionMode },
                                                             set: { state.settings.injectionMode = $0 })) {
                    ForEach(SettingsModel.InjectionMode.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
            }

            Section("Inicio") {
                Toggle("Abrir Transcríbelo al iniciar sesión", isOn: Binding(get: { state.settings.launchAtLogin },
                                                                  set: { setLaunchAtLogin($0) }))
            }

            Section("Vista previa en vivo") {
                Text(state.modelMessage.isEmpty ? "—" : state.modelMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private func applyHotkey(_ preset: HotkeyPreset) {
        state.settings.hotkeyKind = preset.kind
        state.settings.hotkeyKeyCode = preset.keyCode
        state.settings.hotkeyModifiers = preset.modifiers
        HotkeyManager.shared.install(kind: preset.kind, keyCode: preset.keyCode, modifiers: preset.modifiers)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        state.settings.launchAtLogin = on
        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
    }
}

// MARK: - Models

private struct ModelsTab: View {
    @EnvironmentObject var state: AppState
    @State private var selected: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            List(selection: $selected) {
                ForEach(ModelManager.shared.catalog) { model in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(model.displayName)
                                    .font(.body)
                                    .fontWeight(state.settings.modelName == model.name ? .semibold : .regular)
                                
                                if state.settings.modelName == model.name {
                                    Text("Activo")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.accentColor))
                                }
                            }
                            
                            Text("~\(model.sizeMB) MB" + (model.multilingual ? " · multilingüe" : " · solo inglés"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if state.installedModelNames.contains(model.name) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Image(systemName: "icloud.and.arrow.down")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(model.name)
                    .contentShape(Rectangle())
                    .onTapGesture { selected = model.name }
                }
            }
            .frame(height: 200)

            if state.isDownloadingModel {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: state.modelDownloadProgress) {
                        Text("Descargando… \(Int(state.modelDownloadProgress * 100))%")
                    }
                }
            }

            HStack {
                Button("Descargar") {
                    if let name = selected, let m = ModelManager.shared.catalogEntry(for: name) {
                        state.downloadModel(m)
                    }
                }
                .disabled(state.isDownloadingModel || selected == nil || state.installedModelNames.contains(selected ?? ""))

                Button("Eliminar") {
                    if let name = selected, let m = ModelManager.shared.catalogEntry(for: name) {
                        state.removeModel(m)
                    }
                }
                .disabled(state.isDownloadingModel || selected == nil || !state.installedModelNames.contains(selected ?? ""))

                Spacer()
                Button("Usar como activo") {
                    if let name = selected {
                        state.settings.modelName = name
                        state.loadModel()
                    }
                }
                .disabled(state.isDownloadingModel || selected == nil || !state.installedModelNames.contains(selected ?? "") || state.settings.modelName == selected)
            }

            if !state.modelMessage.isEmpty {
                Text(state.modelMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .onAppear {
            selected = state.settings.modelName
        }
    }
}

// MARK: - Permissions

private struct PermissionsTab: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section {
                HStack {
                    Image(systemName: Permissions.micAuthorized ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(Permissions.micAuthorized ? .green : .orange)
                    Text("Micrófono")
                    Spacer()
                    if Permissions.micAuthorized {
                        Text("Permitido").foregroundStyle(.secondary)
                    } else {
                        Button("Abrir Ajustes") { state.openMicrophoneSettings() }
                    }
                }
                HStack {
                    Image(systemName: Permissions.accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(Permissions.accessibilityGranted ? .green : .orange)
                    Text("Accesibilidad")
                    Spacer()
                    if Permissions.accessibilityGranted {
                        Text("Permitido").foregroundStyle(.secondary)
                    } else {
                        Button("Abrir Ajustes") { state.openAccessibilitySettings() }
                    }
                }
                HStack {
                    Image(systemName: Permissions.inputMonitoringGranted ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(Permissions.inputMonitoringGranted ? .green : .orange)
                    Text("Monitoreo de entrada")
                    Spacer()
                    if Permissions.inputMonitoringGranted {
                        Text("Permitido").foregroundStyle(.secondary)
                    } else {
                        Button("Abrir Ajustes") { state.openInputMonitoringSettings() }
                    }
                }
            } header: {
                Text("Permisos requeridos")
            } footer: {
                Text("Transcríbelo necesita acceso al Micrófono para capturar voz, y a Accesibilidad para escribir el texto transcrito en otras aplicaciones. El Monitoreo de entrada solo es necesario cuando se usa el atajo de doble toque de Option o las teclas Fn. Tras conceder los permisos, es posible que debas volver a seleccionar el atajo.")
                    .font(.caption)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - About

private struct AboutTab: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform.badge.mic")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Transcríbelo").font(.title.bold())
            Text("Dictado de voz local, potenciado por whisper.cpp + Metal.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text("Sin nube. Sin suscripciones. Tu audio nunca sale de esta Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            VStack(spacing: 4) {
                let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
                Text("Versión \(version)").font(.caption).foregroundStyle(.secondary)
                Link("whisper.cpp", destination: URL(string: "https://github.com/ggml-org/whisper.cpp")!)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Stats

private struct StatsTab: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section("Estadísticas de uso") {
                HStack {
                    Label("Palabras dictadas", systemImage: "text.alignleft")
                    Spacer()
                    Text("\(state.totalWordsTranscribed)")
                        .fontWeight(.bold)
                }
                HStack {
                    Label("Caracteres dictados", systemImage: "character")
                    Spacer()
                    Text("\(state.totalCharactersTranscribed)")
                        .fontWeight(.bold)
                }
                HStack {
                    Label("Tiempo total dictado", systemImage: "clock")
                    Spacer()
                    Text(formatDuration(state.totalSecondsTranscribed))
                        .fontWeight(.bold)
                }
                HStack {
                    Label("Sesiones de dictado", systemImage: "mic.bubble")
                    Spacer()
                    Text("\(state.totalSessions)")
                        .fontWeight(.bold)
                }
            }
            
            Section("Historial") {
                Button(action: {
                    state.openTranscriptsLog()
                }) {
                    Label("Abrir registro de transcripciones", systemImage: "doc.text.magnifyingglass")
                }
                
                Button(role: .destructive, action: {
                    state.resetStats()
                }) {
                    Label("Restablecer estadísticas", systemImage: "trash")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60

        if hours > 0 {
            return "\(hours)h \(minutes)m \(secs)s"
        } else if minutes > 0 {
            return "\(minutes)m \(secs)s"
        } else {
            return "\(secs)s"
        }
    }
}