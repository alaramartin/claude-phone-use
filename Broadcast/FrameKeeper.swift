import CoreVideo
import Foundation
import QuartzCore

/// Keeps the last two seconds of the display as small colour images, and
/// converts frames to RGB.
struct FrameKeeper {
    struct Kept {
        var time: TimeInterval
        var width: Int
        var height: Int
        var pixels: [UInt8]
    }

    private var ring: [Kept] = []
    private var lastKept: TimeInterval = 0

    /// Stores a quarter-size copy of the frame, at most ten times a second.
    mutating func keep(_ buffer: CVPixelBuffer) {
        let now = CACurrentMediaTime()
        guard now - lastKept >= 0.1, let small = Self.image(from: buffer, step: 4) else { return }
        lastKept = now
        ring.append(Kept(time: now, width: small.width, height: small.height, pixels: small.pixels))
        if ring.count > 20 { ring.removeFirst() }
    }

    /// The kept frame closest to the given time.
    func frame(nearest time: TimeInterval) -> Kept? {
        ring.min { abs($0.time - time) < abs($1.time - time) }
    }

    /// RGB pixels of the frame, taking every `step`th pixel on each axis.
    static func image(from buffer: CVPixelBuffer, step: Int) -> (width: Int, height: Int, pixels: [UInt8])? {
        guard CVPixelBufferGetPlaneCount(buffer) == 2 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard
            let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
            let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { return nil }
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let width = CVPixelBufferGetWidth(buffer) / step
        let height = CVPixelBufferGetHeight(buffer) / step
        let luma = lumaBase.assumingMemoryBound(to: UInt8.self)
        let chroma = chromaBase.assumingMemoryBound(to: UInt8.self)

        var pixels = [UInt8](repeating: 0, count: width * height * 3)
        pixels.withUnsafeMutableBufferPointer { out in
            var index = 0
            for row in 0..<height {
                let sourceY = row * step
                let lumaLine = luma + sourceY * lumaRow
                let chromaLine = chroma + (sourceY / 2) * chromaRow
                for column in 0..<width {
                    let sourceX = column * step
                    let y = Float(lumaLine[sourceX])
                    let cb = Float(chromaLine[sourceX & ~1]) - 128
                    let cr = Float(chromaLine[(sourceX & ~1) + 1]) - 128
                    out[index] = UInt8(max(0, min(255, y + 1.5748 * cr)))
                    out[index + 1] = UInt8(max(0, min(255, y - 0.1873 * cb - 0.4681 * cr)))
                    out[index + 2] = UInt8(max(0, min(255, y + 1.8556 * cb)))
                    index += 3
                }
            }
        }
        return (width, height, pixels)
    }
}
