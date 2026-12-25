import AppKit
import Vision

/// One line of recognized text. Corners are 0...1, with the origin at the bottom left.
public struct Line: Sendable {
    public let text: String
    public let topLeft: CGPoint, topRight: CGPoint, bottomLeft: CGPoint
}

public struct Reading: Sendable {
    public let lines: [Line]
    public init(lines: [Line]) { self.lines = lines }
    public var text: String { lines.map(\.text).joined(separator: "\n") }
}

public enum Reader {
    /// Vision blocks its thread and can stop forever when it fills the threads of Swift tasks.
    private static let queue = DispatchQueue(label: "requeue.read", qos: .userInitiated)

    /// Loads the text model ahead of time. The first read is about 300 ms slower without this.
    public static func warm() {
        queue.async {
            let image = NSImage(size: NSSize(width: 160, height: 40), flipped: false) { rect in
                NSColor.white.setFill()
                rect.fill()
                let font = NSFont.systemFont(ofSize: 24)
                ("Requeue" as NSString).draw(at: NSPoint(x: 8, y: 6), withAttributes: [.font: font])
                return true
            }
            _ = try? image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(recognize)
        }
    }

    /// Reads text. A QR code or bar code counts only when there is no text.
    public static func read(_ image: CGImage) async throws -> Reading {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try recognize(image) }) }
        }
    }

    private static func recognize(_ image: CGImage) throws -> Reading {
        let words = VNRecognizeTextRequest()
        words.recognitionLevel = .accurate
        words.usesLanguageCorrection = false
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
