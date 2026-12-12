#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import CoreImage

/// Scale directly into small, reusable video buffers. The app's inline
/// Metal renderers remain paused for the whole background interval.
actor VNCPictureRenderer {
    private let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var size = CGSize.zero

    func render(_ image: CIImage) -> CMSampleBuffer? {
        let extent = image.extent
        guard !extent.isNull, !extent.isInfinite, !extent.isEmpty,
              extent.origin.x.isFinite, extent.origin.y.isFinite,
              let sourceWidth = Int(exactly: extent.width.rounded(.up)),
              let sourceHeight = Int(exactly: extent.height.rounded(.up)) else { return nil }
        let (width, height) = RemoteScreenSnapshotCodec.scaledSize(
            width: sourceWidth, height: sourceHeight, maxDimension: 1024)
        guard width > 0, height > 0 else { return nil }
        let target = CGSize(width: width, height: height)
        if pool == nil || size != target {
            let attributes: [CFString: Any] = [
                kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else {
                return nil
            }
            size = target
        }
        var buffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        let scaled = image.transformed(by: CGAffineTransform(
            scaleX: target.width / extent.width, y: target.height / extent.height)
            .translatedBy(x: -extent.minX, y: -extent.minY))
        context.render(scaled, to: buffer, bounds: CGRect(origin: .zero, size: target),
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClock.hostTimeClock.time,
                                        decodeTimeStamp: .invalid)
        guard let format = try? CMVideoFormatDescription(imageBuffer: buffer),
              let sample = try? CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
        else { return nil }
        sample.sampleAttachments[0][.displayImmediately] = true
        return sample
    }
}
#endif
