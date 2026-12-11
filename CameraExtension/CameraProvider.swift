// 장치 하나(NoMakeUp Camera)에 스트림 둘:
//   소스 스트림 — 통화 앱이 읽는다
//   싱크 스트림 — NoMakeUp 앱이 보정한 프레임을 넣는다
// 싱크로 들어온 프레임을 받는 즉시 소스로 넘긴다 (쌓지 않는다 — 추가 지연 1프레임 이내).
// 앱 프레임이 0.5초 넘게 끊기면 "앱을 실행해 주십시오" 안내 화면을 30fps 로 내보낸다.
//
// 스레드: CMIO 콜백은 프레임워크 큐에서 오므로 상태는 전부 CameraDevice.queue (직렬) 에서만 만진다.
// Copyright (C) 2026 AIB Inc. (https://www.aib.vote) — GPL-3.0

import CoreMediaIO
import CoreText
import Foundation
import IOKit.audio
import os

private let log = Logger(subsystem: VirtualCameraIDs.extensionBundleID, category: "camera")

/// 호스트 시계 기준 현재 시각 (나노초). 스트림 시계 종류가 hostTime 이다.
private func hostTimeNanoseconds() -> UInt64 {
    UInt64(max(0, CMClockGetTime(CMClockGetHostTimeClock()).seconds * 1_000_000_000))
}

// MARK: - 공급자

final class CameraProviderSource: NSObject, CMIOExtensionProviderSource, @unchecked Sendable {
    private(set) var provider: CMIOExtensionProvider!
    private var deviceSource: CameraDevice!

    init(clientQueue: DispatchQueue?) {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        deviceSource = CameraDevice()
        do {
            try provider.addDevice(deviceSource.device)
        } catch {
            // 장치를 못 붙이면 확장이 쓸모없다. 로그만 남기고 프로세스는 유지한다 (시스템이 재시작을 반복하지 않게)
            log.error("장치 추가 실패: \(error.localizedDescription, privacy: .public)")
        }
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let result = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) {
            result.manufacturer = "AIB Inc."
        }
        return result
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}

// MARK: - 장치

final class CameraDevice: NSObject, CMIOExtensionDeviceSource, @unchecked Sendable {
    let queue = DispatchQueue(label: "nomakeup.camera.device", qos: .userInteractive)
    private(set) var device: CMIOExtensionDevice!

    private var sourceStream: CMIOExtensionStream!
    private var sinkStream: CMIOExtensionStream!
    private var sourceStreamSource: StreamSource!
    private var sinkStreamSource: StreamSource!
    private let formatDescription: CMVideoFormatDescription
    private let frameDuration = CMTime(value: 1, timescale: VirtualCameraIDs.frameRate)

    // 아래 상태는 queue 에서만 읽고 쓴다
    private var sourceStreaming = false
    private var sinkClient: CMIOExtensionClient?
    /// 싱크 소비 루프 세대. 다시 시작하면 옛 루프가 스스로 멈춘다.
    private var sinkGeneration = 0
    private var lastAppFrameNanos: UInt64 = 0
    private var placeholderTimer: DispatchSourceTimer?
    private var placeholder: CMSampleBuffer?

    /// 앱 프레임이 이만큼 끊기면 안내 화면으로 바꾼다.
    private let appFrameTimeoutNanos: UInt64 = 500_000_000

    override init() {
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                       codecType: VirtualCameraIDs.pixelFormat,
                                       width: VirtualCameraIDs.width, height: VirtualCameraIDs.height,
                                       extensions: nil, formatDescriptionOut: &description)
        formatDescription = description!
        super.init()

        device = CMIOExtensionDevice(localizedName: VirtualCameraIDs.deviceName,
                                     deviceID: VirtualCameraIDs.deviceUUID,
                                     legacyDeviceID: VirtualCameraIDs.deviceUUID.uuidString,
                                     source: self)

        let format = CMIOExtensionStreamFormat(formatDescription: formatDescription,
                                               maxFrameDuration: frameDuration,
                                               minFrameDuration: frameDuration,
                                               validFrameDurations: nil)

        sourceStreamSource = StreamSource(device: self, format: format, frameDuration: frameDuration, isSink: false)
        sourceStream = CMIOExtensionStream(localizedName: VirtualCameraIDs.sourceStreamName,
                                           streamID: VirtualCameraIDs.sourceStreamUUID,
                                           direction: .source, clockType: .hostTime,
                                           source: sourceStreamSource)
        sinkStreamSource = StreamSource(device: self, format: format, frameDuration: frameDuration, isSink: true)
        sinkStream = CMIOExtensionStream(localizedName: VirtualCameraIDs.sinkStreamName,
                                         streamID: VirtualCameraIDs.sinkStreamUUID,
                                         direction: .sink, clockType: .hostTime,
                                         source: sinkStreamSource)
        do {
            try device.addStream(sourceStream)
            try device.addStream(sinkStream)
        } catch {
            log.error("스트림 추가 실패: \(error.localizedDescription, privacy: .public)")
        }
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let result = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) {
            result.transportType = kIOAudioDeviceTransportTypeVirtual
        }
        if properties.contains(.deviceModel) {
            result.model = VirtualCameraIDs.deviceName
        }
        return result
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}

    // MARK: 소스 스트림 (통화 앱)

    fileprivate func startSource() {
        queue.async { [self] in
            guard !sourceStreaming else { return }
            sourceStreaming = true
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: frameDuration.seconds, leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.tickPlaceholder() }
            timer.resume()
            placeholderTimer = timer
            log.info("소스 스트림 시작")
        }
    }

    fileprivate func stopSource() {
        queue.async { [self] in
            sourceStreaming = false
            placeholderTimer?.cancel()
            placeholderTimer = nil
            log.info("소스 스트림 중지")
        }
    }

    /// 앱 프레임이 끊겼을 때만 안내 화면을 보낸다.
    private func tickPlaceholder() {
        let now = hostTimeNanoseconds()
        guard sourceStreaming, now &- lastAppFrameNanos > appFrameTimeoutNanos else { return }
        if placeholder == nil { placeholder = PlaceholderFrame.make(format: formatDescription) }
        guard let frame = placeholder,
              let timed = PlaceholderFrame.retimed(frame, hostNanos: now, duration: frameDuration) else { return }
        sourceStream.send(timed, discontinuity: [], hostTimeInNanoseconds: now)
    }

    // MARK: 싱크 스트림 (NoMakeUp 앱)

    fileprivate func setSinkClient(_ client: CMIOExtensionClient) {
        queue.async { [self] in sinkClient = client }
    }

    fileprivate func startSink() {
        queue.async { [self] in
            sinkGeneration += 1
            log.info("싱크 스트림 시작")
            consumeNext(generation: sinkGeneration)
        }
    }

    fileprivate func stopSink() {
        queue.async { [self] in
            sinkGeneration += 1
            sinkClient = nil
            log.info("싱크 스트림 중지")
        }
    }

    /// 싱크에서 한 장 받아 소스로 넘기고 바로 다음 장을 기다린다.
    /// 아직 들어온 장이 없으면 5ms 뒤에 다시 묻는다.
    private func consumeNext(generation: Int) {
        guard generation == sinkGeneration, let client = sinkClient else { return }
        sinkStream.consumeSampleBuffer(from: client) { [weak self] sampleBuffer, sequence, discontinuity, _, _ in
            guard let self else { return }
            let box = SampleBox(sampleBuffer)
            self.queue.async {
                guard generation == self.sinkGeneration else { return }
                if let sampleBuffer = box.value {
                    let now = hostTimeNanoseconds()
                    self.sinkStream.notifyScheduledOutputChanged(
                        CMIOExtensionScheduledOutput(sequenceNumber: sequence, hostTimeInNanoseconds: now))
                    self.lastAppFrameNanos = now
                    if self.sourceStreaming {
                        self.sourceStream.send(sampleBuffer, discontinuity: discontinuity, hostTimeInNanoseconds: now)
                    }
                    self.consumeNext(generation: generation)
                } else {
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(5)) {
                        self.consumeNext(generation: generation)
                    }
                }
            }
        }
    }
}

/// CMSampleBuffer 를 다른 큐로 넘길 때만 쓴다. 넘긴 뒤 보낸 쪽은 만지지 않는다.
private struct SampleBox: @unchecked Sendable {
    let value: CMSampleBuffer?
    init(_ value: CMSampleBuffer?) { self.value = value }
}

// MARK: - 스트림

final class StreamSource: NSObject, CMIOExtensionStreamSource, @unchecked Sendable {
    private weak var device: CameraDevice?
    private let format: CMIOExtensionStreamFormat
    private let frameDuration: CMTime
    private let isSink: Bool

    init(device: CameraDevice, format: CMIOExtensionStreamFormat, frameDuration: CMTime, isSink: Bool) {
        self.device = device
        self.format = format
        self.frameDuration = frameDuration
        self.isSink = isSink
    }

    var formats: [CMIOExtensionStreamFormat] { [format] }

    var availableProperties: Set<CMIOExtensionProperty> {
        var set: Set<CMIOExtensionProperty> = [.streamActiveFormatIndex, .streamFrameDuration]
        if isSink {
            set.formUnion([.streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup,
                           .streamSinkBufferUnderrunCount, .streamSinkEndOfData])
        }
        return set
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let result = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { result.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { result.frameDuration = frameDuration }
        if isSink {
            // 앱은 최신 한 장만 넣는다 (쌓으면 지연이 늘어난다)
            if properties.contains(.streamSinkBufferQueueSize) { result.sinkBufferQueueSize = 1 }
            if properties.contains(.streamSinkBuffersRequiredForStartup) { result.sinkBuffersRequiredForStartup = 1 }
            if properties.contains(.streamSinkBufferUnderrunCount) { result.sinkBufferUnderrunCount = 0 }
            if properties.contains(.streamSinkEndOfData) { result.sinkEndOfData = 0 }
        }
        return result
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        // 형식이 하나뿐이라 바꿀 것이 없다
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        if isSink { device?.setSinkClient(client) }
        return true
    }

    func startStream() throws {
        if isSink { device?.startSink() } else { device?.startSource() }
    }

    func stopStream() throws {
        if isSink { device?.stopSink() } else { device?.stopSource() }
    }
}

// MARK: - 안내 화면

enum PlaceholderFrame {
    /// 어두운 배경에 안내 문구. 한 번 그려 두고 시각만 바꿔 다시 보낸다.
    static func make(format: CMVideoFormatDescription) -> CMSampleBuffer? {
        let width = Int(VirtualCameraIDs.width)
        let height = Int(VirtualCameraIDs.height)
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, VirtualCameraIDs.pixelFormat,
                                  attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        context.setFillColor(CGColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        drawCentered("NoMakeUp 앱을 실행해 주십시오", size: 56, alpha: 0.92, y: CGFloat(height) / 2 + 20, in: context, width: width)
        drawCentered("앱이 실행 중이면 보정된 영상이 이곳에 표시됩니다", size: 30, alpha: 0.55, y: CGFloat(height) / 2 - 60, in: context, width: width)

        return wrap(pixelBuffer, format: format)
    }

    private static func drawCentered(_ text: String, size: CGFloat, alpha: CGFloat, y: CGFloat,
                                     in context: CGContext, width: Int) {
        let font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha),
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        context.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2 - bounds.minX, y: y)
        CTLineDraw(line, context)
    }

    private static func wrap(_ pixelBuffer: CVPixelBuffer, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                 formatDescription: format, sampleTiming: &timing,
                                                 sampleBufferOut: &sampleBuffer)
        return sampleBuffer
    }

    /// 같은 이미지에 새 시각을 붙인 사본.
    static func retimed(_ sampleBuffer: CMSampleBuffer, hostNanos: UInt64, duration: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: duration,
                                        presentationTimeStamp: CMTime(value: CMTimeValue(hostNanos), timescale: 1_000_000_000),
                                        decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer,
                                              sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                              sampleBufferOut: &copy)
        return copy
    }
}
