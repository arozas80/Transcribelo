import SwiftUI
import AppKit

/// Floating HUD window that displays the recording/transcribing status.
/// It uses a borderless, non-activating panel style so it floats above all other apps
/// without taking focus away from the active text cursor.
final class RecordingIndicatorWindow: NSPanel {
    init(state: AppState) {
        let view = RecordingIndicatorView(state: state)
        let hostingView = NSHostingView(rootView: view)
        
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 250, height: 54),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        
        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.contentView = hostingView
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.hidesOnDeactivate = false
        
        // Allows the user to drag the capsule around the screen by holding down and dragging any background part.
        self.isMovableByWindowBackground = true
        
        // Position at the bottom-center of the main screen.
        if let screen = NSScreen.main {
            let screenRect = screen.visibleFrame
            let windowWidth: CGFloat = 250
            let windowHeight: CGFloat = 54
            let x = screenRect.origin.x + (screenRect.size.width - windowWidth) / 2
            let y = screenRect.origin.y + 70 // Floats 70pt above the bottom edge / dock
            self.setFrame(NSRect(x: x, y: y, width: windowWidth, height: windowHeight), display: true)
        }
    }
}

/// The SwiftUI view rendered inside the floating HUD capsule.
struct RecordingIndicatorView: View {
    @ObservedObject var state: AppState
    
    var body: some View {
        HStack(spacing: 14) {
            // Cancel button (X)
            Button(action: { state.cancel() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(red: 1.0, green: 0.35, blue: 0.35))
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(Color(red: 1.0, green: 0.2, blue: 0.2).opacity(0.15))
                    )
                    .overlay(
                        Circle()
                            .stroke(Color(red: 1.0, green: 0.2, blue: 0.2).opacity(0.25), lineWidth: 0.5)
                    )
            }
            .buttonStyle(.plain)
            .help("Cancelar y descartar dictado")
            
            Spacer()
            
            // Live/animated soundwave visualizer
            WaveformVisualizer(
                volume: state.currentVolume,
                isTranscribing: state.status == .transcribing
            )
            
            Spacer()
            
            // Confirm/Stop button (Checkmark)
            Button(action: { state.stop() }) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0.05, green: 0.75, blue: 0.45), Color(red: 0.0, green: 0.6, blue: 0.35)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .shadow(color: Color(red: 0.0, green: 0.7, blue: 0.4).opacity(0.3), radius: 4, x: 0, y: 2)
            }
            .buttonStyle(.plain)
            .help("Detener y transcribir")
        }
        .padding(.horizontal, 14)
        .frame(width: 250, height: 54)
        .background(
            ZStack {
                // Blur effect and premium gradient background
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.08, green: 0.07, blue: 0.16).opacity(0.92),
                                Color(red: 0.03, green: 0.02, blue: 0.07).opacity(0.96)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                
                // Subtle colored background glow
                Capsule()
                    .fill(
                        RadialGradient(
                            colors: [
                                state.status == .transcribing ? Color.cyan.opacity(0.12) : Color.purple.opacity(0.12),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: 100
                        )
                    )
                
                // Premium border highlight
                Capsule()
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.25),
                                Color.white.opacity(0.06),
                                Color.purple.opacity(0.15)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
        )
        .shadow(color: Color.black.opacity(0.5), radius: 10, x: 0, y: 5)
    }
}

/// Visualizer component that draws a series of vertical bars responding to audio volume.
struct WaveformVisualizer: View {
    let volume: Float
    let isTranscribing: Bool
    
    @State private var phase: CGFloat = 0
    private let timer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    
    private let barCount = 11 // Slightly more bars for a richer visual look
    
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<barCount, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(
                        LinearGradient(
                            colors: isTranscribing 
                                ? [Color.cyan, Color.blue] 
                                : [Color(red: 0.65, green: 0.45, blue: 1.0), Color(red: 0.3, green: 0.6, blue: 1.0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 3, height: barHeight(for: index))
                    .animation(.interactiveSpring(response: 0.12, dampingFraction: 0.55), value: volume)
            }
        }
        .frame(height: 28)
        .onReceive(timer) { _ in
            if isTranscribing {
                phase += 0.4
            }
        }
    }
    
    private func barHeight(for index: Int) -> CGFloat {
        if isTranscribing {
            // Pulses with a moving sine wave to show background transcription processing.
            let normalizedIndex = CGFloat(index) / CGFloat(barCount - 1)
            let sine = sin(normalizedIndex * .pi * 2.0 - phase)
            return 8 + 14 * CGFloat((sine + 1.0) / 2.0)
        } else {
            // Reactive real-time level based on microphone input.
            // Uses a bell curve so middle bars bounce higher than edges.
            let bellCurve: [CGFloat] = [0.25, 0.45, 0.65, 0.85, 1.0, 1.0, 1.0, 0.85, 0.65, 0.45, 0.25]
            let multiplier = bellCurve[safe: index] ?? 0.5
            
            // Map typical RMS values (0.0 to 0.12) to a 0.0 to 1.0 scale.
            let normVol = CGFloat(min(max(volume * 10.0, 0), 1))
            let extraHeight = 20.0 * normVol * multiplier
            
            // Jitter to make it look active even when silent.
            let jitter = volume < 0.001 ? CGFloat.random(in: 0...2) : 0
            
            return max(4, 4 + extraHeight + jitter)
        }
    }
}

fileprivate extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
