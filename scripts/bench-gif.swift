import Foundation
import CryptoKit

// Run from the repository root:
// swiftc -O -whole-module-optimization Sources/Toma/GIF.swift scripts/bench-gif.swift -o /tmp/bench-gif && /tmp/bench-gif
// Time only GIF.encode. Reuse identical UI deltas and compare the checksum of all frame bytes.
// Reference at 6a0daa6: 263545 bytes, SHA256 6ff444095a7157c15d8ddbd01bf3cd5454478c21c953950321cb9488d260e45c
@main
enum Benchmark {
    static func main() throws {
        let w = 1280, h = 720
        var differ = GIF.Differ()
        var deltas: [GIF.Delta] = []
        for tick in 0..<18 {
            // Fixed sidebar and toolbar. Scroll rows of text and gradient swatches, then
            // move the pointer with and without a simultaneous change in the status bar.
            let scroll = min(tick, 5) * 11
            var pixels = [UInt32](repeating: 0xfff0f0f0, count: w * h)
            for y in 48..<(h - 25) {
                let row = (y + scroll) / 42, dy = (y + scroll) % 42
                for x in 220..<w {
                    let i = y * w + x
                    pixels[i] = row.isMultiple(of: 2) ? 0xfffafafa : 0xffffffff
                    if (6..<36).contains(dy), (240..<410).contains(x) {
                        let c = UInt32(x - 240 + 2 * dy)
                        pixels[i] = 0xff805010 + (c << 16 & 0x7f0000) + (UInt32(row * 7) << 8) + c
                    } else if (14..<28).contains(dy), x > 440, x < 820 + row * 17, x % 9 < 6 {
                        pixels[i] = 0xff40352f
                    }
                }
            }
            if (6...11).contains(tick), tick.isMultiple(of: 2) {
                for i in 0..<12 { for j in 0..<32 { pixels[(h - 20 + i) * w + 110 + j] = 0xffff9900 } }
            }
            for i in 0..<20 { for j in 0...(i / 2) { pixels[(80 + i) * w + 682 + tick * 30 + j] = 0xff000000 } }
            if let delta = differ.delta(GIF.Frame(pixels: pixels, width: w, height: h)) {
                deltas.append(delta)
            }
        }

        var elapsed = [Double]()
        var frames: [Data] = []
        for pass in 0...5 {
            let start = clock()
            frames = try deltas.map { try GIF.encode($0, centiseconds: 5) }
            let ms = Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC)
            if pass != 0 { elapsed.append(ms) }
        }
        let data = frames.reduce(into: Data(), { $0.append($1) })
        print("\(frames.count) frames, median CPU time \(elapsed.sorted()[2]) ms, \(data.count) bytes, \(SHA256.hash(data: data))")
    }
}
