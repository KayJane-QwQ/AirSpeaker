@main
struct MicEncoderTest {
    static func main() {
        for rate in [44100, 48000, 96000] {
            let encoder = MicEncoder(sampleRate: Double(rate))
            var packets = [[UInt8]]()
            let stereo = Array(repeating: [Float(-0.5), Float(1)], count: rate / 10).flatMap { $0 }
            stereo.withUnsafeBufferPointer { samples in
                for start in stride(from: 0, to: samples.count / 2, by: 127) {
                    encoder.consume(samples.baseAddress! + start * 2,
                                    frames: min(127, samples.count / 2 - start), stride: 2) {
                        packets.append($0)
                    }
                }
            }
            precondition(packets.count == 10)
            for (n, data) in packets.enumerated() {
                precondition(data.count == 968)
                precondition(data.starts(with: Array("MIC1".utf8) + [UInt8(n), 0, 0, 0]))
                precondition(data.suffix(2).elementsEqual([0x01, 0xC0]))
            }
        }
    }
}
