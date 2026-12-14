import AppKit
import JugiMenuCore
import Testing

@Test(arguments: IconLook.allCases)
func eachLookIsAnEighteenPointTemplateThatStaysVector(_ look: IconLook) {
    let image = look.image
    #expect(image.isTemplate)
    #expect(image.size == NSSize(width: 18, height: 18))
    #expect(image.representations.contains { $0 is NSPDFImageRep })
}

@MainActor
@Test
func theThreeLooksDrawThreeDifferentShapes() {
    let shapes = IconLook.allCases.map { coverage(of: $0.image) }
    #expect(shapes.allSatisfy { $0.contains { $0 > 0 } })
    #expect(Set(shapes).count == IconLook.allCases.count)
}

/// The alpha of each pixel of the image drawn at one pixel to the point.
@MainActor
private func coverage(of image: NSImage) -> [UInt8] {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 18, pixelsHigh: 18, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 18 * 4, bitsPerPixel: 32
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
    NSGraphicsContext.restoreGraphicsState()
    return stride(from: 3, to: 18 * 18 * 4, by: 4).map { bitmap.bitmapData![$0] }
}
