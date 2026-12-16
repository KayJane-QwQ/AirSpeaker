import Foundation
import Accelerate

/// Lightweight 24-band real-time FFT spectrum analyzer using Apple Accelerate (vDSP).
/// Runs on the UDP receive queue and exposes smoothed [0.0 ... 1.0] bar heights for the pickup light UI.
final class AudioSpectrumAnalyzer {
    static let bandCount = 24
    private let fftSize = 512
    private let log2n: vDSP_Length = 9
    private let fftSetup: FFTSetup

    private var sampleBuffer: [Float]
    private var writePos = 0
    private var window: [Float]
    private var smoothedBands: [Float]
    private var lock = os_unfair_lock_s()

    init() {
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        self.sampleBuffer = Array(repeating: 0, count: fftSize)
        self.window = Array(repeating: 0, count: fftSize)
        self.smoothedBands = Array(repeating: 0, count: Self.bandCount)
        vDSP_hann_window(&self.window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        for i in 0..<Self.bandCount { smoothedBands[i] = 0 }
        os_unfair_lock_unlock(&lock)
    }

    /// Feed interleaved 16-bit LE stereo PCM bytes from incoming UDP packets.
    func pushPCM16(_ data: Data) {
        let frameCount = data.count / 4
        guard frameCount > 0 else { return }

        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: Int16.self).baseAddress else { return }
            let scale: Float = 1.0 / 32768.0
            for i in 0..<frameCount {
                let l = Float(Int16(littleEndian: ptr[i * 2])) * scale
                let r = Float(Int16(littleEndian: ptr[i * 2 + 1])) * scale
                sampleBuffer[writePos] = (l + r) * 0.5
                writePos += 1
                if writePos >= fftSize {
                    writePos = 0
                    computeSpectrum()
                }
            }
        }
    }

    func currentBands() -> [Float] {
        os_unfair_lock_lock(&lock)
        let copy = smoothedBands
        // Gentle decay when silent
        for i in 0..<Self.bandCount {
            smoothedBands[i] *= 0.88
            if smoothedBands[i] < 0.01 { smoothedBands[i] = 0 }
        }
        os_unfair_lock_unlock(&lock)
        return copy
    }

    private func computeSpectrum() {
        let halfN = fftSize / 2
        var windowed = Array(repeating: Float(0), count: fftSize)
        vDSP_vmul(sampleBuffer, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))

        var realp = Array(repeating: Float(0), count: halfN)
        var imagp = Array(repeating: Float(0), count: halfN)
        var magnitudes = Array(repeating: Float(0), count: halfN)

        realp.withUnsafeMutableBufferPointer { rBuf in
            imagp.withUnsafeMutableBufferPointer { iBuf in
                var splitComplex = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                windowed.withUnsafeBytes { rawPtr in
                    let complexPtr = rawPtr.bindMemory(to: DSPComplex.self)
                    vDSP_ctoz(complexPtr.baseAddress!, 2, &splitComplex, 1, vDSP_Length(halfN))
                }
                vDSP_fft_zrip(fftSetup, &splitComplex, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&splitComplex, 1, &magnitudes, 1, vDSP_Length(halfN))
            }
        }

        // Map 256 linear bins (0..24kHz) into 24 logarithmic musical bands (60Hz..14kHz)
        let minBin: Float = 1.0
        let maxBin: Float = 150.0
        var newBands = Array(repeating: Float(0), count: Self.bandCount)

        for b in 0..<Self.bandCount {
            let t0 = Float(b) / Float(Self.bandCount)
            let t1 = Float(b + 1) / Float(Self.bandCount)
            let startIdx = max(1, Int(minBin * pow(maxBin / minBin, t0)))
            let endIdx = max(startIdx + 1, min(halfN - 1, Int(minBin * pow(maxBin / minBin, t1))))

            var peak: Float = 0
            for idx in startIdx..<endIdx {
                if magnitudes[idx] > peak { peak = magnitudes[idx] }
            }

            // Convert power to perceptual 0..1 level
            let db = 10.0 * log10(max(peak, 1e-7))
            let normalized = max(0, min(1, (db + 26.0) / 48.0))
            newBands[b] = normalized
        }

        os_unfair_lock_lock(&lock)
        for i in 0..<Self.bandCount {
            let target = newBands[i]
            if target > smoothedBands[i] {
                smoothedBands[i] = smoothedBands[i] * 0.25 + target * 0.75
            } else {
                smoothedBands[i] = smoothedBands[i] * 0.78 + target * 0.22
            }
        }
        os_unfair_lock_unlock(&lock)
    }
}
