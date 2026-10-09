import CoreGraphics
import ImageIO

/// Decodes the primary image of a file and redraws its pixels into a brand-new
/// bitmap that carries nothing but pixels and a standard colour space.
///
/// Redrawing is what makes the cleaning complete: whatever the source container
/// held (EXIF, GPS, XMP, IPTC, maker notes, thumbnails, depth and gain maps,
/// burst or Live Photo links, bytes hidden after the end marker) never reaches
/// the new bitmap. See docs/decisions/0001-redraw-pixels.md.
enum PixelRenderer {
    /// Returns the upright pixels of the source's primary image.
    ///
    /// The EXIF orientation flag is applied to the pixels here, because the flag
    /// itself is metadata and is not written to the output. Without this step a
    /// portrait phone photo would come out lying on its side.
    static func renderUprightImage(from source: CGImageSource, outputFormat: ImageFormat) throws -> CGImage {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let decodeOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let decoded = CGImageSourceCreateImageAtIndex(source, index, decodeOptions) else {
            throw ScrubError.unreadableImage
        }
        let orientation = exifOrientation(of: source, at: index)
        let layout = BitmapLayout(for: decoded, outputFormat: outputFormat)

        let sourceWidth = CGFloat(decoded.width)
        let sourceHeight = CGFloat(decoded.height)
        let swapsAxes = orientation.swapsWidthAndHeight
        let outputWidth = swapsAxes ? decoded.height : decoded.width
        let outputHeight = swapsAxes ? decoded.width : decoded.height

        guard
            let context = CGContext(
                data: nil,
                width: outputWidth,
                height: outputHeight,
                bitsPerComponent: layout.bitsPerComponent,
                bytesPerRow: 0,
                space: layout.colorSpace,
                bitmapInfo: layout.bitmapInfo
            )
        else {
            throw ScrubError.renderingFailed
        }
        context.interpolationQuality = .none
        context.concatenate(orientation.drawingTransform(width: sourceWidth, height: sourceHeight))
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight))

        guard let rendered = context.makeImage() else {
            throw ScrubError.renderingFailed
        }
        return rendered
    }

    private static func exifOrientation(of source: CGImageSource, at index: Int) -> CGImagePropertyOrientation {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let rawValue = properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        return CGImagePropertyOrientation(rawValue: rawValue) ?? .up
    }
}

/// Pixel layout of the fresh bitmap: channel depth, alpha and colour space.
private struct BitmapLayout {
    let bitsPerComponent: Int
    let colorSpace: CGColorSpace
    let bitmapInfo: UInt32

    init(for image: CGImage, outputFormat: ImageFormat) {
        let sourceSpace = image.colorSpace
        let isGrayscale = sourceSpace?.model == .monochrome
        // JPEG cannot store alpha, so it is never requested for JPEG output.
        let hasAlpha = outputFormat != .jpeg && ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        // Only PNG output keeps 16-bit depth; ImageIO writes 8-bit JPEG and HEIC anyway.
        let isDeep = outputFormat == .png && image.bitsPerComponent > 8
        bitsPerComponent = isDeep ? 16 : 8

        // Core Graphics has no grayscale-with-alpha bitmap, so those images go to RGB.
        if isGrayscale && !hasAlpha {
            colorSpace = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
            bitmapInfo = CGImageAlphaInfo.none.rawValue
            return
        }
        // Replace whatever profile the file carried (it may name a device or an
        // editing app) with a standard one that keeps the same gamut.
        let keepsWideGamut = sourceSpace?.isWideGamutRGB ?? false
        colorSpace = CGColorSpace(name: keepsWideGamut ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
        let alpha: CGImageAlphaInfo = hasAlpha ? .premultipliedLast : .noneSkipLast
        bitmapInfo = alpha.rawValue
    }
}

extension CGImagePropertyOrientation {
    /// Orientations 5 to 8 turn the picture by a quarter, so width and height swap.
    var swapsWidthAndHeight: Bool {
        switch self {
        case .leftMirrored, .right, .rightMirrored, .left: true
        default: false
        }
    }

    /// Maps the stored pixel grid (drawn at the origin, y pointing up as in Core
    /// Graphics) onto the upright output grid described by the EXIF flag.
    ///
    /// Each case is the direct point mapping `(x, y) -> (x', y')` written as an
    /// affine matrix, where `x' = a·x + c·y + tx` and `y' = b·x + d·y + ty`.
    func drawingTransform(width w: CGFloat, height h: CGFloat) -> CGAffineTransform {
        switch self {
        case .up:  // 1: stored upright
            .identity
        case .upMirrored:  // 2: mirrored left to right
            CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case .down:  // 3: rotated 180°
            CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case .downMirrored:  // 4: mirrored top to bottom
            CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case .leftMirrored:  // 5: transpose, top-left corner stays put
            CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case .right:  // 6: needs a 90° clockwise turn
            CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case .rightMirrored:  // 7: transverse, top-left swaps with bottom-right
            CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case .left:  // 8: needs a 90° counter-clockwise turn
            CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        }
    }
}
