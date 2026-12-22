/// 10 ms of mono 48 kHz PCM16LE per MIC1 datagram. Keep interpolation phase across callbacks.
final class MicEncoder {
    private var packet = [UInt8](repeating: 0, count: 968)
    private var sequence: UInt32 = 0
    private var offset = 8
    private let step: Double
    private var position = 0.0
    private var previous: Float = 0

    init(sampleRate: Double) {
        step = sampleRate / 48_000
        packet.replaceSubrange(0..<4, with: "MIC1".utf8)
    }

    func consume(_ samples: UnsafePointer<Float>, frames: Int, stride: Int, emit: ([UInt8]) -> Void) {
        for index in 0..<frames {
            let sample = samples[index * stride]
            while position < 1 {
                let value = previous + Float(position) * (sample - previous)
                let pcm = Int16(max(-1, min(1, value)) * 32767)
                packet[offset] = UInt8(truncatingIfNeeded: pcm)
                packet[offset + 1] = UInt8(truncatingIfNeeded: pcm >> 8)
                offset += 2
                if offset == packet.count {
                    for i in 0..<4 { packet[4 + i] = UInt8(truncatingIfNeeded: sequence >> (i * 8)) }
                    emit(packet)
                    sequence &+= 1
                    offset = 8
                }
                position += step
            }
            position -= 1
            previous = sample
        }
    }
}
