import SwiftUI

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Root view
// ─────────────────────────────────────────────────────────────────────────────
struct ContentView: View {
    @StateObject private var audio = AudioManager()
    @State private var showTips   = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    headerView
                    bpmCircle
                    waveformView
                    rangeChip
                    confidenceRow
                    signalRow
                    sensitivityRow
                    if showTips { tipsCard }
                    controlRow
                    disclaimerView
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Fetal Heartbeat Monitor")
                    .font(.title3.bold())
                    .foregroundColor(.white)
                Text("Press mic firmly against abdomen · quiet room")
                    .font(.caption)
                    .foregroundColor(.gray)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if audio.isRecording {
                    Text(sessionLabel)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundColor(.green)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showTips.toggle() }
                } label: {
                    Label(showTips ? "Hide tips" : "Tips",
                          systemImage: showTips ? "xmark.circle" : "questionmark.circle")
                        .font(.caption)
                        .foregroundColor(.gray)
                }
            }
        }
    }

    // MARK: - BPM Circle

    private var bpmCircle: some View {
        ZStack {
            // Outer animated pulse ring
            Circle()
                .stroke(accentColor.opacity(0.18), lineWidth: 16)
                .frame(width: 214, height: 214)
                .scaleEffect(audio.isPeak ? 1.13 : 1.0)
                .opacity(audio.isPeak ? 1.0 : 0.3)
                .animation(.easeOut(duration: 0.2), value: audio.isPeak)

            // Background disk
            Circle()
                .fill(Color(white: 0.07))
                .frame(width: 198, height: 198)

            // Ring — opacity reflects confidence
            Circle()
                .stroke(accentColor, lineWidth: 3)
                .frame(width: 198, height: 198)
                .opacity(ringOpacity)
                .animation(.easeInOut(duration: 0.5), value: accentColor)

            // Content
            VStack(spacing: 2) {
                Text(bpmLabel)
                    .font(.system(size: 70, weight: .bold, design: .monospaced))
                    .foregroundColor(accentColor.opacity(ringOpacity))
                    .scaleEffect(audio.isPeak ? 1.06 : 1.0)
                    .animation(.easeOut(duration: 0.12), value: audio.isPeak)
                    .animation(.easeInOut(duration: 0.5), value: accentColor)

                Text("BPM")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.gray)

                statusLine
            }
        }
        .padding(.vertical, 4)
    }

    private var statusLine: some View {
        Group {
            if audio.isRecording {
                if audio.bpm == 0 {
                    Text("listening…")
                        .font(.caption2)
                        .foregroundColor(.gray.opacity(0.7))
                } else if audio.bpmConfidence < 0.35 {
                    Text("low confidence")
                        .font(.caption2)
                        .foregroundColor(.orange.opacity(0.8))
                } else {
                    Text(confidenceWord)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(confidenceColor.opacity(0.9))
                }
            } else {
                Text("stopped")
                    .font(.caption2)
                    .foregroundColor(.gray.opacity(0.5))
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Waveform

    private var waveformView: some View {
        WaveformView(samples: audio.waveformSamples, color: accentColor, isPeak: audio.isPeak)
            .frame(height: 88)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(white: 0.055))
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .stroke(Color(white: 0.13), lineWidth: 1))
            )
    }

    // MARK: - Range chip

    private var rangeChip: some View {
        HStack(spacing: 7) {
            if audio.bpm > 0 {
                Circle().fill(accentColor).frame(width: 7, height: 7)
                    .opacity(ringOpacity)
            }
            Text(rangeText)
                .font(.subheadline.weight(.medium))
                .foregroundColor(accentColor.opacity(ringOpacity))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(accentColor.opacity(0.10))
        .clipShape(Capsule())
        .animation(.easeInOut(duration: 0.4), value: accentColor)
    }

    // MARK: - Confidence row

    private var confidenceRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Rhythm Confidence", systemImage: "waveform.path.ecg")
                    .font(.caption).foregroundColor(.gray)
                Spacer()
                if audio.bpm > 0 {
                    Text(confidenceWord)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(confidenceColor)
                }
            }
            ProgressBar(value: audio.bpmConfidence,
                        gradient: [.red, .orange, .yellow, .green],
                        animDuration: 0.15)
        }
    }

    // MARK: - Signal row

    private var signalRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Signal  (20–600 Hz filtered band)", systemImage: "mic.fill")
                .font(.caption).foregroundColor(.gray)
            ProgressBar(value: Double(audio.signalStrength),
                        gradient: [.green, .yellow, .orange, .red],
                        animDuration: 0.08)
        }
    }

    // MARK: - Sensitivity slider

    private var sensitivityRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Sensitivity", systemImage: "slider.horizontal.3")
                    .font(.caption).foregroundColor(.gray)
                Spacer()
                Text(String(format: "%.0f×", audio.gainMultiplier))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundColor(.white)
            }
            Slider(value: $audio.gainMultiplier, in: 1...40, step: 1)
                .tint(.green)
        }
    }

    // MARK: - Tips card

    private var tipsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How to find the heartbeat")
                .font(.subheadline.bold()).foregroundColor(.white)

            tipRow("1", "Lie down. Place phone mic directly on skin 2 cm left of the navel.")
            tipRow("2", "Press firmly — no air gap between mic and skin.")
            tipRow("3", "Stay still. Breathe shallowly.")
            tipRow("4", "If nothing after 30 s, move 2 cm and try again.")
            tipRow("5", "Best after 24 weeks. Use a fetal Doppler for earlier.")

            Divider().background(Color(white:0.2))

            HStack(spacing: 6) {
                Image(systemName: "info.circle").foregroundColor(.yellow)
                Text("Maternal HR (60–100 BPM) may be detected. Fetal HR is 110–170 BPM.")
                    .font(.caption2).foregroundColor(.yellow.opacity(0.85))
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.07))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(white:0.15), lineWidth:1)))
    }

    private func tipRow(_ num: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(num)
                .font(.caption.bold()).foregroundColor(.green)
                .frame(width: 14, alignment: .center)
            Text(text)
                .font(.caption).foregroundColor(Color(white: 0.75))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Control

    private var controlRow: some View {
        Button {
            audio.isRecording ? audio.stopRecording() : audio.startRecording()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: audio.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                    .font(.title2)
                Text(audio.isRecording ? "Stop Monitoring" : "Start Monitoring")
                    .font(.headline)
            }
            .foregroundColor(.black)
            .padding(.horizontal, 40).padding(.vertical, 14)
            .background(audio.isRecording ? Color.red : Color.green)
            .clipShape(Capsule())
            .shadow(color: (audio.isRecording ? Color.red : Color.green).opacity(0.4),
                    radius: 10, x: 0, y: 4)
        }
        .padding(.top, 6)
    }

    // MARK: - Disclaimer

    private var disclaimerView: some View {
        Text("For educational / experimental use only.\nNot a medical device. Do not use for clinical decisions.")
            .font(.caption2)
            .multilineTextAlignment(.center)
            .foregroundColor(Color(white: 0.28))
            .padding(.bottom, 8)
    }

    // MARK: - Helpers

    private var accentColor: Color {
        guard audio.bpm > 0 else { return .gray }
        switch audio.bpm {
        case 110 ..< 170: return .green
        case 80  ..< 110, 170 ..< 190: return .yellow
        default: return .red
        }
    }

    // Opacity drops to 0.4 when confidence is low — signals "uncertain" to the user
    private var ringOpacity: Double {
        guard audio.bpm > 0 else { return 1 }
        return 0.4 + 0.6 * min(1, audio.bpmConfidence / 0.5)
    }

    private var bpmLabel: String {
        audio.bpm > 0 ? String(format: "%.0f", audio.bpm) : "---"
    }

    private var rangeText: String {
        guard audio.bpm > 0 else { return audio.isRecording ? "Listening…" : "Press Start" }
        switch audio.bpm {
        case 110 ..< 170: return "Fetal range  ·  110–170 BPM  ✓"
        case 80  ..< 110: return "Below fetal range  (maternal?)"
        case 170 ..< 190: return "Above fetal range"
        default:           return "Outside fetal range"
        }
    }

    private var confidenceWord: String {
        switch audio.bpmConfidence {
        case 0.70...: return "Stable"
        case 0.40...: return "Fair"
        case 0.12...: return "Weak"
        default:      return "Noisy"
        }
    }

    private var confidenceColor: Color {
        switch audio.bpmConfidence {
        case 0.70...: return .green
        case 0.40...: return .yellow
        default:      return .orange
        }
    }

    private var sessionLabel: String {
        let m = audio.sessionSeconds / 60
        let s = audio.sessionSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Waveform canvas
// ─────────────────────────────────────────────────────────────────────────────
struct WaveformView: View {
    let samples: [Float]
    let color:   Color
    let isPeak:  Bool

    var body: some View {
        Canvas { ctx, size in
            guard samples.count > 1 else { return }
            let w   = size.width
            let h   = size.height
            let mid = h / 2
            let xStep = w / CGFloat(samples.count - 1)

            let peak  = samples.map { abs($0) }.max() ?? 0
            let scale: CGFloat = peak > 0.0005
                ? min(CGFloat(1 / peak) * h * 0.28, h * 0.48)
                : h * 0.08

            // Center line
            var cl = Path()
            cl.move(to:    .init(x: 0, y: mid))
            cl.addLine(to: .init(x: w, y: mid))
            ctx.stroke(cl, with: .color(.white.opacity(0.07)), lineWidth: 1)

            // Waveform
            var path = Path()
            for (i, s) in samples.enumerated() {
                let x = CGFloat(i) * xStep
                let y = max(2, min(h - 2, mid - CGFloat(s) * scale))
                if i == 0 { path.move(to: .init(x: x, y: y)) }
                else       { path.addLine(to: .init(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(color.opacity(isPeak ? 1.0 : 0.85)),
                       style: .init(lineWidth: isPeak ? 2.0 : 1.5,
                                    lineCap: .round, lineJoin: .round))
        }
        .animation(.easeOut(duration: 0.1), value: isPeak)
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Reusable progress bar
// ─────────────────────────────────────────────────────────────────────────────
struct ProgressBar: View {
    let value: Double          // 0–1
    let gradient: [Color]
    let animDuration: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.13))
                RoundedRectangle(cornerRadius: 4)
                    .fill(LinearGradient(colors: gradient,
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(0, geo.size.width * CGFloat(value)))
                    .animation(.linear(duration: animDuration), value: value)
            }
        }
        .frame(height: 7)
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Preview
// ─────────────────────────────────────────────────────────────────────────────
#Preview {
    ContentView()
}
