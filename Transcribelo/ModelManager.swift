import Foundation

/// A downloadable whisper.cpp model.
struct WhisperModel: Identifiable, Hashable {
    let name: String          // file name without .bin
    let displayName: String
    let sizeMB: Int
    let multilingual: Bool
    var id: String { name }

    var url: URL { URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(name).bin")! }
    var fileName: String { "\(name).bin" }
}

/// Manages whisper model files in the user's Application Support directory.
final class ModelManager {
    static let shared = ModelManager()

    /// Catalog offered in the UI. The first one is the recommended default.
    let catalog: [WhisperModel] = [
        WhisperModel(name: "ggml-small-q5_1", displayName: "Recomendado (Small Q5_1) · Alta precisión", sizeMB: 150, multilingual: true),
        WhisperModel(name: "ggml-base-q5_1",  displayName: "Rápido (Base Q5_1) · El más rápido y ligero", sizeMB: 75,  multilingual: true),
        WhisperModel(name: "ggml-large-v3-turbo-q5_0", displayName: "Máxima Calidad (Large v3 Turbo) · Muy preciso pero pesado", sizeMB: 400, multilingual: true)
    ]

    private let fm = FileManager.default
    private var activeDownloads: [String: DownloadObserver] = [:]

    var modelsDirectory: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Transcribelo", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Models present on disk (intersected with the catalog).
    var installedModels: [WhisperModel] {
        let present = (try? fm.contentsOfDirectory(at: modelsDirectory, includingPropertiesForKeys: nil)) ?? []
        let names = Set(present.map { $0.lastPathComponent })
        return catalog.filter { names.contains($0.fileName) }
    }

    /// First installed model, or nil.
    var anyInstalled: WhisperModel? { installedModels.first }

    /// Full path for a model name if present on disk, else nil.
    func modelPath(for modelName: String) -> String? {
        let p = modelsDirectory.appendingPathComponent("\(modelName).bin").path
        return fm.fileExists(atPath: p) ? p : nil
    }

    func catalogEntry(for name: String) -> WhisperModel? {
        catalog.first { $0.name == name }
    }

    /// Delete a model file.
    func remove(_ model: WhisperModel) {
        try? fm.removeItem(at: modelsDirectory.appendingPathComponent(model.fileName))
    }

    /// Download a model with progress callbacks. Calls completion on the main thread.
    func download(_ model: WhisperModel,
                  progress: @escaping (Double) -> Void,
                  completion: @escaping (Result<URL, Error>) -> Void) {
        let dest = modelsDirectory.appendingPathComponent(model.fileName)
        let tmp = modelsDirectory.appendingPathComponent(model.fileName + ".partial")
        let fm = FileManager.default
        try? fm.removeItem(at: tmp)

        var request = URLRequest(url: model.url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config)

        let task = session.downloadTask(with: request) { [weak self] tempURL, _, error in
            if let error = error {
                DispatchQueue.main.async {
                    self?.activeDownloads.removeValue(forKey: model.name)
                    completion(.failure(error))
                }
                return
            }
            guard let tempURL = tempURL else {
                DispatchQueue.main.async {
                    self?.activeDownloads.removeValue(forKey: model.name)
                    completion(.failure(NSError(domain: "Transcribelo", code: 1)))
                }
                return
            }
            do {
                if fm.fileExists(atPath: tmp.path) { try fm.removeItem(at: tmp) }
                try fm.moveItem(at: tempURL, to: tmp)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                try fm.moveItem(at: tmp, to: dest)
                DispatchQueue.main.async {
                    self?.activeDownloads.removeValue(forKey: model.name)
                    completion(.success(dest))
                }
            } catch {
                DispatchQueue.main.async {
                    self?.activeDownloads.removeValue(forKey: model.name)
                    completion(.failure(error))
                }
            }
        }

        // progress polling (downloadTask doesn't stream progress via delegate easily here)
        let obs = DownloadObserver(task: task, expectedBytes: Int64(model.sizeMB) * 1_000_000, progress: progress)
        activeDownloads[model.name] = obs
        obs.start()
        task.resume()
    }
}

/// Polls download progress via KVO on task.countOfBytesReceived.
private final class DownloadObserver {
    let task: URLSessionDownloadTask
    let expectedBytes: Int64
    let progress: (Double) -> Void
    private var observation: NSKeyValueObservation?
    private var timer: DispatchSourceTimer?

    init(task: URLSessionDownloadTask, expectedBytes: Int64, progress: @escaping (Double) -> Void) {
        self.task = task
        self.expectedBytes = expectedBytes
        self.progress = progress
    }

    func start() {
        observation = task.observe(\.countOfBytesReceived, options: [.new]) { [weak self] task, _ in
            guard let self = self else { return }
            let total = max(task.countOfBytesExpectedToReceive, self.expectedBytes)
            guard total > 0 else { return }
            let frac = Double(task.countOfBytesReceived) / Double(total)
            DispatchQueue.main.async { self.progress(min(max(frac, 0), 1)) }
        }
    }

    deinit { observation?.invalidate(); timer?.cancel() }
}