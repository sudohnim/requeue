import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Images {
    static func store(_ data: Data, name: String, in folder: URL) throws -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = info[kCGImagePropertyPixelWidth] as? Int,
            let height = info[kCGImagePropertyPixelHeight] as? Int
        else { throw DatabaseError(description: "The image cannot be read") }

        let full = folder.appending(path: name + ".png")
        if !FileManager.default.fileExists(atPath: full.path) {
            if CGImageSourceGetType(source) == UTType.png.identifier as CFString {
                try data.write(to: full, options: .atomic)
            } else {
                guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    throw DatabaseError(description: "The image cannot be decoded")
                }
                try write(image, to: full, type: .png)
            }
        }
        let small = folder.appending(path: name + ".jpg")
        if !FileManager.default.fileExists(atPath: small.path) {
            // The card is 440 × 360 pixels on a Retina display and crops to fill.
            let edge = Double(max(width, height)), fill = max(440 / Double(width), 360 / Double(height))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(min(edge, edge * fill, 1600)),
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                try write(thumb, to: small, type: .jpeg)
            }
        }
        return (width, height)
    }

    static func write(_ image: CGImage, to url: URL, type: UTType) throws {
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw DatabaseError(description: "The image cannot be written")
        }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(out) else {
            throw DatabaseError(description: "The image cannot be written")
        }
    }
}
