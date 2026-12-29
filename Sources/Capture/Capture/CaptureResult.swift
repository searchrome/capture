import AppKit

struct CaptureResult {
    let image: CGImage
    /// Global CG points: origin at the primary display's top-left, y increasing down.
    let rect: CGRect
    let displayID: CGDirectDisplayID
    let scale: CGFloat

    func llmImage(maxSide: Int, compressed: Bool = false) -> (data: Data, size: CGSize) {
        precondition(maxSide >= 1)
        let longestSide = CGFloat(max(image.width, image.height))
        let factor = min(1, CGFloat(maxSide) / longestSide)
        let width = max(1, Int((CGFloat(image.width) * factor).rounded(.down)))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded(.down)))
        let output: CGImage
        if width == image.width && height == image.height {
            output = image
        } else {
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { preconditionFailure("Unable to allocate resized capture") }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let resized = context.makeImage() else {
                preconditionFailure("Unable to resize capture")
            }
            output = resized
        }
        let bitmap = NSBitmapImageRep(cgImage: output)
        let data = compressed ? bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
            : bitmap.representation(using: .png, properties: [:])
        guard let data else {
            preconditionFailure("Unable to encode capture as PNG")
        }
        return (data, CGSize(width: width, height: height))
    }

    /// Pads the capture at the top-left of a 1:1 square canvas so vision models that normalize
    /// 0–1000 coordinates to a square grid cannot compress y on wide selections (or x on tall ones).
    func squareLLMImage(maxSide: Int, compressed: Bool = false) -> (data: Data, contentRatio: CGSize) {
        precondition(maxSide >= 1)
        let longestSide = CGFloat(max(image.width, image.height))
        let factor = min(1, CGFloat(maxSide) / longestSide)
        let contentWidth = max(1, Int((CGFloat(image.width) * factor).rounded(.down)))
        let contentHeight = max(1, Int((CGFloat(image.height) * factor).rounded(.down)))
        let squareSide = max(contentWidth, contentHeight)

        guard let context = CGContext(
            data: nil, width: squareSide, height: squareSide, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { preconditionFailure("Unable to allocate square capture") }
        context.setFillColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: squareSide, height: squareSide))
        context.interpolationQuality = .high
        // CGContext origin is bottom-left; draw at top-left of the exported image.
        context.draw(
            image,
            in: CGRect(x: 0, y: squareSide - contentHeight, width: contentWidth, height: contentHeight)
        )
        guard let squared = context.makeImage() else {
            preconditionFailure("Unable to render square capture")
        }
        let bitmap = NSBitmapImageRep(cgImage: squared)
        let data = compressed ? bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            : bitmap.representation(using: .png, properties: [:])
        guard let data else {
            preconditionFailure("Unable to encode square capture")
        }
        let ratio = CGSize(
            width: CGFloat(contentWidth) / CGFloat(squareSide),
            height: CGFloat(contentHeight) / CGFloat(squareSide)
        )
        return (data, ratio)
    }

    /// `pixel` uses the sent image's top-left origin; `sentImageSize` is returned by llmImage.
    func screenPoint(for pixel: CGPoint, sentImageSize: CGSize) -> CGPoint {
        precondition(sentImageSize.width > 0 && sentImageSize.height > 0)
        return CGPoint(
            x: rect.minX + pixel.x * rect.width / sentImageSize.width,
            y: rect.minY + pixel.y * rect.height / sentImageSize.height
        )
    }
}
