import Foundation
import SwiftUI
import AVFoundation

/// Diagnostic logger — writes to stderr AND a rotating file in Application Support.
/// Keeps a persistent FileHandle for performance (avoids open/close on every call).
/// Rotates `app.log` when it exceeds ~5 MB.
func vfLog(_ s: String) {
    let line = "[Transcribelo] \(s)\n"
    fputs(line, stderr)
    fflush(stderr)
    VFLogFile.shared.write(line)
}

/// Singleton that manages the persistent log file handle + rotation.
private final class VFLogFile {
    static let shared = VFLogFile()
    private let maxBytes: UInt64 = 5_000_000 // ~5 MB
    private var handle: FileHandle?
    private let url: URL
    private let lock = NSLock()

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Transcribelo", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = base.appendingPathComponent("app.log")
        openHandle()
    }

    func write(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        rotateIfNeeded()
        handle?.seekToEndOfFile()
        handle?.write(data)
    }

    private func openHandle() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        handle = FileHandle(forWritingAtPath: url.path)
    }

    private func rotateIfNeeded() {
        guard let h = handle else { openHandle(); return }
        let size = h.seekToEndOfFile()
        guard size > maxBytes else { return }
        try? h.close()
        let backup = url.deletingLastPathComponent().appendingPathComponent("app.log.1")
        let fm = FileManager.default
        try? fm.removeItem(at: backup)
        try? fm.moveItem(at: url, to: backup)
        fm.createFile(atPath: url.path, contents: nil)
        handle = FileHandle(forWritingAtPath: url.path)
    }
}

/// Coarse lifecycle of the dictation pipeline, surfaced to the UI.
enum DictationStatus: Equatable {
    case idle
    case recording
    case transcribing
    case needsModel
    case needsPermissions(String)
    case error(String)
}

/// Owns the dictation pipeline: audio capture → VAD chunking → whisper inference →
/// text injection. A process-wide singleton observed by the menu bar UI.
final class AppState: ObservableObject {
    static let shared = AppState()

    // UI-facing state
    @Published private(set) var status: DictationStatus = .idle {
        didSet {
            updateIndicatorWindow()
        }
    }
    @Published var settings: SettingsModel = SettingsModel.load() {
        didSet { settings.save() }
    }
    @Published private(set) var lastTranscript: String = ""
    @Published private(set) var modelDownloadProgress: Double = 0
    @Published private(set) var isDownloadingModel: Bool = false
    @Published var modelMessage: String = ""
    @Published var currentVolume: Float = 0
    @Published private(set) var installedModelNames: Set<String> = []

    // Statistics state
    @Published var totalWordsTranscribed: Int = 0
    @Published var totalSecondsTranscribed: Double = 0.0
    @Published var totalCharactersTranscribed: Int = 0
    @Published var totalSessions: Int = 0


    // Pipeline objects
    private var whisper: WhisperEngine?
    private let recorder = AudioRecorder()
    private let injector = TextInjector()
    private var indicatorWindow: NSWindow?

    // Concurrency: `q` owns all chunk/VAD state + finalize decisions.
    // `inferQ` runs whisper_full so q is never blocked by inference.
    private let q = DispatchQueue(label: "transcribelo.pipeline", qos: .userInitiated)
    private let inferQ = DispatchQueue(label: "transcribelo.inference", qos: .userInitiated)

    // VAD / chunk state (owned by q)
    /// Thread-safe recording flag — read/written from main thread AND `q`.
    private var _recording = false
    private let _recordingLock = NSLock()
    private var recording: Bool {
        get { _recordingLock.lock(); defer { _recordingLock.unlock() }; return _recording }
        set { _recordingLock.lock(); _recording = newValue; _recordingLock.unlock() }
    }
    private var lastToggleTime: Date = Date.distantPast
    private var currentChunk: [Float] = []
    private var speechSamples = 0
    private var silenceSamples = 0
    private var pendingChunks = 0
    private var bufferCount = 0
    /// True once any chunk has been injected in the current session. Owned by
    /// `inferQ` (read/written only inside finalizeChunk's inferQ block); reset on
    /// `inferQ` in start()/cancel() so it serializes with in-flight inference
    /// rather than racing it (a `q`-side reset could race an `inferQ` injection).
    private var hasInjectedText = false

    // Tuning
    private let sampleRate = 16000.0
    private let silenceThreshold: Float = 0.008
    private let minChunkSeconds = 0.35
    private let maxChunkSeconds = 12.0
    private let silenceSplitSeconds = 0.65
    private let trailingSilenceSeconds = 0.15

    private init() {
        refreshInstalledModels()
        self.totalWordsTranscribed = UserDefaults.standard.integer(forKey: "Transcribelo.stats.totalWords")
        self.totalSecondsTranscribed = UserDefaults.standard.double(forKey: "Transcribelo.stats.totalSeconds")
        self.totalCharactersTranscribed = UserDefaults.standard.integer(forKey: "Transcribelo.stats.totalCharacters")
        self.totalSessions = UserDefaults.standard.integer(forKey: "Transcribelo.stats.totalSessions")
    }

    var statusText: String {
        switch status {
        case .idle:            return "Inactivo — presiona el atajo"
        case .recording:       return "Grabando…"
        case .transcribing:    return "Transcribiendo…"
        case .needsModel:      return "Sin modelo instalado"
        case .needsPermissions: return "⚠️ Faltan permisos requeridos"
        case .error(let s):    return "Error: \(s)"
        }
    }

    var menuIcon: String {
        switch status {
        case .recording:    return "mic.fill"
        case .transcribing: return "waveform"
        case .needsModel:   return "exclamationmark.bubble"
        case .error:        return "exclamationmark.triangle"
        case .needsPermissions: return "exclamationmark.shield"
        case .idle:         return "mic"
        }
    }

    var menuLabel: String {
        switch status {
        case .recording: return "Transcríbelo • Grabando"
        default:          return "Transcríbelo"
        }
    }

    var isRecording: Bool { status == .recording }

    // MARK: - Lifecycle

    func bootstrap() {
        // Point ggml-metal at the bundled ggml-metal.metal source (compiled at runtime).
        if let resURL = Bundle.main.resourceURL {
            setenv("GGML_METAL_PATH_RESOURCES", resURL.path, 1)
        }
        refreshInstalledModels()
        vfLog("bootstrap: model=\(settings.modelName) micGranted=\(Permissions.micAuthorized) accGranted=\(Permissions.accessibilityGranted)")
        if ModelManager.shared.modelPath(for: settings.modelName) == nil {
            // Fall back to any installed model, else prompt to download.
            if let any = ModelManager.shared.anyInstalled {
                settings.modelName = any.name
            } else {
                status = .needsModel
                return
            }
        }
        loadModel()
    }

    func loadModel() {
        whisper = nil
        guard let path = ModelManager.shared.modelPath(for: settings.modelName) else {
            status = .needsModel
            return
        }
        var engine = WhisperEngine(modelPath: path, useGPU: settings.useGPU)
        if engine == nil && settings.useGPU {
            // Metal init can fail if the bundled source can't compile; retry on CPU.
            engine = WhisperEngine(modelPath: path, useGPU: false)
        }
        if let engine = engine {
            whisper = engine
            status = .idle
            modelMessage = "Cargado \(settings.modelName)"
        } else {
            status = .error("No se pudo cargar el modelo “\(settings.modelName)”.")
        }
    }

    // MARK: - Toggle

    func toggle() {
        guard Thread.isMainThread else { DispatchQueue.main.async { self.toggle() }; return }
        let now = Date()
        if now.timeIntervalSince(lastToggleTime) < 0.6 {
            vfLog("toggle: debounced (too fast)")
            return
        }
        lastToggleTime = now
        vfLog("toggle: current status=\(status) micGranted=\(Permissions.micAuthorized) accGranted=\(Permissions.accessibilityGranted)")
        switch status {
        case .recording:
            stop()
        case .idle, .error, .needsPermissions:
            start()
        case .needsModel:
            // Nothing to do here; the UI offers a download.
            break
        case .transcribing:
            stop()
        }
    }

    // MARK: - Start / Stop

    func start() {
        guard whisper != nil else { vfLog("start: no model"); status = .needsModel; return }
        vfLog("start: checking mic...")
        guard Permissions.micAuthorized else {
            vfLog("start: mic NOT granted → requesting")
            Permissions.requestMic { [weak self] granted in
                vfLog("start: mic request result granted=\(granted)")
                if granted { self?.start() }
                else { self?.status = .needsPermissions("Acceso al micrófono denegado. Habilítalo en Ajustes del Sistema > Privacidad y seguridad > Micrófono.") }
            }
            return
        }
        vfLog("start: mic OK, checking accessibility...")
        guard Permissions.accessibilityGranted else {
            vfLog("start: accessibility NOT granted → requesting")
            Permissions.requestAccessibility(prompt: true)
            status = .needsPermissions("Acceso a Accesibilidad requerido. Habilita Transcríbelo en Ajustes del Sistema > Privacidad y seguridad > Accesibilidad, luego presiona el atajo nuevamente.")
            return
        }
        if settings.hotkey != .carbon {
            vfLog("start: fn hotkey active, checking input monitoring...")
            guard Permissions.inputMonitoringGranted else {
                vfLog("start: input monitoring NOT granted → requesting")
                Permissions.requestInputMonitoring()
                status = .needsPermissions("Monitoreo de entrada requerido para este atajo. Habilita Transcríbelo en Ajustes del Sistema > Privacidad y seguridad > Monitoreo de entrada.")
                return
            }
        }
        vfLog("start: all perms OK → starting recorder")

        let currentSessions = UserDefaults.standard.integer(forKey: "Transcribelo.stats.totalSessions")
        UserDefaults.standard.set(currentSessions + 1, forKey: "Transcribelo.stats.totalSessions")
        DispatchQueue.main.async {
            self.totalSessions = currentSessions + 1
        }

        q.async {

            self.currentChunk.removeAll(keepingCapacity: true)
            self.speechSamples = 0
            self.silenceSamples = 0
            self.pendingChunks = 0
            self.bufferCount = 0
        }
        // Reset on inferQ (not q): serializes after any in-flight inference from
        // the previous session and before this session's first inference.
        inferQ.async { self.hasInjectedText = false }
        recording = true

        do {
            try recorder.start { [weak self] samples in
                guard let self = self else { return }
                var sum: Float = 0
                for s in samples { sum += s * s }
                let rms = sqrtf(sum / Float(max(samples.count, 1)))
                DispatchQueue.main.async {
                    self.currentVolume = rms
                }
                self.q.async { self.handle(samples) }
            }
            vfLog("start: recorder started OK → status=recording")
            status = .recording
        } catch {
            vfLog("start: recorder FAILED: \(error)")
            recording = false
            status = .error("Could not start the microphone: \(error.localizedDescription)")
        }
    }

    func stop() {
        guard recording else { return }
        vfLog("stop: finalizing")
        recording = false
        recorder.stop()
        DispatchQueue.main.async {
            self.currentVolume = 0
        }
        q.async {
            self.finalizeChunk(force: true)
            let pending = self.pendingChunks
            DispatchQueue.main.async {
                self.status = pending > 0 ? .transcribing : .idle
            }
        }
    }

    func cancel() {
        guard Thread.isMainThread else { DispatchQueue.main.async { self.cancel() }; return }
        guard recording else { return }
        vfLog("cancel: stopping and discarding recording")
        recording = false
        recorder.stop()
        DispatchQueue.main.async {
            self.currentVolume = 0
        }
        q.async {
            self.currentChunk.removeAll(keepingCapacity: true)
            self.speechSamples = 0
            self.silenceSamples = 0
            self.pendingChunks = 0
            self.inferQ.async { self.hasInjectedText = false }
            DispatchQueue.main.async {
                self.status = .idle
            }
        }
    }

    // MARK: - VAD chunking (runs on q)

    private func handle(_ samples: [Float]) {
        guard recording else { return }
        currentChunk.append(contentsOf: samples)

        // RMS-based voice activity detection over this buffer.
        var sum: Float = 0
        for s in samples { sum += s * s }
        let rms = sqrtf(sum / Float(max(samples.count, 1)))

        bufferCount += 1
        if bufferCount <= 5 || bufferCount % 10 == 0 {
            vfLog("audio: buffer #\(bufferCount) \(samples.count) samples rms=\(String(format: "%.5f", rms)) speech=\(speechSamples) silence=\(silenceSamples)")
        }

        if rms >= silenceThreshold {
            speechSamples += samples.count
            silenceSamples = 0
        } else {
            silenceSamples += samples.count
        }

        let sr = Int(sampleRate)
        if silenceSamples >= Int(silenceSplitSeconds * Double(sr)) && speechSamples >= Int(minChunkSeconds * Double(sr)) {
            finalizeChunk(force: false)
        } else if currentChunk.count >= Int(maxChunkSeconds * Double(sr)) {
            finalizeChunk(force: true)
        }
    }

    /// Extract the current chunk, transcribe it on `inferQ`, and type the result.
    /// On `q`.
    private func finalizeChunk(force: Bool) {
        guard !currentChunk.isEmpty else { return }
        let sr = Int(sampleRate)
        let minSpeech = Int(minChunkSeconds * Double(sr))

        // Trim trailing silence down to a short tail for natural phrasing.
        let keepSilence = Int(trailingSilenceSeconds * Double(sr))
        var end = currentChunk.count
        if !force, silenceSamples > keepSilence {
            end = max(speechSamples + (currentChunk.count - speechSamples - silenceSamples) + keepSilence, minSpeech)
            end = min(end, currentChunk.count)
        }
        // Only transcribe if there is meaningful speech, or if it is an explicit stop (force) and has some audio.
        let hasSpeech = speechSamples >= minSpeech
        let isExplicitStopWithSomeSpeech = force && speechSamples > 0 && !currentChunk.isEmpty
        guard hasSpeech || isExplicitStopWithSomeSpeech else {
            currentChunk.removeAll(keepingCapacity: true)
            speechSamples = 0
            silenceSamples = 0
            return
        }

        let chunk = Array(currentChunk[0..<end])
        currentChunk.removeAll(keepingCapacity: true)
        speechSamples = 0
        silenceSamples = 0

        guard !chunk.isEmpty else { return }
        pendingChunks += 1

        let language = settings.language
        let mode: TextInjector.Mode = (settings.injectionMode == .clipboard) ? .clipboard : .keyEvent
        weak var weakSelf = self

        inferQ.async {
            guard let self = weakSelf, let engine = self.whisper else {
                DispatchQueue.main.async { weakSelf?.chunkFinished() }
                return
            }
            let duration = Double(chunk.count) / self.sampleRate
            vfLog("infer: transcribing \(chunk.count) samples (\(String(format: "%.2f", duration))s)")
            let text = engine.transcribe(chunk, language: language, prompt: nil)
            vfLog("infer: result='\(text)'")
            if !text.isEmpty {
                // Separate this chunk from the previous chunk's injected text. The
                // engine trims its output, so the previous chunk never ends with
                // whitespace and this one never starts with it — a single leading
                // space is always correct and never doubles up. Skipped for the
                // first chunk of the session (hasInjectedText == false).
                let toType = self.hasInjectedText ? " " + text : text
                self.hasInjectedText = true
                self.injector.type(toType, mode: mode)
                self.appendTranscriptLog(text)
                
                let words = text.split(whereSeparator: { $0.isWhitespace }).count
                let chars = text.count
                
                DispatchQueue.main.async {
                    self.lastTranscript = text
                    self.modelMessage = text
                    
                    let currentWords = UserDefaults.standard.integer(forKey: "Transcribelo.stats.totalWords")
                    let currentSeconds = UserDefaults.standard.double(forKey: "Transcribelo.stats.totalSeconds")
                    let currentChars = UserDefaults.standard.integer(forKey: "Transcribelo.stats.totalCharacters")
                    
                    UserDefaults.standard.set(currentWords + words, forKey: "Transcribelo.stats.totalWords")
                    UserDefaults.standard.set(currentSeconds + duration, forKey: "Transcribelo.stats.totalSeconds")
                    UserDefaults.standard.set(currentChars + chars, forKey: "Transcribelo.stats.totalCharacters")
                    
                    self.totalWordsTranscribed = currentWords + words
                    self.totalSecondsTranscribed = currentSeconds + duration
                    self.totalCharactersTranscribed = currentChars + chars
                }
            }
            self.q.async { self.chunkFinished() }
        }
    }

    /// Called on `q` when one inference completes.
    private func chunkFinished() {
        pendingChunks = max(0, pendingChunks - 1)
        if !recording && pendingChunks == 0 {
            DispatchQueue.main.async { self.status = .idle }
        }
    }

    // MARK: - Transcript log

    /// Appends each finalized transcript to a log file. Used both as a basic
    /// dictation history and as a verifiable artifact that the live pipeline
    /// (mic → VAD → whisper → text) produced output.
    private func appendTranscriptLog(_ text: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Transcribelo", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = base.appendingPathComponent("transcripts.log")
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date())) | \(text)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            if let h = FileHandle(forWritingAtPath: url.path) {
                h.seekToEndOfFile()
                h.write(data)
                try? h.close()
            }
        } else {
            try? FileManager.default.createFile(atPath: url.path, contents: data)
        }
    }

    // MARK: - Model download

    func downloadDefaultModel() {
        guard let model = ModelManager.shared.catalogEntry(for: settings.modelName) ?? ModelManager.shared.catalog.first else { return }
        downloadModel(model)
    }

    func downloadModel(_ model: WhisperModel) {
        isDownloadingModel = true
        modelDownloadProgress = 0
        modelMessage = "Descargando \(model.displayName)…"
        ModelManager.shared.download(model, progress: { [weak self] frac in
            self?.modelDownloadProgress = frac
        }, completion: { [weak self] result in
            guard let self = self else { return }
            self.isDownloadingModel = false
            switch result {
            case .success:
                self.settings.modelName = model.name
                self.modelMessage = "Instalado \(model.displayName)"
                self.refreshInstalledModels()
                self.loadModel()
            case .failure(let err):
                self.modelMessage = "Descarga fallida: \(err.localizedDescription)"
                self.status = .needsModel
            }
        })
    }

    // MARK: - Permissions helpers for the UI

    func openAccessibilitySettings() { Permissions.openAccessibilitySettings() }
    func openMicrophoneSettings()    { Permissions.openMicrophoneSettings() }
    func openInputMonitoringSettings() { Permissions.openInputMonitoringSettings() }

    var needsAccessibility: Bool { !Permissions.accessibilityGranted }
    var needsMic: Bool { !Permissions.micAuthorized && !Permissions.micDenied }
    var micDenied: Bool { Permissions.micDenied }

    /// Surface a permissions requirement from outside the state machine (e.g. the
    /// hotkey engine when it can't install the Fn tap). Only clobbers `.idle`, so a
    /// pending `.needsModel` / `.error` / `.recording` keeps priority.
    func reportNeedsPermissions(_ message: String) {
        guard Thread.isMainThread else { DispatchQueue.main.async { self.reportNeedsPermissions(message) }; return }
        if status == .idle { status = .needsPermissions(message) }
    }

    // MARK: - Floating Indicator window management

    private func updateIndicatorWindow() {
        guard Thread.isMainThread else { DispatchQueue.main.async { self.updateIndicatorWindow() }; return }
        if status == .recording || status == .transcribing {
            if indicatorWindow == nil {
                let window = RecordingIndicatorWindow(state: self)
                self.indicatorWindow = window
            }
            indicatorWindow?.orderFrontRegardless()
        } else {
            indicatorWindow?.orderOut(nil)
            indicatorWindow = nil
        }
    }

    func refreshInstalledModels() {
        installedModelNames = Set(ModelManager.shared.installedModels.map { $0.name })
    }

    func removeModel(_ model: WhisperModel) {
        ModelManager.shared.remove(model)
        refreshInstalledModels()
        if settings.modelName == model.name {
            if let any = ModelManager.shared.anyInstalled {
                settings.modelName = any.name
            } else {
                settings.modelName = ""
            }
            loadModel()
        }
    }

    // MARK: - Statistics helper actions

    func resetStats() {
        UserDefaults.standard.set(0, forKey: "Transcribelo.stats.totalWords")
        UserDefaults.standard.set(0.0, forKey: "Transcribelo.stats.totalSeconds")
        UserDefaults.standard.set(0, forKey: "Transcribelo.stats.totalCharacters")
        UserDefaults.standard.set(0, forKey: "Transcribelo.stats.totalSessions")
        
        DispatchQueue.main.async {
            self.totalWordsTranscribed = 0
            self.totalSecondsTranscribed = 0.0
            self.totalCharactersTranscribed = 0
            self.totalSessions = 0
        }
    }

    func openTranscriptsLog() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Transcribelo", isDirectory: true)
        let url = base.appendingPathComponent("transcripts.log")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        }
    }
}