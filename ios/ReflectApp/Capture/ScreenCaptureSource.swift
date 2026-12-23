import CoreVideo
import Foundation

/// Protocol abstraction for screen capture, enabling future ScreenCaptureKit migration.
protocol ScreenCaptureSource: AnyObject {
    var onFrame: ((CVPixelBuffer, Int64) -> Void)? { get set }
    var onStopped: (() -> Void)? { get set }
    func start()
    func stop()
}

/// Reads NV12 or BGRA frames produced by ReflectBroadcastExtension via App Group container + Darwin notifications.
final class ReplayKitAppGroupSource: ScreenCaptureSource {
    var onFrame: ((CVPixelBuffer, Int64) -> Void)?
    var onStopped: (() -> Void)?

    private let appGroupID = Bundle.main.object(forInfoDictionaryKey: "ReflectAppGroup") as? String ?? ""
    private let frameFileName = "reflect_frame.bin"
    private var isRunning = false
    private let queue = DispatchQueue(label: "com.reflect.app.captureReader", qos: .userInteractive)

    private var frameURL: URL? {
        guard !appGroupID.isEmpty else { return nil }
        return FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(frameFileName)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let source = Unmanaged<ReplayKitAppGroupSource>.fromOpaque(observer).takeUnretainedValue()
                source.readLatestFrame()
            },
            "com.reflect.app.frameReady" as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let source = Unmanaged<ReplayKitAppGroupSource>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async {
                    source.onStopped?()
                }
            },
            "com.reflect.app.broadcastFinished" as CFString,
            nil,
            .deliverImmediately
        )
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveEveryObserver(center, observer)
        if let url = frameURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func readLatestFrame() {
        queue.async { [weak self] in
            guard let self, self.isRunning, let url = self.frameURL,
                  let data = try? Data(contentsOf: url), data.count > 20 else {
                return
            }

            let format = data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: OSType.self).littleEndian }
            let width = data.withUnsafeBytes { $0.load(fromByteOffset: 4, as: Int32.self).littleEndian }
            let height = data.withUnsafeBytes { $0.load(fromByteOffset: 8, as: Int32.self).littleEndian }
            let plane0Bpr = data.withUnsafeBytes { $0.load(fromByteOffset: 12, as: Int32.self).littleEndian }
            let plane1Bpr = data.withUnsafeBytes { $0.load(fromByteOffset: 16, as: Int32.self).littleEndian }
            guard width > 0, height > 0, plane0Bpr > 0 else { return }

            var pixelBuffer: CVPixelBuffer?
            let attrs: [String: Any] = [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                Int(width),
                Int(height),
                format,
                attrs as CFDictionary,
                &pixelBuffer
            )
            guard status == kCVReturnSuccess, let pb = pixelBuffer else { return }

            CVPixelBufferLockBaseAddress(pb, [])
            defer { CVPixelBufferUnlockBaseAddress(pb, []) }

            if plane1Bpr > 0, CVPixelBufferIsPlanar(pb), CVPixelBufferGetPlaneCount(pb) >= 2 {
                let ySize = Int(plane0Bpr) * Int(height)
                let uvHeight = Int(CVPixelBufferGetHeightOfPlane(pb, 1))
                let uvSize = Int(plane1Bpr) * uvHeight
                guard data.count >= 20 + ySize + uvSize,
                      let dstY = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
                      let dstUV = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else {
                    return
                }
                let dstYBpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
                let dstUVBpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)

                data.withUnsafeBytes { raw in
                    guard let srcY = raw.baseAddress?.advanced(by: 20) else { return }
                    let srcUV = srcY.advanced(by: ySize)
                    let yRowBytes = min(Int(plane0Bpr), dstYBpr)
                    for row in 0..<Int(height) {
                        memcpy(dstY.advanced(by: row * dstYBpr), srcY.advanced(by: row * Int(plane0Bpr)), yRowBytes)
                    }
                    let uvRowBytes = min(Int(plane1Bpr), dstUVBpr)
                    for row in 0..<uvHeight {
                        memcpy(dstUV.advanced(by: row * dstUVBpr), srcUV.advanced(by: row * Int(plane1Bpr)), uvRowBytes)
                    }
                }
            } else {
                let expectedBytes = Int(plane0Bpr) * Int(height)
                guard data.count >= 20 + expectedBytes,
                      let dst = CVPixelBufferGetBaseAddress(pb) else {
                    return
                }
                let dstBpr = CVPixelBufferGetBytesPerRow(pb)
                data.withUnsafeBytes { raw in
                    guard let srcBase = raw.baseAddress?.advanced(by: 20) else { return }
                    let rowBytes = min(Int(plane0Bpr), dstBpr)
                    for row in 0..<Int(height) {
                        memcpy(dst.advanced(by: row * dstBpr), srcBase.advanced(by: row * Int(plane0Bpr)), rowBytes)
                    }
                }
            }

            let tsNs = Int64(DispatchTime.now().uptimeNanoseconds)
            self.onFrame?(pb, tsNs)
        }
    }
}
