import UIKit

/// Turns raw RGB bytes into images.
enum Pictures {
    static func image(width: Int, height: Int, rgb: Data) -> UIImage? {
        guard width > 0, height > 0, rgb.count >= width * height * 3,
            let provider = CGDataProvider(data: rgb as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width * 3,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: image)
    }
}
