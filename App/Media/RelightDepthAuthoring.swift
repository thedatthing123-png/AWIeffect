import AVFoundation
import CoreImage
import CoreML
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The bundled model is loaded only while making a depth asset. The renderer samples the finished media pass.
enum RelightDepthAuthoring {
    static let modelName = "DepthAnythingV2SmallF16"
    static let clipLimit = 8.0

    static var available: Bool { Bundle.main.url(forResource: modelName, withExtension: "mlmodelc") != nil }

    enum Failure: LocalizedError {
        case missingModel, unreadable, tooLong, output, writer

        var errorDescription: String? {
            switch self {
            case .missingModel: return "This build has no on-device depth model. Generate Relief or import a depth map."
            case .unreadable: return "AWIeffect couldn’t read the source media."
            case .tooLong: return "Estimated Depth supports source clips up to eight seconds. Use live Relief for longer sources."
            case .output: return "AWIeffect couldn’t create a depth image from this frame."
            case .writer: return "AWIeffect couldn’t write the depth video."
            }
        }
    }

    static func generate(source: URL, video: Bool, progress: @Sendable (Double) -> Void) async throws -> URL {
        guard let url = Bundle.main.url(forResource: modelName, withExtension: "mlmodelc") else { throw Failure.missingModel }
        let configuration = MLModelConfiguration()
        #if targetEnvironment(simulator)
        configuration.computeUnits = .cpuOnly
        #else
        configuration.computeUnits = .cpuAndNeuralEngine
        #endif
        let estimator = try Estimator(model: MLModel(contentsOf: url, configuration: configuration))
        let result = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(video ? "mp4" : "png")
        do {
            if video {
                try await makeMovie(source: source, result: result, estimator: estimator, progress: progress)
            } else {
                guard let image = CIImage(contentsOf: source, options: [.applyOrientationProperty: true]) else { throw Failure.unreadable }
                try Task.checkCancellation()
                let depth = try estimator.depth(image, highPrecision: true)
                try Task.checkCancellation()
                guard let destination = CGImageDestinationCreateWithURL(result as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw Failure.output }
                CGImageDestinationAddImage(destination, depth, nil)
                guard CGImageDestinationFinalize(destination) else { throw Failure.output }
                progress(1)
            }
            return result
        } catch {
            try? FileManager.default.removeItem(at: result)
            throw error
        }
    }

    private static func makeMovie(source: URL, result: URL, estimator: Estimator,
                                  progress: @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.unreadable }
        let duration = try await asset.load(.duration)
        let seconds = duration.seconds
        guard seconds.isFinite, seconds > 0 else { throw Failure.unreadable }
        guard seconds <= clipLimit + 0.01 else { throw Failure.tooLong }
        let nominal = Double(try await track.load(.nominalFrameRate))
        let rate = min(30, max(1, nominal.isFinite && nominal > 0 ? nominal : 30))
        let count = max(1, Int(ceil(seconds * rate)))
        let size = try await track.load(.naturalSize)
        let orientation = try await track.load(.preferredTransform)
        let oriented = CGRect(origin: .zero, size: size).applying(orientation)
        let longest = max(oriented.width, oriented.height)
        guard longest.isFinite, longest > 0, min(oriented.width, oriented.height) > 0 else { throw Failure.unreadable }
        let k = min(1, 512 / longest)
        let width = max(16, Int((oriented.width * k / 2).rounded()) * 2)
        let height = max(16, Int((oriented.height * k / 2).rounded()) * 2)
        let frames = AVAssetImageGenerator(asset: asset)
        frames.appliesPreferredTrackTransform = true
        frames.maximumSize = CGSize(width: 704, height: 704)
        frames.requestedTimeToleranceBefore = .zero
        frames.requestedTimeToleranceAfter = .zero

        let writer = try AVAssetWriter(outputURL: result, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 5_000_000,
                                              AVVideoAllowFrameReorderingKey: false,
                                              AVVideoMaxKeyFrameIntervalDurationKey: 1]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { throw Failure.writer }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.writer }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        for frame in 0..<count {
            try Task.checkCancellation()
            let timestamp = CMTime(seconds: Double(frame) / rate, preferredTimescale: 60000)
            let delivered = try await frames.image(at: timestamp)
            let gray = try estimator.depth(CIImage(cgImage: delivered.image))
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw writer.error ?? Failure.writer }
                try await Task.sleep(for: .milliseconds(12))
            }
            guard let pool = adaptor.pixelBufferPool else { throw Failure.writer }
            var output: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess, let output else { throw Failure.writer }
            let map = CIImage(cgImage: gray)
            let scaled = map.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / map.extent.width,
                                                              y: CGFloat(height) / map.extent.height))
            estimator.context.render(scaled, to: output)
            guard adaptor.append(output, withPresentationTime: timestamp) else { throw writer.error ?? Failure.writer }
            progress(Double(frame + 1) / Double(count))
        }
        writer.endSession(atSourceTime: duration)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.writer }
    }

    private final class Estimator {
        let context = CIContext(options: [.cacheIntermediates: false])
        let model: MLModel
        let input: CVPixelBuffer
        let extent: CGRect
        private var range: (near: Float, far: Float)?

        init(model: MLModel) throws {
            guard let spec = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint,
                  spec.pixelsWide > 0, spec.pixelsHigh > 0 else { throw Failure.output }
            var input: CVPixelBuffer?
            guard CVPixelBufferCreate(nil, spec.pixelsWide, spec.pixelsHigh, spec.pixelFormatType,
                                      [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &input) == kCVReturnSuccess,
                  let input else { throw Failure.output }
            self.model = model
            self.input = input
            extent = CGRect(x: 0, y: 0, width: CGFloat(spec.pixelsWide), height: CGFloat(spec.pixelsHigh))
        }

        func depth(_ image: CIImage, highPrecision: Bool = false) throws -> CGImage {
            let bounds = image.extent
            guard !bounds.isEmpty, !bounds.isInfinite else { throw Failure.unreadable }
            let k = min(extent.width / bounds.width, extent.height / bounds.height)
            let content = CGRect(x: (extent.width - bounds.width * k) / 2, y: (extent.height - bounds.height * k) / 2,
                                 width: bounds.width * k, height: bounds.height * k)
            let fitted = image.transformed(by: CGAffineTransform(a: k, b: 0, c: 0, d: k,
                                                                 tx: content.minX - bounds.minX * k, ty: content.minY - bounds.minY * k))
            // The edge padding keeps the source framing and avoids artificial black bars in the model input.
            context.render(fitted.clampedToExtent().cropped(to: extent), to: input)
            let features = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: input)])
            let result = try model.prediction(from: features)
            guard let buffer = result.featureValue(for: "depth")?.imageBufferValue else { throw Failure.output }
            let image = CIImage(cvPixelBuffer: buffer)
            let crop = CGRect(x: content.minX * image.extent.width / extent.width, y: content.minY * image.extent.height / extent.height,
                              width: content.width * image.extent.width / extent.width, height: content.height * image.extent.height / extent.height)
                .integral.intersection(image.extent)
            guard !crop.isNull, !crop.isEmpty else { throw Failure.output }
            let width = Int(crop.width), height = Int(crop.height)
            guard width > 0, height > 0 else { throw Failure.output }
            var values = [Float](repeating: 0, count: width * height)
            values.withUnsafeMutableBytes { bytes in
                if let base = bytes.baseAddress {
                    context.render(image, toBitmap: base, rowBytes: width * MemoryLayout<Float>.stride,
                                   bounds: crop, format: .Rf, colorSpace: nil)
                }
            }
            let sorted = stride(from: 0, to: values.count, by: 17).map { values[$0] }.filter(\.isFinite).sorted()
            guard !sorted.isEmpty else { throw Failure.output }
            let far = sorted[sorted.count / 100], near = sorted[sorted.count - 1 - sorted.count / 100]
            let old = range ?? (near: near, far: far)
            let next = (near: old.near * 0.86 + near * 0.14, far: old.far * 0.86 + far * 0.14)
            range = next
            let scale = max(0.0001, next.near - next.far)
            let normalized = values.map { value in
                value.isFinite ? min(1, max(0, (value - next.far) / scale)) : 0
            }
            let pixels: Data
            if highPrecision {
                let samples = normalized.map { UInt16(($0 * 65_535).rounded()).littleEndian }
                pixels = samples.withUnsafeBufferPointer { Data(buffer: $0) }
            } else {
                pixels = Data(normalized.map { UInt8(($0 * 255).rounded()) })
            }
            let bits = highPrecision ? 16 : 8
            let info: CGBitmapInfo = highPrecision ? .byteOrder16Little : []
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let map = CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits,
                                    bytesPerRow: width * (bits / 8),
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: info,
                                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
                throw Failure.output
            }
            return map
        }
    }
}
