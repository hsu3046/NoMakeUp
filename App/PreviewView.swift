// 보정 결과 미리보기: AVSampleBufferDisplayLayer + 랜드마크 점 오버레이.
// 좌우 반전은 화면 표시에만 적용한다 (설계 5.1 — 송출 영상은 반전하지 않는다).

import AVFoundation
import AppKit
import NoMakeUpKit
import SwiftUI

struct PreviewView: NSViewRepresentable {
    let controller: PreviewController
    let mirrored: Bool

    func makeNSView(context: Context) -> PreviewNSView {
        let view = PreviewNSView()
        controller.sink = view
        return view
    }

    func updateNSView(_ view: PreviewNSView, context: Context) {
        view.mirrored = mirrored
        controller.sink = view
    }
}

final class PreviewNSView: NSView, PreviewSink {
    private let container = CALayer()
    private let displayLayer = AVSampleBufferDisplayLayer()
    private let overlay = CAShapeLayer()
    private var imageSize = CGSize(width: 16, height: 9)
    private var formatDescription: CMVideoFormatDescription?

    var mirrored = true {
        didSet { if oldValue != mirrored { needsLayout = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        displayLayer.videoGravity = .resizeAspect
        overlay.fillColor = NSColor.systemGreen.cgColor
        container.addSublayer(displayLayer)
        container.addSublayer(overlay)
        layer?.addSublayer(container)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) 미지원") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = bounds
        container.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        displayLayer.frame = container.bounds
        overlay.frame = container.bounds
        CATransaction.commit()
    }

    func display(_ pixelBuffer: CVPixelBuffer, landmarks: [Vec2]) {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        if formatDescription == nil || Int(imageSize.width) != width || Int(imageSize.height) != height {
            formatDescription = nil
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &formatDescription)
            imageSize = CGSize(width: width, height: height)
        }
        guard let formatDescription else { return }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: pixelBuffer, formatDescription: formatDescription,
            sampleTiming: &timing, sampleBufferOut: &sampleBuffer)
        guard let sampleBuffer else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }

        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sampleBuffer)

        drawLandmarks(landmarks)
    }

    /// 이미지 픽셀 좌표(원점 왼쪽 위) → 레이어 좌표(원점 왼쪽 아래, resizeAspect 영역 안).
    private func drawLandmarks(_ points: [Vec2]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard !points.isEmpty else {
            overlay.path = nil
            return
        }
        let rect = AVMakeRect(aspectRatio: imageSize, insideRect: container.bounds)
        let sx = rect.width / imageSize.width
        let sy = rect.height / imageSize.height
        let path = CGMutablePath()
        let dot: CGFloat = 2.5
        for p in points {
            let x = rect.minX + CGFloat(p.x) * sx
            let y = rect.maxY - CGFloat(p.y) * sy
            path.addEllipse(in: CGRect(x: x - dot, y: y - dot, width: dot * 2, height: dot * 2))
        }
        overlay.path = path
    }
}
