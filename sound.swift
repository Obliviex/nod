// Makes the sound Nod plays when it unlocks: a small latch click, then two soft rising bell notes.
// Made from scratch here, so there's nothing to license. Run as: swift sound.swift unlock.wav
import Foundation

let rate = 44100.0
let length = 0.95
var wave = [Double](repeating: 0, count: Int(rate * length))

/// A struck note: the higher parts are quieter and fade sooner, like a wooden or glass bar.
func note(_ pitch: Double, at start: Double, loud: Double, fade: Double) {
    for i in Int(start * rate)..<wave.count {
        let t = Double(i) / rate - start
        let attack = min(1, t / 0.004)
        for (times, part, sooner) in [(1.0, 1.0, 1.0), (2.0, 0.22, 1.8), (3.01, 0.10, 3.0), (5.4, 0.05, 6.0)] {
            wave[i] += loud * part * attack * exp(-t * fade * sooner) * sin(2 * .pi * pitch * times * t)
        }
    }
}
/// The latch: a very short low knock.
for i in 0..<Int(0.05 * rate) {
    let t = Double(i) / rate
    wave[i] += 0.35 * min(1, t / 0.001) * exp(-t * 130) * (sin(2 * .pi * 210 * t) + 0.35 * sin(2 * .pi * 1730 * t))
}
note(659.26, at: 0.045, loud: 0.55, fade: 9)  // E5
note(987.77, at: 0.135, loud: 0.62, fade: 6)  // B5

let top = wave.map(abs).max()!
let samples = wave.enumerated().map { i, v -> Int16 in
    let left = Double(wave.count - i) / rate
    return Int16(v / top * 0.6 * min(1, left / 0.08) * 32767) // ends in silence, without a click
}

var file = Data()
func add<T: FixedWidthInteger>(_ n: T) { withUnsafeBytes(of: n.littleEndian) { file.append(contentsOf: $0) } }
let size = UInt32(samples.count * 2)
file.append(contentsOf: "RIFF".utf8); add(36 + size); file.append(contentsOf: "WAVEfmt ".utf8)
add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16))
file.append(contentsOf: "data".utf8); add(size)
samples.forEach { add($0) }
try file.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
