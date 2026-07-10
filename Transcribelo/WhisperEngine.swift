import Foundation

/// Thin Swift wrapper around the whisper.cpp C API (bridged via Transcribelo-Bridging-Header.h).
/// All inference runs synchronously and is meant to be called from a background queue.
final class WhisperEngine {
    private var ctx: OpaquePointer?
    private let useGPU: Bool

    init?(modelPath: String, useGPU: Bool = true) {
        self.useGPU = useGPU
        var cparams = whisper_context_default_params()
        cparams.use_gpu = useGPU
        cparams.flash_attn = false
        guard let c = modelPath.withCString({ whisper_init_from_file_with_params($0, cparams) }) else {
            return nil
        }
        ctx = c
    }

    deinit {
        if let ctx = ctx { whisper_free(ctx) }
    }

    var isLoaded: Bool { ctx != nil }

    /// Transcribe a chunk of 16 kHz mono Float32 PCM. Returns cleaned text.
    /// - Parameters:
    ///   - language: "auto" or a code like "es"/"en".
    ///   - prompt: optional previous text used as decoder context (may be nil).
    func transcribe(_ samples: [Float], language: String, prompt: String? = nil) -> String {
        guard let ctx = ctx, !samples.isEmpty else { return "" }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(max(4, ProcessInfo.processInfo.activeProcessorCount))
        params.translate = false
        params.no_context = true
        params.no_timestamps = true
        // Force a single segment per VAD chunk. Our chunks are ≤12 s, well inside
        // one 30-s whisper segment window (WHISPER_CHUNK_SIZE=30), so the whole
        // chunk is transcribed as one segment with no quality loss. This removes
        // the multi-segment nested-suffix repetition loop that concatenating all
        // segments in runInference() produced. (single_segment sets seek_delta =
        // 100*WHISPER_CHUNK_SIZE in whisper.cpp, so the segment loop exits after 1.)
        params.single_segment = true
        // Hard cap on tokens per segment to bound runaway within-segment decode
        // loops (greedy @ T=0 can still get stuck repeating tokens even with one
        // segment). Generous vs. whisper-small ES/EN rates (~15-25 tok/s): at
        // 40 tok/s a 12 s chunk → 480 tokens (~2x headroom), so normal speech is
        // never truncated. max(64,...) protects very short chunks; min(512,...)
        // is a hard ceiling that only binds if maxChunkSeconds is raised above ~12.8 s.
        params.max_tokens = Int32(max(64, min(512, Int(Double(samples.count) / 16000.0 * 40))))
        params.print_special = false
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.suppress_blank = true
        params.suppress_nst = true
        params.temperature = 0.0
        params.max_initial_ts = 1.0
        params.length_penalty = -1.0
        params.no_speech_thold = 0.6
        // language == "auto" already triggers auto-detection in whisper.cpp.
        params.detect_language = false

        return language.withCString { langPtr -> String in
            params.language = langPtr
            if let prompt = prompt, !prompt.isEmpty {
                return prompt.withCString { pPtr -> String in
                    params.initial_prompt = pPtr
                    return self.runInference(ctx: ctx, params: params, samples: samples)
                }
            } else {
                params.initial_prompt = nil
                return self.runInference(ctx: ctx, params: params, samples: samples)
            }
        }
    }

    private func runInference(ctx: OpaquePointer, params: whisper_full_params, samples: [Float]) -> String {
        let status = samples.withUnsafeBufferPointer { buf -> Int32 in
            whisper_full(ctx, params, buf.baseAddress, Int32(buf.count))
        }
        guard status == 0 else { return "" }

        let nSegments = whisper_full_n_segments(ctx)
        var text = ""
        for i in 0..<Int(nSegments) {
            if let segPtr = whisper_full_get_segment_text(ctx, Int32(i)) {
                text += String(cString: segPtr)
            }
        }
        let cleaned = text.replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return WhisperEngine.collapseTrailingRepetition(cleaned)
    }

    // MARK: - Repetition post-filter

    /// Collapse trailing *consecutive* repetition of a short phrase — the signature
    /// of a within-segment greedy decode loop (e.g. "pasa eso pasa eso pasa eso").
    /// Only a TRAILING, CONSECUTIVE run is touched, so mid-utterance emphatic
    /// repetition ("go go go") is preserved. This does NOT defend the cross-segment
    /// nested-suffix pattern (single_segment=true prevents that); it only cleans
    /// residual within-segment token loops that single_segment cannot stop.
    ///
    /// Thresholds (tunable):
    ///   - 1-word phrase: collapse at >= 4 reps  (keeps "no no no", "go go go")
    ///   - 2..6-word phrase: collapse at >= 3 reps
    /// No-match → return the string unchanged (no whitespace-normalization side
    /// effect). Match → rejoin kept words with single spaces. Safe for whisper
    /// output, which attaches punctuation to words, so split()/join preserves
    /// "pasa eso." intact.
    private static func collapseTrailingRepetition(_ text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 3 else { return text }

        var bestRemove = 0
        var bestKeep = words.count
        let upper = min(6, words.count / 2)
        for L in 1...upper {
            let threshold = (L == 1) ? 4 : 3
            let P = Array(words.suffix(L))
            var reps = 0
            var i = words.count
            while i >= L {
                let segStart = i - L
                var match = true
                for k in 0..<L {
                    if words[segStart + k] != P[k] { match = false; break }
                }
                if !match { break }
                reps += 1
                i -= L
            }
            let remove = L * (reps - 1)
            if reps >= threshold && remove > bestRemove {
                bestRemove = remove
                bestKeep = words.count - remove
            }
        }

        guard bestRemove > 0 else { return text }   // sin match → string intacto (sin normalizar)
        return words[0..<bestKeep].joined(separator: " ")
    }
}