import AVFoundation

/// Captures microphone audio and delivers it as 16 kHz mono Float32 sample arrays.
final class AudioRecorder {
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var running = false
    /// Generation counter for tap validity. Incremented whenever the tap is
    /// (re)installed and captured by each tap closure, so in-flight buffers from
    /// a stale tap (e.g. during AVAudioEngineConfigurationChange) are dropped.
    private var tapGeneration = 0
    private let tapGenLock = NSLock()
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                             sampleRate: 16000,
                                             channels: 1,
                                             interleaved: false)!
    private var configChangeObserver: Any?

    init() {
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            self?.handleConfigurationChange()
        }
    }

    deinit {
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    /// Set before calling `start`. Called on an audio background queue with each
    /// converted chunk of Float samples.
    var onSamples: (([Float]) -> Void)?

    var isRunning: Bool { running }

    func start(onSamples: @escaping ([Float]) -> Void) throws {
        guard !running else { return }
        self.onSamples = onSamples

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        vfLog("recorder: input format sr=\(inputFormat.sampleRate) ch=\(inputFormat.channelCount) commonFormat=\(inputFormat.commonFormat.rawValue); target sr=\(targetFormat.sampleRate) ch=\(targetFormat.channelCount)")
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "Transcribelo", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot create audio converter"])
        }
        self.converter = converter

        inputNode.removeTap(onBus: 0)
        tapGenLock.lock(); tapGeneration += 1; let gen = tapGeneration; tapGenLock.unlock()
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.convertAndDeliver(buffer, generation: gen)
        }

        engine.prepare()
        try engine.start()
        running = true
        vfLog("recorder: engine started, isRunning=\(engine.isRunning)")
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        onSamples = nil
        converter = nil
    }

    private func convertAndDeliver(_ buffer: AVAudioPCMBuffer, generation: Int) {
        // Drop buffers from a stale tap (in-flight during reconfiguration).
        tapGenLock.lock(); let current = tapGeneration; tapGenLock.unlock()
        guard generation == current else { return }
        guard let converter = converter else { return }
        let target = targetFormat

        // Estimate output frame count for the resampled buffer.
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        var consumed = false
        var convError: NSError?
        converter.convert(to: outBuf, error: &convError) { _, outStatus -> AVAudioBuffer? in
            if consumed {
                // Do NOT return .endOfStream here — that permanently ends a
                // reused converter and stops the tap after the first buffer.
                // .noDataNow means "no more input right now, but the stream is
                // still live", so the converter keeps working across buffers.
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        if convError == nil, outBuf.frameLength > 0 {
            let n = Int(outBuf.frameLength)
            let ptr = outBuf.floatChannelData![0]
            let samples = Array(UnsafeBufferPointer(start: ptr, count: n))
            onSamples?(samples)
        }
    }

    private func handleConfigurationChange() {
        guard running else { return }
        vfLog("recorder: AVAudioEngineConfigurationChange received while running. Re-initializing...")
        
        let savedOnSamples = self.onSamples
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        
        do {
            let inputNode = engine.inputNode
            let inputFormat = inputNode.outputFormat(forBus: 0)
            vfLog("recorder: reconfiguring input format sr=\(inputFormat.sampleRate) ch=\(inputFormat.channelCount)")
            
            guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                vfLog("recorder: failed to recreate converter after configuration change")
                running = false
                return
            }
            self.converter = converter
            
            tapGenLock.lock(); tapGeneration += 1; let gen = tapGeneration; tapGenLock.unlock()
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
                self?.convertAndDeliver(buffer, generation: gen)
            }
            engine.prepare()
            try engine.start()
            vfLog("recorder: engine restarted successfully after configuration change")
        } catch {
            vfLog("recorder: failed to restart engine after configuration change: \(error)")
            running = false
        }
    }
}