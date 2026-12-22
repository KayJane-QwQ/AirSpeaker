import Foundation
import os

/// Thread-safe stereo Float32 ring buffer with target jitter latency & drift trimming.
final class AudioRingBuffer {
    private let capacity: Int
    private var left: [Float]
    private var right: [Float]
    private var writeIndex: Int = 0
    private var readIndex: Int = 0
    private var count: Int = 0
    private var priming: Bool = true
    private let rampFrames = 144 // 3 ms at 48 kHz
    private var fadeIn = 0

    private var targetFrames: Int = 1440 // 30ms @ 48kHz
    private var maxFrames: Int = 2880    // 60ms ceiling
    private var gain: Float = 1.0

    private var lock = os_unfair_lock_s()

    init(capacityFrames: Int = 48000) {
        self.capacity = capacityFrames
        self.left = Array(repeating: 0, count: capacityFrames)
        self.right = Array(repeating: 0, count: capacityFrames)
    }

    func configure(targetMs: Double, volume: Float) {
        os_unfair_lock_lock(&lock)
        let target = max(480, Int((targetMs / 1000.0) * 48000.0))
        self.targetFrames = target
        self.maxFrames = min(capacity - 960, target + max(1440, target / 2))
        self.gain = volume
        os_unfair_lock_unlock(&lock)
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        writeIndex = 0
        readIndex = 0
        count = 0
        priming = true
        fadeIn = rampFrames
        os_unfair_lock_unlock(&lock)
    }

    func currentBufferMs() -> Int {
        os_unfair_lock_lock(&lock)
        let frames = count
        os_unfair_lock_unlock(&lock)
        return Int((Double(frames) / 48000.0) * 1000.0)
    }

    /// Push interleaved 16-bit little-endian stereo PCM bytes.
    func pushPCM16(_ data: Data) {
        let frameCount = data.count / 4
        guard frameCount > 0 else { return }

        os_unfair_lock_lock(&lock)
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: Int16.self).baseAddress else { return }
            let scale: Float = 1.0 / 32768.0
            for i in 0..<frameCount {
                if count >= capacity {
                    readIndex = (readIndex + 1) % capacity
                    count -= 1
                }
                let l = Float(Int16(littleEndian: ptr[i * 2])) * scale
                let r = Float(Int16(littleEndian: ptr[i * 2 + 1])) * scale
                left[writeIndex] = l
                right[writeIndex] = r
                writeIndex = (writeIndex + 1) % capacity
                count += 1
            }
        }

        // Trim excess drift to keep latency tight
        if count > maxFrames {
            let drop = count - targetFrames
            readIndex = (readIndex + drop) % capacity
            count -= drop
            fadeIn = rampFrames
        }
        os_unfair_lock_unlock(&lock)
    }

    /// Pull stereo Float32 samples inside the real-time audio render callback.
    func pull(leftOut: UnsafeMutablePointer<Float>, rightOut: UnsafeMutablePointer<Float>, frameCount: Int) {
        os_unfair_lock_lock(&lock)
        if priming {
            if count < targetFrames {
                os_unfair_lock_unlock(&lock)
                for i in 0..<frameCount {
                    leftOut[i] = 0
                    rightOut[i] = 0
                }
                return
            }
            priming = false
        }

        let g = gain
        for i in 0..<frameCount {
            if count > 0 {
                let ramp = min(count, rampFrames - fadeIn)
                let scale = g * Float(ramp) / Float(rampFrames)
                fadeIn = max(0, fadeIn - 1)
                leftOut[i] = left[readIndex] * scale
                rightOut[i] = right[readIndex] * scale
                readIndex = (readIndex + 1) % capacity
                count -= 1
            } else {
                leftOut[i] = 0
                rightOut[i] = 0
            }
        }
        if count == 0 {
            priming = true
            fadeIn = rampFrames
        }
        os_unfair_lock_unlock(&lock)
    }
}
