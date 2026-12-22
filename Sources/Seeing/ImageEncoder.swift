import CoreGraphics
import Foundation
import ImageIO
import SwoopShared
import UniformTypeIdentifiers

/// Crops, shrinks and compresses one frame in memory. Nothing is written to disk.
enum ImageEncoder {
    static let quality = 0.7

    static func encode(_ image: CGImage, plan: CropPlan) throws -> ScreenImage {
        let rect = CGRect(x: plan.source.x, y: plan.source.y, width: plan.source.width, height: plan.source.height)
        guard let cropped = image.cropping(to: rect),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: plan.outputWidth,
                  height: plan.outputHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { throw ScreenReadingError.encodingFailed }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: plan.outputWidth, height: plan.outputHeight))

        let data = NSMutableData()
        guard let scaled = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(
                  data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ScreenReadingError.encodingFailed }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, scaled, options)
        guard CGImageDestinationFinalize(destination) else { throw ScreenReadingError.encodingFailed }

        return ScreenImage(
            jpeg: data as Data,
            pixelWidth: plan.outputWidth,
            pixelHeight: plan.outputHeight,
            screenFrame: plan.screenFrame
        )
    }
}
