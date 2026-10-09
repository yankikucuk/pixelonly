import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Builds test images that carry every kind of metadata the app must remove.
enum Fixtures {
    /// Every metadata value written into fixtures starts with this marker, so a
    /// test can search the cleaned bytes for it.
    static let secretMarker = "PIXELONLY_SECRET"

    /// Four solid quadrants: top-left red, top-right green, bottom-left blue,
    /// bottom-right white. Used to see where the corners end up after rotation.
    static func quadrantImage(width: Int = 64, height: Int = 32) -> CGImage {
        let context = rgbContext(width: width, height: height)
        let halfWidth = CGFloat(width) / 2
        let halfHeight = CGFloat(height) / 2
        // Core Graphics puts y = 0 at the bottom, so "top" rows have high y.
        fill(context, CGRect(x: 0, y: halfHeight, width: halfWidth, height: halfHeight), red: 1, green: 0, blue: 0)
        fill(
            context, CGRect(x: halfWidth, y: halfHeight, width: halfWidth, height: halfHeight), red: 0, green: 1,
            blue: 0)
        fill(context, CGRect(x: 0, y: 0, width: halfWidth, height: halfHeight), red: 0, green: 0, blue: 1)
        fill(context, CGRect(x: halfWidth, y: 0, width: halfWidth, height: halfHeight), red: 1, green: 1, blue: 1)
        return context.makeImage()!
    }

    /// A tiny image where every pixel has a different colour, for exact
    /// lossless orientation checks.
    static func uniquePixelImage(width: Int, height: Int) -> CGImage {
        let context = rgbContext(width: width, height: height)
        for row in 0..<height {
            for column in 0..<width {
                let color = uniqueColor(column: column, row: row)
                fill(
                    context, CGRect(x: column, y: height - 1 - row, width: 1, height: 1),
                    red: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255)
            }
        }
        return context.makeImage()!
    }

    static func uniqueColor(column: Int, row: Int) -> RGB {
        RGB(red: UInt8(20 + column * 50), green: UInt8(30 + row * 60), blue: 200)
    }

    /// Metadata of every family ImageIO can write, each value tagged with
    /// `secretMarker`.
    static func richMetadata(orientation: CGImagePropertyOrientation) -> [CFString: Any] {
        [
            kCGImagePropertyOrientation: orientation.rawValue,
            kCGImagePropertyDPIWidth: 300,
            kCGImagePropertyDPIHeight: 300,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 41.0082,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 28.9784,
                kCGImagePropertyGPSLongitudeRef: "E",
                kCGImagePropertyGPSAltitude: 39,
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "\(secretMarker)_MAKE",
                kCGImagePropertyTIFFModel: "\(secretMarker)_MODEL",
                kCGImagePropertyTIFFArtist: "\(secretMarker)_ARTIST",
                kCGImagePropertyTIFFSoftware: "\(secretMarker)_SOFTWARE",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2019:05:19 14:15:16",
                kCGImagePropertyExifLensModel: "\(secretMarker)_LENS",
                kCGImagePropertyExifBodySerialNumber: "\(secretMarker)_SERIAL",
                kCGImagePropertyExifUserComment: "\(secretMarker)_COMMENT",
            ],
            kCGImagePropertyIPTCDictionary: [
                kCGImagePropertyIPTCCaptionAbstract: "\(secretMarker)_CAPTION",
                kCGImagePropertyIPTCByline: ["\(secretMarker)_BYLINE"],
            ],
            kCGImagePropertyPNGDictionary: [
                kCGImagePropertyPNGDescription: "\(secretMarker)_DESCRIPTION",
                kCGImagePropertyPNGAuthor: "\(secretMarker)_AUTHOR",
            ],
        ]
    }

    static func encode(_ image: CGImage, as type: UTType, properties: [CFString: Any] = [:]) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// Inserts a JPEG comment segment right after the start marker.
    static func insertingJPEGComment(_ text: String, into jpeg: Data) -> Data {
        let payload = Array(text.utf8)
        let length = payload.count + 2
        var segment: [UInt8] = [0xFF, 0xFE, UInt8(length >> 8), UInt8(length & 0xFF)]
        segment.append(contentsOf: payload)
        var result = Data(jpeg.prefix(2))
        result.append(contentsOf: segment)
        result.append(jpeg.dropFirst(2))
        return result
    }

    static var trailingSecret: Data {
        Data("\(secretMarker)_TRAILER".utf8)
    }

    // MARK: - Pixel access

    struct RGB: Equatable, CustomStringConvertible {
        let red: UInt8
        let green: UInt8
        let blue: UInt8
        var description: String { "rgb(\(red), \(green), \(blue))" }
    }

    /// Decodes `data` and returns its pixels as sRGB, top row first.
    static func pixels(of data: Data) -> (width: Int, height: Int, rgb: [[RGB]]) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        return pixels(of: image)
    }

    static func pixels(of image: CGImage) -> (width: Int, height: Int, rgb: [[RGB]]) {
        let context = rgbContext(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let buffer = context.data!.assumingMemoryBound(to: UInt8.self)
        // Bitmap context memory starts with the top row.
        let rows = (0..<image.height).map { row in
            (0..<image.width).map { column in
                let offset = row * context.bytesPerRow + column * 4
                return RGB(red: buffer[offset], green: buffer[offset + 1], blue: buffer[offset + 2])
            }
        }
        return (image.width, image.height, rows)
    }

    // MARK: - Helpers

    private static func rgbContext(width: Int, height: Int) -> CGContext {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
    }

    private static func fill(_ context: CGContext, _ rect: CGRect, red: CGFloat, green: CGFloat, blue: CGFloat) {
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(rect)
    }
}

extension Data {
    func contains(ascii text: String) -> Bool {
        range(of: Data(text.utf8)) != nil
    }
}
