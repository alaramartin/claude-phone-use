import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

// Stands in for the screen broadcast inside the iOS simulator, where
// broadcasts don't run. It reads screenshots of the simulator that the Mac
// keeps writing to one file and feeds each new one to the screen feed.
//
// Usage: simfeed <path to the screenshot file>

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("usage: simfeed <screenshot file>")
    exit(2)
}
let path = arguments[1]

/// Decodes an image file into a full-range 4:2:0 pixel buffer, the format
/// broadcast frames arrive in.
func pixelBuffer(fromImageAt path: String) -> CVPixelBuffer? {
    guard
        let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    let width = image.width & ~1, height = image.height & ~1
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    guard
        let context = CGContext(
            data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(
        nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    guard let buffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
    let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            let r = Float(rgba[i]), g = Float(rgba[i + 1]), b = Float(rgba[i + 2])
            luma[y * lumaRow + x] = UInt8(max(0, min(255, 0.2126 * r + 0.7152 * g + 0.0722 * b)))
            if y & 1 == 0, x & 1 == 0 {
                let cb = 128 + (-0.1146 * r - 0.3854 * g + 0.5 * b)
                let cr = 128 + (0.5 * r - 0.4542 * g - 0.0458 * b)
                chroma[(y / 2) * chromaRow + x] = UInt8(max(0, min(255, cb)))
                chroma[(y / 2) * chromaRow + x + 1] = UInt8(max(0, min(255, cr)))
            }
        }
    }
    return buffer
}

let feed = ScreenFeed()
feed.onOff = {
    print("app said off")
    exit(0)
}
feed.start()
signal(SIGTERM) { _ in exit(0) }

var lastModified = Date.distantPast
var frames = 0
print("simfeed watching \(path)")
while true {
    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    if let modified = attributes?[.modificationDate] as? Date, modified != lastModified {
        lastModified = modified
        if let buffer = pixelBuffer(fromImageAt: path) {
            feed.process(buffer)
            frames += 1
            if frames % 20 == 1 { print("fed \(frames) frames") }
        }
    }
    usleep(20_000)
}
