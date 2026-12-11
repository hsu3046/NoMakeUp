// 보정된 프레임을 NoMakeUp Camera 확장의 싱크 스트림에 넣는다.
//
// 스레드: send·connect 는 모두 CameraSource.queue (직렬) 에서만 부른다. 그래서 잠금이 필요 없다.
// 화면에 보일 상태(status)만 잠금으로 보호해 메인 스레드가 읽는다.
//
// 장치 찾기: CoreMediaIO C API 로 장치 UID(VirtualCameraIDs.deviceUUID)를 찾고,
// 그 장치의 스트림 중 이름이 sinkStreamName 인 것에 버퍼 큐를 연다.
// Copyright (C) 2026 AIB Inc. (https://www.aib.vote) — GPL-3.0

import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation
import VideoToolbox

final class VirtualCameraOutput: @unchecked Sendable {
    enum Status: Equatable, Sendable {
        /// 확장 장치가 아직 없다 (미설치·미승인·확장 프로세스 미실행)
        case notFound
        /// 싱크 스트림에 연결해 프레임을 보내는 중
        case sending
        case failed(String)
    }

    // MARK: 메인에서 읽는 상태

    private let statusLock = NSLock()
    private var _status: Status = .notFound
    private var _framesSent = 0

    var status: Status { statusLock.withLock { _status } }
    var framesSent: Int { statusLock.withLock { _framesSent } }

    private func setStatus(_ status: Status) {
        statusLock.withLock { _status = status }
    }

    // MARK: 처리 큐 전용 상태

    private var deviceID: CMIODeviceID = 0
    private var streamID: CMIOStreamID = 0
    private var queue: CMSimpleQueue?
    private var lastLookup: Double = -.infinity
    private var lastValidation: Double = -.infinity

    private var transfer: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var formatDescription: CMVideoFormatDescription?
    private var formatSize: (Int, Int) = (0, 0)

    /// 장치가 없을 때 다시 찾는 간격. 찾기 자체는 짧지만 매 프레임 할 일은 아니다.
    private let lookupInterval = 1.0
    /// 연결된 장치가 아직 있는지 확인하는 간격 (확장이 다시 설치되면 장치·스트림 ID 가 바뀐다)
    private let validationInterval = 2.0

    /// 보정된 프레임 한 장을 보낸다. 큐가 차 있으면(확장이 아직 못 가져감) 이번 장은 버린다.
    func send(_ pixelBuffer: CVPixelBuffer) {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        connectIfNeeded(now: now.seconds)
        guard let queue else { return }
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return }
        guard let frame = conformed(pixelBuffer),
              let sampleBuffer = makeSampleBuffer(frame, time: now) else { return }
        // 큐는 포인터만 담는다. 꺼내는 쪽(CMIO)이 release 한다.
        let status = CMSimpleQueueEnqueue(queue, element: UnsafeRawPointer(Unmanaged.passRetained(sampleBuffer).toOpaque()))
        if status != noErr {
            Unmanaged.passUnretained(sampleBuffer).release()
            return
        }
        statusLock.withLock { _framesSent += 1 }
    }

    /// 앱을 끄거나 카메라를 멈출 때.
    func disconnect() {
        if deviceID != 0, streamID != 0 {
            CMIODeviceStopStream(deviceID, streamID)
        }
        deviceID = 0
        streamID = 0
        queue = nil
        lastLookup = -.infinity
        setStatus(.notFound)
    }

    // MARK: 연결

    private func connectIfNeeded(now: Double) {
        if queue != nil {
            guard now - lastValidation >= validationInterval else { return }
            lastValidation = now
            if Self.findDevice() != deviceID { disconnect() } else { return }
        }
        guard now - lastLookup >= lookupInterval else { return }
        lastLookup = now

        guard let device = Self.findDevice() else {
            setStatus(.notFound)
            return
        }
        guard let stream = Self.findSinkStream(of: device) else {
            setStatus(.failed("싱크 스트림을 찾지 못했습니다"))
            return
        }
        var unmanaged: Unmanaged<CMSimpleQueue>?
        // 큐 변경 알림은 쓰지 않는다 (매 프레임 남은 칸을 직접 본다)
        let copyStatus = CMIOStreamCopyBufferQueue(stream, { _, _, _ in }, nil, &unmanaged)
        guard copyStatus == noErr, let unmanaged else {
            setStatus(.failed("버퍼 큐를 열지 못했습니다 (\(copyStatus))"))
            return
        }
        let startStatus = CMIODeviceStartStream(device, stream)
        guard startStatus == noErr else {
            unmanaged.release()
            setStatus(.failed("싱크 스트림을 시작하지 못했습니다 (\(startStatus))"))
            return
        }
        deviceID = device
        streamID = stream
        queue = unmanaged.takeRetainedValue()
        lastValidation = now
        setStatus(.sending)
    }

    private static func findDevice() -> CMIODeviceID? {
        let devices: [CMIOObjectID] = CMIOProperty.array(
            of: CMIOObjectID(kCMIOObjectSystemObject), selector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        return devices.first { id in
            CMIOProperty.string(of: id, selector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceUID))
                == VirtualCameraIDs.deviceUUID.uuidString
        }
    }

    private static func findSinkStream(of device: CMIODeviceID) -> CMIOStreamID? {
        let streams: [CMIOStreamID] = CMIOProperty.array(
            of: device, selector: CMIOObjectPropertySelector(kCMIODevicePropertyStreams))
        return streams.first { id in
            CMIOProperty.string(of: id, selector: CMIOObjectPropertySelector(kCMIOObjectPropertyName))
                == VirtualCameraIDs.sinkStreamName
        }
    }

    // MARK: 프레임 변환

    /// 확장이 알리는 형식(1920×1080 BGRA)과 다르면 비율을 지켜 맞춘다 (남는 곳은 검은 띠).
    private func conformed(_ pixelBuffer: CVPixelBuffer) -> CVPixelBuffer? {
        let width = Int(VirtualCameraIDs.width)
        let height = Int(VirtualCameraIDs.height)
        if CVPixelBufferGetWidth(pixelBuffer) == width, CVPixelBufferGetHeight(pixelBuffer) == height,
           CVPixelBufferGetPixelFormatType(pixelBuffer) == VirtualCameraIDs.pixelFormat {
            return pixelBuffer
        }
        if transfer == nil {
            var session: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr,
                  let session else { return nil }
            VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode,
                                 value: kVTScalingMode_Letterbox)
            transfer = session
        }
        if pool == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: VirtualCameraIDs.pixelFormat,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        }
        guard let pool, let transfer else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess, let output,
              VTPixelTransferSessionTransferImage(transfer, from: pixelBuffer, to: output) == noErr else { return nil }
        return output
    }

    private func makeSampleBuffer(_ pixelBuffer: CVPixelBuffer, time: CMTime) -> CMSampleBuffer? {
        let size = (CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer))
        if formatDescription == nil || formatSize != size {
            formatDescription = nil
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                         formatDescriptionOut: &formatDescription)
            formatSize = size
        }
        guard let formatDescription else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: VirtualCameraIDs.frameRate),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                 formatDescription: formatDescription, sampleTiming: &timing,
                                                 sampleBufferOut: &sampleBuffer)
        return sampleBuffer
    }
}

/// CMIO 속성 읽기 도우미 (전역 범위·주 요소).
enum CMIOProperty {
    private static func address(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector,
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    static func array<T: FixedWidthInteger>(of object: CMIOObjectID, selector: CMIOObjectPropertySelector) -> [T] {
        var address = address(selector)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var values = [T](repeating: 0, count: Int(size) / MemoryLayout<T>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, &values) == noErr else { return [] }
        return Array(values.prefix(Int(used) / MemoryLayout<T>.size))
    }

    static func string(of object: CMIOObjectID, selector: CMIOObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
