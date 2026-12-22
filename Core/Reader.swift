import CoreGraphics
import Vision

/// One line of recognized text. Corners are 0...1, with the origin at the bottom left.
public struct Line: Sendable {
    public let text: String
    public let topLeft: CGPoint, topRight: CGPoint, bottomLeft: CGPoint
}

public struct Reading: Sendable {
    public let lines: [Line]
    public var text: String { lines.map(\.text).joined(separator: "\n") }
}

public enum Reader {
    /// Reads text. A QR code or bar code counts only when there is no text.
    public static func read(_ image: CGImage) throws -> Reading {
        let words = VNRecognizeTextRequest()
        words.recognitionLevel = .accurate
        words.usesLanguageCorrection = true
        words.automaticallyDetectsLanguage = true
        let codes = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image).perform([words, codes])
        var lines = (words.results ?? []).compactMap { r -> Line? in
            guard let best = r.topCandidates(1).first else { return nil }
            return Line(text: best.string, topLeft: r.topLeft, topRight: r.topRight, bottomLeft: r.bottomLeft)
        }
        if lines.isEmpty {
            lines = (codes.results ?? []).compactMap { r in
                r.payloadStringValue.map {
                    Line(text: $0, topLeft: r.topLeft, topRight: r.topRight, bottomLeft: r.bottomLeft)
                }
            }
        }
        return Reading(lines: lines)
    }
}
