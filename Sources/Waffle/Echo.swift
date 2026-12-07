// Echo cancellation on the mic with the system audio as the reference: LocalVQE v1.4-AEC (Apache-2.0), adapted from soniqo/speech-swift
// (LocalVQEEchoCanceller, LocalVQEAECCodec, LocalVQEAECAdaptiveFilter, LocalVQEAECResidualMask); see assets/localvqe/README.md.
// Apple's voice processing did this before, but it cut the call app's own mic at times; this runs only on Waffle's copy of the sound.
import Accelerate
import CoreML
import Foundation
import LocalVQEAECFrontend

/// Takes the call's sound out of the mic. Per 16 kHz frame of 256 samples: the delay between the speakers and the mic is found (GCC-PHAT),
/// an adaptive filter takes out the echo it predicts, and a small Core ML model masks what is left. The output runs 256 samples (16 ms)
/// behind the input. Not thread-safe: one caller at a time; reset() when either stream jumps.
final class EchoCanceller {
    static let frame = 256
    private static let fft = 512, bins = 256

    private let daf: OpaquePointer
    private let model: MLModel
    private var state: MLState
    private let micIn: MLMultiArray, refIn: MLMultiArray
    private let window: [Float]
    private let forward: OpaquePointer, inverse: OpaquePointer
    private var micHistory = [Float](repeating: 0, count: frame), refHistory = [Float](repeating: 0, count: frame)
    private var overlap = [Float](repeating: 0, count: fft)

    /// The model and weights in the app (Resources/localvqe) or, for the tools run from the source tree, in assets/localvqe.
    static var files: URL {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("localvqe"), FileManager.default.fileExists(atPath: r.path) { return r }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../assets/localvqe").standardized
    }

    init(dir: URL = EchoCanceller.files, units: MLComputeUnits = .cpuOnly) throws {
        // frontend.f32: the controller's 2,742 weights, then the 512-sample analysis window (see assets/localvqe/README.md).
        let raw = try Data(contentsOf: dir.appendingPathComponent("frontend.f32"))
        let all = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let n = Int(localvqe_aec_daf_weight_count())
        guard all.count == n + Self.fft, all.allSatisfy(\.isFinite) else { throw Failure("echo canceller weights: \(all.count) values, wanted \(n + Self.fft)") }
        guard let d = all.withUnsafeBufferPointer({ localvqe_aec_daf_create($0.baseAddress, n) }) else { throw Failure("echo canceller: the filter did not start") }
        daf = d
        localvqe_aec_daf_set_prealignment(daf, true)
        window = Array(all[n...])
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
        model = try MLModel(contentsOf: dir.appendingPathComponent("LocalVQEAECResidualMask.mlmodelc"), configuration: cfg)
        state = model.makeState()
        micIn = try MLMultiArray(shape: [1, 2, 1, 256], dataType: .float16)
        refIn = try MLMultiArray(shape: [1, 2, 1, 256], dataType: .float16)
        guard let f = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.fft), .FORWARD), let i = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.fft), .INVERSE) else {
            localvqe_aec_daf_destroy(daf)
            throw Failure("echo canceller: no FFT")
        }
        forward = f; inverse = i
    }

    deinit {
        localvqe_aec_daf_destroy(daf)
        vDSP_DFT_DestroySetup(forward); vDSP_DFT_DestroySetup(inverse)
    }

    struct Failure: Error, CustomStringConvertible { let description: String; init(_ d: String) { description = d } }

    /// The delay it found between the reference and its echo in the mic, in samples (0 until it is sure).
    var delay: Int { Int(localvqe_aec_daf_current_delay_samples(daf)) }

    func reset() {
        localvqe_aec_daf_reset(daf)
        state = model.makeState()
        micHistory = [Float](repeating: 0, count: Self.frame); refHistory = micHistory
        overlap = [Float](repeating: 0, count: Self.fft)
    }

    /// The mic without the echo of `ref`, both the same length, a multiple of 256 samples, covering the same stretch of time.
    func process(mic: [Float], ref: [Float]) throws -> [Float] {
        precondition(mic.count == ref.count && mic.count % Self.frame == 0)
        var out: [Float] = []
        out.reserveCapacity(mic.count)
        for at in stride(from: 0, to: mic.count, by: Self.frame) {
            out += try frame(Array(mic[at..<at + Self.frame]), Array(ref[at..<at + Self.frame]))
        }
        return out
    }

    private func frame(_ mic: [Float], _ ref: [Float]) throws -> [Float] {
        var residual = [Float](repeating: 0, count: Self.frame), estimate = residual
        let ok = mic.withUnsafeBufferPointer { m in ref.withUnsafeBufferPointer { r in residual.withUnsafeMutableBufferPointer { o in estimate.withUnsafeMutableBufferPointer { e in
            localvqe_aec_daf_process(daf, m.baseAddress, r.baseAddress, Self.frame, o.baseAddress, e.baseAddress)
        } } } }
        guard ok else { throw Failure("echo canceller: the filter refused a frame") }
        write(analyze(residual, &micHistory), micIn)
        write(analyze(estimate, &refHistory), refIn)
        // Audio threads have no run loop to drain autoreleased Core ML objects: one pool per frame, or they pile up over a long call.
        let masked: [Float] = try autoreleasepool {
            let input = try MLDictionaryFeatureProvider(dictionary: ["mic_spectrum": MLFeatureValue(multiArray: micIn), "reference_spectrum": MLFeatureValue(multiArray: refIn)])
            guard let o = try model.prediction(from: input, using: state).featureValue(for: "enhanced_spectrum")?.multiArrayValue, o.count == 2 * Self.bins else {
                throw Failure("echo canceller: no output")
            }
            return (0..<o.count).map { o[$0].floatValue }
        }
        let y = synthesize(masked)
        guard y.allSatisfy(\.isFinite) else { reset(); return [Float](repeating: 0, count: Self.frame) }
        return y
    }

    private func write(_ v: [Float], _ a: MLMultiArray) {
        let p = a.dataPointer.assumingMemoryBound(to: Float16.self)
        for i in v.indices { p[i] = Float16(v[i]) }
    }

    /// sqrt-Hann 512/256 analysis: bins 1...256, real parts then imaginary parts (the model's [1, 2, 1, 256]).
    private func analyze(_ x: [Float], _ history: inout [Float]) -> [Float] {
        var input = history + x
        for i in input.indices { input[i] *= window[i] }
        history = x
        let zeros = [Float](repeating: 0, count: Self.fft)
        var re = zeros, im = zeros
        vDSP_DFT_Execute(forward, input, zeros, &re, &im)
        return Array(re[1...Self.bins]) + Array(im[1...Self.bins])
    }

    private func synthesize(_ s: [Float]) -> [Float] {
        var re = [Float](repeating: 0, count: Self.fft), im = re
        for b in 0..<(Self.bins - 1) { re[b + 1] = s[b]; im[b + 1] = s[Self.bins + b] }
        re[Self.bins] = 2 * s[Self.bins - 1]  // the packed form carries half the Nyquist coefficient
        for b in 1..<Self.bins { re[Self.fft - b] = re[b]; im[Self.fft - b] = -im[b] }
        var outRe = [Float](repeating: 0, count: Self.fft), outIm = outRe
        vDSP_DFT_Execute(inverse, re, im, &outRe, &outIm)
        let scale = 1 / Float(Self.fft)  // vDSP's inverse is unnormalized
        for i in 0..<Self.fft { overlap[i] += outRe[i] * scale * window[i] }
        let y = Array(overlap[..<Self.frame])
        overlap = Array(overlap[Self.frame...]) + [Float](repeating: 0, count: Self.frame)
        return y
    }
}
