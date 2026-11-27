import CoreVideo
import Foundation

/// A full-size picture of the display with the floating window left out.
/// Every frame refreshes all of it except the area the window covers, so that
/// area keeps what was last seen there before the window moved over it.
struct CleanPlate {
    private var width = 0
    private var height = 0
    private var luma: [UInt8] = []
    private var chroma: [UInt8] = []

    /// Copies the frame into the plate, skipping the given area (in pixels).
    mutating func update(with buffer: CVPixelBuffer, skipping window: CGRect?) {
        guard CVPixelBufferGetPlaneCount(buffer) == 2 else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard
            let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
            let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { return }
        let frameWidth = CVPixelBufferGetWidth(buffer)
        let frameHeight = CVPixelBufferGetHeight(buffer)
        let fresh = frameWidth != width || frameHeight != height
        if fresh {
            width = frameWidth
            height = frameHeight
            luma = [UInt8](repeating: 0, count: width * height)
            chroma = [UInt8](repeating: 128, count: width * (height / 2))
        }
        let skip = fresh ? nil : window
        let skipLeft = max(0, min(width, Int(skip?.minX ?? 0))) & ~1
        let skipRight = max(0, min(width, Int(skip?.maxX ?? 0) + 1)) & ~1
        let skipTop = Int(skip?.minY ?? 0)
        let skipBottom = Int(skip?.maxY ?? -1)

        func copy(_ source: UnsafeRawPointer, sourceRow: Int, into target: inout [UInt8], rows: Int, rowScale: Int) {
            target.withUnsafeMutableBytes { out in
                for row in 0..<rows {
                    let from = source + row * sourceRow
                    let to = out.baseAddress! + row * width
                    let displayRow = row * rowScale
                    if skip != nil, displayRow >= skipTop, displayRow <= skipBottom {
                        if skipLeft > 0 { memcpy(to, from, skipLeft) }
                        if skipRight < width { memcpy(to + skipRight, from + skipRight, width - skipRight) }
                    } else {
                        memcpy(to, from, width)
                    }
                }
            }
        }
        copy(lumaBase, sourceRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), into: &luma, rows: height, rowScale: 1)
        copy(chromaBase, sourceRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1), into: &chroma, rows: height / 2, rowScale: 2)
    }

    /// RGB pixels of an area of the plate. Nil when the area reaches past
    /// the display.
    func pixels(left: Int, top: Int, width cropWidth: Int, height cropHeight: Int) -> [UInt8]? {
        guard width > 0, cropWidth > 0, cropHeight > 0, left >= 0, top >= 0,
            left + cropWidth <= width, top + cropHeight <= height
        else { return nil }
        var pixels = [UInt8](repeating: 0, count: cropWidth * cropHeight * 3)
        pixels.withUnsafeMutableBufferPointer { out in
            var index = 0
            for row in top..<top + cropHeight {
                let lumaRow = row * width
                let chromaRow = (row / 2) * width
                for column in left..<left + cropWidth {
                    let y = Float(luma[lumaRow + column])
                    let cb = Float(chroma[chromaRow + (column & ~1)]) - 128
                    let cr = Float(chroma[chromaRow + (column & ~1) + 1]) - 128
                    out[index] = UInt8(max(0, min(255, y + 1.5748 * cr)))
                    out[index + 1] = UInt8(max(0, min(255, y - 0.1873 * cb - 0.4681 * cr)))
                    out[index + 2] = UInt8(max(0, min(255, y + 1.8556 * cb)))
                    index += 3
                }
            }
        }
        return pixels
    }

    var size: (width: Int, height: Int) { (width, height) }

    /// How bright a frame is next to the plate, outside an area: 1 when
    /// nothing changed, lower when the whole display has been dimmed.
    func brightness(of buffer: CVPixelBuffer, against area: CGRect) -> Double {
        guard width > 0, CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height else { return 1 }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return 1 }
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        var now = 0, before = 0
        var y = 16
        while y < height {
            var x = 16
            while x < width {
                if !area.contains(CGPoint(x: x, y: y)) {
                    now += Int(pixels[y * row + x])
                    before += Int(luma[y * width + x])
                }
                x += 48
            }
            y += 48
        }
        return before == 0 ? 1 : Double(now) / Double(before)
    }
}
