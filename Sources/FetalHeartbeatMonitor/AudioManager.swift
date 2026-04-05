import Foundation
import AVFoundation
import Accelerate
import UIKit   // UIImpactFeedbackGenerator

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Biquad IIR filter (2nd-order, direct form I)
// Pure Swift — no C-style Accelerate calls that break across Xcode versions.
// Difference equation: y[n] = b0·x[n] + b1·x[n-1] + b2·x[n-2]
//                            - a1·y[n-1] - a2·y[n-2]
// ─────────────────────────────────────────────────────────────────────────────
struct Biquad {
    let b0, b1, b2, a1, a2: Float
    private var xn1: Float = 0, xn2: Float = 0
    private var yn1: Float = 0, yn2: Float = 0

    mutating func apply(_ input: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: input.count)
        for i in 0 ..< input.count {
            let x  = input[i]
            let y  = b0*x + b1*xn1 + b2*xn2 - a1*yn1 - a2*yn2
            out[i] = y
            xn2 = xn1;  xn1 = x
            yn2 = yn1;  yn1 = y
        }
        return out
    }

    mutating func reset() { xn1=0; xn2=0; yn1=0; yn2=0 }

    // ── Factory methods ───────────────────────────────────────────────────────

    /// 2nd-order Butterworth high-pass at fc Hz, sample rate fs Hz.
    static func highPass(fc: Double, fs: Double) -> Biquad {
        let k  = tan(.pi * fc / fs), k2 = k*k, sq = 2.0.squareRoot()
        let d  = 1.0 + sq*k + k2
        return Biquad(b0: Float(1/d),  b1: Float(-2/d), b2: Float(1/d),
                      a1: Float((2*k2-2)/d), a2: Float((1-sq*k+k2)/d))
    }

    /// 2nd-order Butterworth low-pass at fc Hz, sample rate fs Hz.
    static func lowPass(fc: Double, fs: Double) -> Biquad {
        let k  = tan(.pi * fc / fs), k2 = k*k, sq = 2.0.squareRoot()
        let d  = 1.0 + sq*k + k2
        let b0 = k2 / d
        return Biquad(b0: Float(b0), b1: Float(2*b0), b2: Float(b0),
                      a1: Float((2*k2-2)/d), a2: Float((1-sq*k+k2)/d))
    }

    /// 2nd-order IIR notch at f0 Hz with quality factor Q.
    /// Attenuation at f0 ≈ –∞ dB; ±1-octave rejection = –20·log10(Q/√2) dB.
    static func notch(f0: Double, fs: Double, Q: Double = 10.0) -> Biquad {
        let w0  = 2.0 * .pi * f0 / fs
        let alpha = sin(w0) / (2.0 * Q)
        let d  = 1.0 + alpha
        let cosW0 = cos(w0)
        return Biquad(b0: Float(1/d),        b1: Float(-2*cosW0/d),
                      b2: Float(1/d),        a1: Float(-2*cosW0/d),
                      a2: Float((1-alpha)/d))
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - AudioManager
// ─────────────────────────────────────────────────────────────────────────────
final class AudioManager: ObservableObject {

    // MARK: Published state (all updates dispatched to main thread)
    @Published var isRecording    = false
    @Published var bpm: Double    = 0
    @Published var bpmConfidence: Double = 0   // 0–1
    @Published var waveformSamples: [Float] = Array(repeating: 0, count: 300)
    @Published var isPeak         = false
    @Published var signalStrength: Float  = 0
    @Published var gainMultiplier: Float  = 20   // 1–40, user-adjustable
    @Published var sessionSeconds: Int    = 0    // elapsed recording time

    // MARK: Private — audio engine
    private let engine = AVAudioEngine()
    private static let kBufSize  = 2048        // AVAudioEngine tap buffer size
    private var sampleRate: Double = 44100.0

    // MARK: Private — filter chain (re-created each session)
    // Order: HP(20Hz) → Notch(50Hz) → Notch(60Hz) → LP(600Hz)
    private var fHP  = Biquad.highPass(fc: 20,  fs: 44100)
    private var fN50 = Biquad.notch(f0: 50,  fs: 44100, Q: 10)
    private var fN60 = Biquad.notch(f0: 60,  fs: 44100, Q: 10)
    private var fLP  = Biquad.lowPass(fc: 600, fs: 44100)

    // MARK: Private — envelope & baseline
    private var smoothedRMS: Float   = 0
    private var baselineRMS: Float   = 0.0001
    private let kAttack:  Float      = 0.80
    private let kRelease: Float      = 0.06
    private let kBaselineAlpha: Float = 0.003   // adapts in ~15 s

    // MARK: Private — peak detection (refractory-period state machine)
    // After each detected peak we enter a dead-time of kMinPeakInterval seconds
    // during which rising-edge crossings are ignored.  This prevents the
    // "envelope stays above threshold forever" failure mode.
    private var lastPeakTime: TimeInterval = 0
    private var inRefractory = false
    private let kMinPeakInterval: TimeInterval = 0.27   // ~220 BPM ceiling
    private let kMaxPeakInterval: TimeInterval = 2.0    // ~30  BPM floor
    private let kThresholdMult:   Float        = 1.8
    private var peakTimestamps: [TimeInterval] = []
    private let kMaxPeaks = 16

    // MARK: Private — autocorrelation BPM (backup estimator, updated every 3 s)
    private var envelopeHistory: [Float] = []          // rolling ~15-s window
    private var acorrCounter = 0                        // buffer call counter
    private let kAcorrEveryN = 65                       // ~3 s at 21.5 calls/s
    private let kAcorrWindowN = 322                     // ~15 s of history
    private var acorrBPM:  Double = 0
    private var acorrConf: Double = 0

    // MARK: Private — session timer
    private var sessionTimer: Timer?

    // MARK: - Session control

    func startRecording() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
        } catch {
            print("AVAudioSession: \(error)"); return
        }

        let inputNode = engine.inputNode
        let format    = inputNode.outputFormat(forBus: 0)
        sampleRate    = format.sampleRate

        // Build filter chain from actual device sample rate
        fHP  = .highPass(fc: 20,   fs: sampleRate)
        fN50 = .notch(f0: 50,   fs: sampleRate, Q: 10)
        fN60 = .notch(f0: 60,   fs: sampleRate, Q: 10)
        fLP  = .lowPass(fc: 600, fs: sampleRate)

        inputNode.installTap(onBus: 0,
                             bufferSize: AVAudioFrameCount(AudioManager.kBufSize),
                             format: format) { [weak self] buf, _ in
            self?.process(buffer: buf)
        }

        do {
            try engine.start()
        } catch {
            print("AudioEngine: \(error)"); return
        }

        DispatchQueue.main.async {
            self.isRecording   = true
            self.sessionSeconds = 0
            self.sessionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.sessionSeconds += 1
            }
        }
    }

    func stopRecording() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false)

        DispatchQueue.main.async {
            self.sessionTimer?.invalidate(); self.sessionTimer = nil
            self.isRecording     = false
            self.bpm             = 0
            self.bpmConfidence   = 0
            self.signalStrength  = 0
            self.waveformSamples = Array(repeating: 0, count: 300)
        }
        resetDSPState()
    }

    private func resetDSPState() {
        smoothedRMS = 0; baselineRMS = 0.0001
        inRefractory = false; lastPeakTime = 0
        peakTimestamps.removeAll()
        envelopeHistory.removeAll()
        acorrCounter = 0; acorrBPM = 0; acorrConf = 0
        fHP.reset(); fN50.reset(); fN60.reset(); fLP.reset()
    }

    // MARK: - DSP pipeline (called on AVAudioEngine real-time thread)

    private func process(buffer: AVAudioPCMBuffer) {
        guard let raw = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }

        // ── 1. Copy + amplify ─────────────────────────────────────────────────
        let gain = gainMultiplier   // read once (single Float, safe across threads)
        var samples = [Float](repeating: 0, count: count)
        // vDSP.multiply is a safe Swift API (no stride arguments)
        samples = vDSP.multiply(gain, Array(UnsafeBufferPointer(start: raw, count: count)))

        // ── 2. Filter chain: HP → Notch50 → Notch60 → LP ─────────────────────
        let filtered = fLP.apply(fN60.apply(fN50.apply(fHP.apply(samples))))
        //              ↑ Pure Swift biquad — compiles on any Xcode/Swift version

        // ── 3. Per-buffer RMS on filtered signal (vDSP Swift overlay) ─────────
        let rms = vDSP.rootMeanSquare(filtered)

        // ── 4. Fast-attack / slow-release envelope follower ───────────────────
        smoothedRMS = rms > smoothedRMS
            ? kAttack  * rms + (1 - kAttack)  * smoothedRMS
            : kRelease * rms + (1 - kRelease) * smoothedRMS

        // ── 5. Adaptive noise floor ───────────────────────────────────────────
        baselineRMS = kBaselineAlpha * smoothedRMS + (1 - kBaselineAlpha) * baselineRMS
        baselineRMS = max(baselineRMS, 0.00005)

        // ── 6. Refractory-period peak detector ────────────────────────────────
        let now       = Date().timeIntervalSince1970
        let threshold = baselineRMS * kThresholdMult
        var detectedPeak = false

        // Exit refractory after minimum interval has elapsed
        if inRefractory && (now - lastPeakTime) >= kMinPeakInterval {
            inRefractory = false
        }

        if !inRefractory && smoothedRMS > threshold {
            let elapsed = lastPeakTime > 0 ? (now - lastPeakTime) : kMaxPeakInterval
            if elapsed >= kMinPeakInterval && elapsed <= kMaxPeakInterval {
                // Valid beat within physiological range
                lastPeakTime = now
                inRefractory = true
                peakTimestamps.append(now)
                if peakTimestamps.count > kMaxPeaks { peakTimestamps.removeFirst() }
                detectedPeak = true
            } else if elapsed > kMaxPeakInterval {
                // Too long a gap — reset history, treat this as the first beat
                lastPeakTime = now
                inRefractory = true
                peakTimestamps.removeAll()
            }
        }

        // ── 7. Rolling envelope history for autocorrelation ───────────────────
        envelopeHistory.append(smoothedRMS)
        if envelopeHistory.count > kAcorrWindowN {
            envelopeHistory.removeFirst()
        }

        // ── 8. Autocorrelation BPM (sub-harmonic-aware, runs every ~3 s) ──────
        acorrCounter += 1
        if acorrCounter >= kAcorrEveryN {
            acorrCounter = 0
            let (acBPM, acConf) = autocorrBPM(from: envelopeHistory,
                                              envRate: sampleRate / Double(AudioManager.kBufSize))
            acorrBPM  = acBPM
            acorrConf = acConf
        }

        // ── 9. BPM + confidence from peak timestamps ───────────────────────────
        let (pdBPM, pdConf) = peakDetectionBPM()

        // Combine: prefer peak detection (more precise) when confident;
        //          fall back to autocorrelation when signal is weak.
        let finalBPM:  Double
        let finalConf: Double
        if pdConf >= 0.4 {
            finalBPM  = pdBPM
            finalConf = pdConf
        } else if acorrConf > 0.15 && acorrBPM > 0 {
            finalBPM  = acorrBPM
            finalConf = acorrConf * 0.7  // slightly discount ACF confidence
        } else {
            finalBPM  = pdBPM > 0 ? pdBPM : acorrBPM
            finalConf = max(pdConf, acorrConf * 0.5)
        }

        // ── 10. Waveform display (downsample filtered signal) ──────────────────
        let step = max(1, count / 20)
        var display = [Float](); display.reserveCapacity(count / step + 1)
        stride(from: 0, to: count, by: step).forEach { display.append(filtered[$0]) }

        let strength = min(smoothedRMS / max(baselineRMS * 8, 0.00005), 1.0)

        // ── 11. Push to UI (main thread) ───────────────────────────────────────
        let hapticFired = detectedPeak
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            self.waveformSamples.append(contentsOf: display)
            let excess = self.waveformSamples.count - 300
            if excess > 0 { self.waveformSamples.removeFirst(excess) }

            self.signalStrength = strength

            // Only update displayed BPM when we have a credible estimate
            if finalBPM > 0 && finalConf >= 0.12 {
                self.bpm = finalBPM
            } else if finalConf < 0.05 {
                self.bpm = 0   // clear stale reading
            }
            self.bpmConfidence = finalConf

            if hapticFired {
                self.isPeak = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    self.isPeak = false
                }
            }
        }
    }

    // MARK: - BPM estimators

    /// Median inter-peak interval → BPM, plus coefficient-of-variation confidence.
    private func peakDetectionBPM() -> (Double, Double) {
        guard peakTimestamps.count >= 4 else { return (0, 0) }

        var intervals = [Double]()
        for i in 1 ..< peakTimestamps.count {
            let dt = peakTimestamps[i] - peakTimestamps[i-1]
            if dt >= kMinPeakInterval && dt <= kMaxPeakInterval {
                intervals.append(dt)
            }
        }
        guard intervals.count >= 3 else { return (0, 0) }

        let sorted = intervals.sorted()
        let median  = sorted.count % 2 == 0
            ? (sorted[sorted.count/2 - 1] + sorted[sorted.count/2]) / 2
            : sorted[sorted.count/2]
        let mean    = intervals.reduce(0,+) / Double(intervals.count)
        let variance = intervals.map { pow($0 - mean, 2) }.reduce(0,+) / Double(intervals.count)
        let cv      = variance.squareRoot() / mean
        let conf    = max(0, min(1, 1.0 - cv / 0.25))

        return (60.0 / median, conf)
    }

    /// Autocorrelation of the RMS envelope sequence → BPM.
    /// Uses parabolic interpolation and sub-harmonic rejection.
    private func autocorrBPM(from envelope: [Float], envRate: Double) -> (Double, Double) {
        let N = envelope.count
        guard N >= 30 else { return (0, 0) }

        let mean = envelope.reduce(0, +) / Float(N)
        let c    = envelope.map { $0 - mean }

        let r0 = c.reduce(0) { $0 + $1*$1 } / Float(N)
        guard r0 > 1e-14 else { return (0, 0) }

        // Lag range: 220 BPM → 0.27s → lagMin; 43 BPM → 1.4s → lagMax
        let lagMin = max(1, Int(0.27 * envRate))
        let lagMax = min(Int(1.4  * envRate), N / 3)
        guard lagMin < lagMax else { return (0, 0) }

        var acf = [Float](repeating: 0, count: lagMax - lagMin + 1)
        for (idx, k) in (lagMin ... lagMax).enumerated() {
            var sum: Float = 0
            for i in 0 ..< (N - k) { sum += c[i] * c[i + k] }
            acf[idx] = (sum / Float(N - k)) / r0
        }

        // Global peak
        guard let bestIdx = acf.indices.max(by: { acf[$0] < acf[$1] }) else { return (0, 0) }
        var bestLag  = Float(bestIdx + lagMin)
        let bestVal  = acf[bestIdx]

        // Parabolic interpolation for sub-sample accuracy
        if bestIdx > 0 && bestIdx < acf.count - 1 {
            let y0 = acf[bestIdx-1], y1 = acf[bestIdx], y2 = acf[bestIdx+1]
            let denom = 2 * (2*y1 - y0 - y2)
            if denom != 0 { bestLag += (y2 - y0) / denom }
        }

        // Sub-harmonic rejection: if half or third the lag also has a
        // comparable peak, the shorter period is the true fundamental.
        for divisor in [2, 3] {
            let shorter = Int(round(Double(bestLag) / Double(divisor)))
            if shorter >= lagMin && shorter <= lagMax {
                let idx = shorter - lagMin
                if idx < acf.count && acf[idx] >= 0.40 * bestVal {
                    bestLag = Float(shorter)
                    break
                }
            }
        }

        let period = Double(bestLag) / envRate
        let bpm    = 60.0 / period
        guard (40 ... 220).contains(Int(bpm)) else { return (0, 0) }
        return (bpm, Double(max(0, bestVal)))
    }
}
