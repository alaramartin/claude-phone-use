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

    /// RGB pixels of the plate around a point, clipped to the display.
    func crop(centerX: Int, centerY: Int, width cropWidth: Int, height cropHeight: Int) -> (width: Int, height: Int, pixels: [UInt8])? {
        guard width > 0 else { return nil }
        let left = max(0, min(width - cropWidth, centerX - cropWidth / 2))
        let top = max(0, min(height - cropHeight, centerY - cropHeight / 2))
        let outWidth = min(cropWidth, width)
        let outHeight = min(cropHeight, height)
        var pixels = [UInt8](repeating: 0, count: outWidth * outHeight * 3)
        var index = 0
        for row in top..<top + outHeight {
            let chromaRow = (row / 2) * width
            for column in left..<left + outWidth {
                let y = Float(luma[row * width + column])
                let cb = Float(chroma[chromaRow + (column & ~1)]) - 128
                let cr = Float(chroma[chromaRow + (column & ~1) + 1]) - 128
                pixels[index] = UInt8(max(0, min(255, y + 1.5748 * cr)))
                pixels[index + 1] = UInt8(max(0, min(255, y - 0.1873 * cb - 0.4681 * cr)))
                pixels[index + 2] = UInt8(max(0, min(255, y + 1.8556 * cb)))
                index += 3
            }
        }
        return (outWidth, outHeight, pixels)
    }
}
