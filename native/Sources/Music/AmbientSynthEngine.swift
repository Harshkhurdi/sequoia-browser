import AVFoundation
import Foundation
import Synchronization

// MARK: - Lock-Free Real-Time Audio Transfer Structures

/// Lock-free atomic parameter block shared between `@MainActor` UI control and CoreAudio's real-time render thread.
/// Uses Swift 6 `Synchronization.Atomic<UInt64>` / `Atomic<UInt32>` exclusively (zero locks, zero heap allocations).
private final class LockFreeSynthParameters: Sendable {
    private let freq0: Atomic<UInt64>
    private let freq1: Atomic<UInt64>
    private let freq2: Atomic<UInt64>
    private let freq3: Atomic<UInt64>
    private let targetMasterGain: Atomic<UInt64>
    private let activeFlag: Atomic<UInt32>

    init(preset: AmbientPreset) {
        let chord = Self.normalizedFourVoices(from: preset.chordHz)
        self.freq0 = Atomic<UInt64>(chord.0.bitPattern)
        self.freq1 = Atomic<UInt64>(chord.1.bitPattern)
        self.freq2 = Atomic<UInt64>(chord.2.bitPattern)
        self.freq3 = Atomic<UInt64>(chord.3.bitPattern)
        self.targetMasterGain = Atomic<UInt64>(Double(0.0).bitPattern)
        self.activeFlag = Atomic<UInt32>(0)
    }

    static func normalizedFourVoices(from chordHz: [Double]) -> (Double, Double, Double, Double) {
        let fallback: (Double, Double, Double, Double) = (146.83, 220.0, 277.18, 329.63)
        func safeFreq(_ index: Int, default defaultValue: Double) -> Double {
            guard index < chordHz.count else { return defaultValue }
            let val = chordHz[index]
            return (val.isFinite && !val.isNaN && val >= 20.0 && val <= 8000.0) ? val : defaultValue
        }
        return (
            safeFreq(0, default: fallback.0),
            safeFreq(1, default: fallback.1),
            safeFreq(2, default: fallback.2),
            safeFreq(3, default: fallback.3)
        )
    }

    func storePreset(_ preset: AmbientPreset) {
        let chord = Self.normalizedFourVoices(from: preset.chordHz)
        freq0.store(chord.0.bitPattern, ordering: .relaxed)
        freq1.store(chord.1.bitPattern, ordering: .relaxed)
        freq2.store(chord.2.bitPattern, ordering: .relaxed)
        freq3.store(chord.3.bitPattern, ordering: .relaxed)
    }

    func storeTargetMasterGain(_ gain: Double) {
        let safe = (gain.isFinite && !gain.isNaN) ? max(0.0, min(0.5, gain)) : 0.0
        targetMasterGain.store(safe.bitPattern, ordering: .relaxed)
    }

    func storeActive(_ active: Bool) {
        activeFlag.store(active ? 1 : 0, ordering: .relaxed)
    }

    nonisolated func loadFrequencies() -> (Double, Double, Double, Double) {
        (
            Double(bitPattern: freq0.load(ordering: .relaxed)),
            Double(bitPattern: freq1.load(ordering: .relaxed)),
            Double(bitPattern: freq2.load(ordering: .relaxed)),
            Double(bitPattern: freq3.load(ordering: .relaxed))
        )
    }

    nonisolated func loadTargetMasterGain() -> Double {
        Double(bitPattern: targetMasterGain.load(ordering: .relaxed))
    }

    nonisolated func loadIsActive() -> Bool {
        activeFlag.load(ordering: .relaxed) != 0
    }
}

/// Fixed-layout, trivial value-type DSP state owned exclusively by the audio render thread
/// (or synchronous test render invocation when hardware output is disabled).
public struct AmbientDSPState: Sendable {
    public var phase0: Double = 0
    public var phase1: Double = 0
    public var phase2: Double = 0
    public var phase3: Double = 0
    public var currentFreq0: Double = 146.83
    public var currentFreq1: Double = 220.0
    public var currentFreq2: Double = 277.18
    public var currentFreq3: Double = 329.63
    public var currentMasterGain: Double = 0
    public var lowpassLeft: Double = 0
    public var lowpassRight: Double = 0
    public var isInitialized: Bool = false

    public init() {}
}

/// Preallocated heap cell for `AmbientDSPState` so the real-time render callback performs zero allocations.
private final class PreallocatedDSPBox: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<AmbientDSPState>

    init(initialPreset: AmbientPreset) {
        let ptr = UnsafeMutablePointer<AmbientDSPState>.allocate(capacity: 1)
        var state = AmbientDSPState()
        let chord = LockFreeSynthParameters.normalizedFourVoices(from: initialPreset.chordHz)
        state.currentFreq0 = chord.0
        state.currentFreq1 = chord.1
        state.currentFreq2 = chord.2
        state.currentFreq3 = chord.3
        state.isInitialized = true
        ptr.initialize(to: state)
        self.pointer = ptr
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }
}

// MARK: - Real-Time Offline Ambient Synth Engine

/// Pure Apple `AVAudioEngine` + `AVAudioSourceNode` 4-voice ambient focus pad synthesizer.
///
/// Faithfully matches `src/lib/audioSynth.ts`:
/// - Voice 0: pure sine (`0.28` gain)
/// - Voices 1..3: warm triangle (`0.14` gain each)
/// - Analog glass pad detune: `(idx - 1.5) * 3.5` cents
/// - 1st-order lowpass filter at `620 Hz`
/// - Click-free `~140 ms` exponential fade-in / fade-out and `~40 ms` frequency glide
/// - Strictly lock-free, allocation-free, Objective-C-free real-time render callback
@MainActor
public final class AmbientSynthEngine {
    /// Precomputed detune ratios for `(idx - 1.5) * 3.5` cents (`idx = 0, 1, 2, 3`).
    nonisolated private static let detuneRatio0: Double = pow(2.0, -5.25 / 1200.0)
    nonisolated private static let detuneRatio1: Double = pow(2.0, -1.75 / 1200.0)
    nonisolated private static let detuneRatio2: Double = pow(2.0, 1.75 / 1200.0)
    nonisolated private static let detuneRatio3: Double = pow(2.0, 5.25 / 1200.0)
    nonisolated private static let lowpassCutoffHz: Double = 620.0
    nonisolated private static let gainTimeConstantSeconds: Double = 0.14
    nonisolated private static let frequencyGlideTimeConstantSeconds: Double = 0.04
    nonisolated private static let masterGainScale: Double = 0.12

    public let isAudioHardwareEnabled: Bool
    public private(set) var currentPreset: AmbientPreset
    public private(set) var isEngineRunning: Bool = false
    public private(set) var lastErrorMessage: String?

    private let parameters: LockFreeSynthParameters
    private let dspBox: PreallocatedDSPBox
    private var audioEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var idlePauseTask: Task<Void, Never>?

    public init(
        initialPreset: AmbientPreset = AmbientPreset.allPresets[0],
        enableAudioHardware: Bool = true
    ) {
        self.isAudioHardwareEnabled = enableAudioHardware
        self.currentPreset = initialPreset
        self.parameters = LockFreeSynthParameters(preset: initialPreset)
        self.dspBox = PreallocatedDSPBox(initialPreset: initialPreset)
    }

    /// Synchronizes synthesizer preset, playback state, volume (`0...1`), and mute atomically.
    public func sync(preset: AmbientPreset, isPlaying: Bool, volume: Double, isMuted: Bool) {
        currentPreset = preset
        parameters.storePreset(preset)
        parameters.storeActive(isPlaying)

        let clampedVolume = (volume.isFinite && !volume.isNaN) ? max(0.0, min(1.0, volume)) : 0.0
        let targetGain = (isPlaying && !isMuted) ? (clampedVolume * Self.masterGainScale) : 0.0
        parameters.storeTargetMasterGain(targetGain)

        if isPlaying {
            idlePauseTask?.cancel()
            idlePauseTask = nil
            lastErrorMessage = nil

            guard isAudioHardwareEnabled else {
                isEngineRunning = true
                return
            }

            startAudioEngineIfNeeded()
        } else {
            guard isAudioHardwareEnabled else {
                isEngineRunning = false
                return
            }
            scheduleIdleEnginePause()
        }
    }

    /// Immediately mutes target gain and stops the audio engine cleanly.
    public func stop() {
        idlePauseTask?.cancel()
        idlePauseTask = nil
        parameters.storeActive(false)
        parameters.storeTargetMasterGain(0.0)

        if let engine = audioEngine, engine.isRunning {
            engine.pause()
        }
        isEngineRunning = false
    }

    /// Tears down `AVAudioEngine` and detaches the `AVAudioSourceNode`. Safe to call multiple times.
    public func shutdown() {
        idlePauseTask?.cancel()
        idlePauseTask = nil
        parameters.storeActive(false)
        parameters.storeTargetMasterGain(0.0)

        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            if let node = sourceNode {
                engine.detach(node)
            }
            engine.reset()
        }
        sourceNode = nil
        audioEngine = nil
        isEngineRunning = false
    }

    /// Pure deterministic stereo DSP render entry point used directly by unit tests (and sharing the exact
    /// lock-free implementation invoked inside the `AVAudioSourceNode` render callback).
    public func renderFrames(
        frameCount: Int,
        sampleRate: Double = 44_100.0,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        guard frameCount > 0 else { return }
        Self.renderDSP(
            frameCount: frameCount,
            sampleRate: sampleRate,
            parameters: parameters,
            state: dspBox.pointer,
            left: left,
            right: right
        )
    }

    // MARK: - CoreAudio Hardware Setup

    private func startAudioEngineIfNeeded() {
        if audioEngine == nil {
            configureAudioGraph()
        }
        guard let engine = audioEngine else {
            isEngineRunning = false
            return
        }
        if engine.isRunning {
            isEngineRunning = true
            return
        }
        do {
            try engine.start()
            isEngineRunning = true
            lastErrorMessage = nil
        } catch {
            isEngineRunning = false
            lastErrorMessage = "Ambient audio output is unavailable on this Mac."
        }
    }

    private func configureAudioGraph() {
        let engine = AVAudioEngine()
        let mainMixer = engine.mainMixerNode
        let outputFormat = mainMixer.outputFormat(forBus: 0)
        let sampleRate = outputFormat.sampleRate > 0 ? outputFormat.sampleRate : 44_100.0
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ) else {
            lastErrorMessage = "Could not initialize ambient audio format."
            return
        }

        let capturedParams = parameters
        let capturedBox = dspBox
        let capturedSampleRate = format.sampleRate

        // STRICT REAL-TIME CALLBACK:
        // Zero locks, zero heap allocations, zero Objective-C messaging, zero Swift Array mutations, zero actor hops.
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let count = Int(frameCount)
            guard count > 0,
                  buffers.count >= 1,
                  let leftPtr = buffers[0].mData?.assumingMemoryBound(to: Float.self)
            else {
                return noErr
            }

            if buffers.count >= 2,
               let rightPtr = buffers[1].mData?.assumingMemoryBound(to: Float.self)
            {
                AmbientSynthEngine.renderDSP(
                    frameCount: count,
                    sampleRate: capturedSampleRate,
                    parameters: capturedParams,
                    state: capturedBox.pointer,
                    left: leftPtr,
                    right: rightPtr
                )
            } else {
                AmbientSynthEngine.renderDSP(
                    frameCount: count,
                    sampleRate: capturedSampleRate,
                    parameters: capturedParams,
                    state: capturedBox.pointer,
                    left: leftPtr,
                    right: leftPtr
                )
            }
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: mainMixer, format: format)
        engine.prepare()

        self.audioEngine = engine
        self.sourceNode = node
    }

    private func scheduleIdleEnginePause() {
        idlePauseTask?.cancel()
        idlePauseTask = Task { @MainActor [weak self] in
            // Allow ~650ms (> 4.5 time constants of the 140ms fade-out) before pausing audio hardware.
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            guard !self.parameters.loadIsActive() else { return }
            if let engine = self.audioEngine, engine.isRunning {
                engine.pause()
            }
            self.isEngineRunning = false
        }
    }

    // MARK: - Pure Real-Time Lock-Free DSP Kernel

    @inline(__always)
    nonisolated private static func triangleWave(phase: Double) -> Double {
        let shifted = phase - 0.5
        return 4.0 * (shifted < 0 ? -shifted : shifted) - 1.0
    }

    @inline(__always)
    nonisolated private static func wrapPhase(_ phase: Double) -> Double {
        var p = phase
        if p >= 1.0 {
            p -= floor(p)
        } else if p < 0.0 {
            p -= floor(p)
        }
        return p
    }

    /// Real-time safe stereo DSP loop. Touches only atomic loads and preallocated scalar `AmbientDSPState`.
    nonisolated private static func renderDSP(
        frameCount: Int,
        sampleRate: Double,
        parameters: LockFreeSynthParameters,
        state: UnsafeMutablePointer<AmbientDSPState>,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        let safeRate = (sampleRate.isFinite && sampleRate >= 8_000.0) ? sampleRate : 44_100.0
        let invSampleRate = 1.0 / safeRate
        let twoPi = 2.0 * Double.pi

        let (targetFreq0, targetFreq1, targetFreq2, targetFreq3) = parameters.loadFrequencies()
        let targetGain = parameters.loadTargetMasterGain()

        let gainAlpha = 1.0 - exp(-invSampleRate / gainTimeConstantSeconds)
        let freqAlpha = 1.0 - exp(-invSampleRate / frequencyGlideTimeConstantSeconds)
        let lpAlpha = 1.0 - exp(-twoPi * lowpassCutoffHz * invSampleRate)

        var s = state.pointee
        if !s.isInitialized {
            s.currentFreq0 = targetFreq0
            s.currentFreq1 = targetFreq1
            s.currentFreq2 = targetFreq2
            s.currentFreq3 = targetFreq3
            s.isInitialized = true
        }

        var frame = 0
        while frame < frameCount {
            // Smooth exponential parameter ramps to guarantee click-free transitions.
            s.currentMasterGain += gainAlpha * (targetGain - s.currentMasterGain)
            s.currentFreq0 += freqAlpha * (targetFreq0 - s.currentFreq0)
            s.currentFreq1 += freqAlpha * (targetFreq1 - s.currentFreq1)
            s.currentFreq2 += freqAlpha * (targetFreq2 - s.currentFreq2)
            s.currentFreq3 += freqAlpha * (targetFreq3 - s.currentFreq3)

            // 4 warm detuned pad voices (voice 0 sine 0.28, voices 1..3 triangle 0.14).
            let v0 = sin(twoPi * s.phase0) * 0.28
            let v1 = triangleWave(phase: s.phase1) * 0.14
            let v2 = triangleWave(phase: s.phase2) * 0.14
            let v3 = triangleWave(phase: s.phase3) * 0.14

            // Subtle stereo voice placement while preserving balanced mono sum.
            let rawLeft = v0 * 0.50 + v1 * 0.58 + v2 * 0.42 + v3 * 0.54
            let rawRight = v0 * 0.50 + v1 * 0.42 + v2 * 0.58 + v3 * 0.46

            // 1st-order 620 Hz lowpass filter for warm acoustic glass tone.
            s.lowpassLeft += lpAlpha * (rawLeft - s.lowpassLeft)
            s.lowpassRight += lpAlpha * (rawRight - s.lowpassRight)

            let scaledLeft = s.lowpassLeft * s.currentMasterGain
            let scaledRight = s.lowpassRight * s.currentMasterGain

            let outLeft = scaledLeft.isFinite ? max(-0.95, min(0.95, scaledLeft)) : 0.0
            let outRight = scaledRight.isFinite ? max(-0.95, min(0.95, scaledRight)) : 0.0

            left[frame] = Float(outLeft)
            right[frame] = Float(outRight)

            // Advance detuned oscillator phases.
            s.phase0 = wrapPhase(s.phase0 + (s.currentFreq0 * detuneRatio0) * invSampleRate)
            s.phase1 = wrapPhase(s.phase1 + (s.currentFreq1 * detuneRatio1) * invSampleRate)
            s.phase2 = wrapPhase(s.phase2 + (s.currentFreq2 * detuneRatio2) * invSampleRate)
            s.phase3 = wrapPhase(s.phase3 + (s.currentFreq3 * detuneRatio3) * invSampleRate)

            frame += 1
        }

        // Flush tiny subnormals so idle lowpass state stays cleanly zeroed.
        if abs(s.currentMasterGain) < 1e-12 { s.currentMasterGain = 0.0 }
        if abs(s.lowpassLeft) < 1e-18 { s.lowpassLeft = 0.0 }
        if abs(s.lowpassRight) < 1e-18 { s.lowpassRight = 0.0 }

        state.pointee = s
    }
}
