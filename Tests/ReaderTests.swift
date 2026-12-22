import AppKit
import CoreImage
import Testing

@testable import RequeueCore

private func draw(_ width: Int, _ height: Int, _ work: () -> Void) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(.white)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    work()
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}

@Test func readsLinesTopToBottom() async throws {
    let text = "Move the launch to 14 March\nHire two support engineers\nClose the old billing system"
    let image = draw(700, 260) {
        (text as NSString).draw(
            in: NSRect(x: 30, y: 20, width: 640, height: 220),
            withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
    }
    let clock = ContinuousClock()
    _ = try await Reader.read(image)
    var reading: Reading?
    let time = try await clock.measure { reading = try await Reader.read(image) }
    print("OCR of 3 lines: \(time)")
    #expect(reading?.text == text)
    #expect(reading!.lines[0].topLeft.y > reading!.lines[2].topLeft.y)
}

@Test func readsQRCodeWhenThereIsNoText() async throws {
    let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data("https://example.com/a".utf8)])!
    let code = filter.outputImage!.transformed(by: .init(scaleX: 10, y: 10))
    let image = CIContext().createCGImage(code, from: code.extent)!
    #expect(try await Reader.read(image).text == "https://example.com/a")
}

/// Reads in many tasks at the same time once blocked each other forever.
@Test(.timeLimit(.minutes(1))) func manyReadsAtTheSameTimeFinish() async throws {
    Reader.warm()
    let image = draw(300, 80) {
        ("Requeue" as NSString).draw(at: NSPoint(x: 20, y: 20), withAttributes: [.font: NSFont.systemFont(ofSize: 40)])
    }
    let texts = try await withThrowingTaskGroup(of: String.self) { group in
        for _ in 0..<20 { group.addTask { try await Reader.read(image).text } }
        return try await group.reduce(into: []) { $0.append($1) }
    }
    #expect(texts == Array(repeating: "Requeue", count: 20))
}
