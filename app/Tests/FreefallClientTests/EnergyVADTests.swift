import Foundation
import Testing
@testable import FreefallClient

struct EnergyVADTests {
    private func silence(samples: Int = 960) -> Data {
        Data(repeating: 0, count: samples * 2)
    }

    private func tone(samples: Int = 960, amplitude: Double = 10000, freq: Double = 440, rate: Double = 24000) -> Data {
        var d = Data(capacity: samples * 2)
        for i in 0..<samples {
            let v = Int16(amplitude * sin(2.0 * .pi * freq * Double(i) / rate))
            let u = UInt16(bitPattern: v)
            d.append(UInt8(u & 0xFF))
            d.append(UInt8(u >> 8))
        }
        return d
    }

    @Test func silenceEmitsNoEvents() {
        var vad = EnergyVAD(sampleRate: 24_000)
        for _ in 0..<30 {
            #expect(vad.feed(silence()).isEmpty)
        }
        #expect(!vad.isActive)
    }

    @Test func speechStartsWithPreRollAndEndsAfterHangover() {
        var vad = EnergyVAD(sampleRate: 24_000)
        var starts = 0
        var speeches = 0
        var ends = 0
        for _ in 0..<5 { #expect(vad.feed(silence()).isEmpty) }
        for _ in 0..<5 {
            for ev in vad.feed(tone()) {
                switch ev {
                case .start(let preRoll):
                    starts += 1
                    #expect(preRoll.count > 960 * 2)
                case .speech:
                    speeches += 1
                case .end:
                    ends += 1
                }
            }
        }
        for _ in 0..<20 {
            for ev in vad.feed(silence()) {
                switch ev {
                case .start: starts += 1
                case .speech: speeches += 1
                case .end: ends += 1
                }
            }
        }
        #expect(starts == 1)
        #expect(speeches > 0)
        #expect(ends == 1)
        #expect(!vad.isActive)
    }
}
