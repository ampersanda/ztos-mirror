import AVFoundation

/// Writes the phone's picture to an H.264 .mp4 as it arrives. Frames come only
/// when the screen changes, so each one is stamped with the time it came at.
final class Recorder {
    let url: URL
    let began = Date()
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let (w, h): (Int, Int)
    private let start = CACurrentMediaTime()
    private var last: CVPixelBuffer?
    private var lastTime = CMTime.invalid
    private let lock = NSLock()
    private var done = false

    init(url: URL, width: Int, height: Int) throws {
        self.url = url
        (w, h) = (width & ~1, height & ~1)  // H.264 wants even sizes
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
    }

    private func append(_ buffer: CVPixelBuffer) {
        var t = CMTime(seconds: CACurrentMediaTime() - start, preferredTimescale: 600)
        if lastTime.isValid, t <= lastTime { t = lastTime + CMTime(value: 1, timescale: 600) }
        guard input.isReadyForMoreMediaData, adaptor.append(buffer, withPresentationTime: t) else { return }
        lastTime = t
    }

    /// One frame: blue, green, red, unused, `width` pixels a row. A frame of another size is left out.
    func add(_ pixels: Data, width: Int, height: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !done, width & ~1 == w, height & ~1 == h, let pool = adaptor.pixelBufferPool else { return }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        let (to, stride) = (CVPixelBufferGetBaseAddress(buffer)!, CVPixelBufferGetBytesPerRow(buffer))
        pixels.withUnsafeBytes { from in
            for row in 0..<h { memcpy(to + row * stride, from.baseAddress! + row * width * 4, w * 4) }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        append(buffer)
        last = buffer
    }

    /// `then` is called on the main queue with whether the file is good.
    func finish(_ then: @escaping (Bool) -> Void) {
        lock.lock()
        done = true
        if let last { append(last) }  // so the film is as long as the recording was
        lock.unlock()
        input.markAsFinished()
        writer.finishWriting { DispatchQueue.main.async { then(self.writer.status == .completed) } }
    }
}
