// 앱과 카메라 확장이 함께 쓰는 값. 두 타깃에 모두 들어간다.
// Copyright (C) 2026 AIB Inc. (https://www.aib.vote) — GPL-3.0

import CoreMedia
import Foundation

enum VirtualCameraIDs {
    /// 확장 번들 ID. 확장 번들 이름(.systemextension 앞부분)과 같아야 활성화된다 (Apple DTS).
    static let extensionBundleID = "space.knowai.nomakeup.camera"

    /// 통화 앱의 카메라 목록에 보이는 이름.
    static let deviceName = "NoMakeUp Camera"
    /// 장치 고유 ID. AVCaptureDevice.uniqueID·CMIO 장치 UID 로 그대로 보인다.
    /// 바꾸면 통화 앱이 기억한 카메라 선택이 풀리므로 고정한다.
    static let deviceUUID = UUID(uuidString: "0AB89137-6A92-48EE-986F-77007BA794A5")!
    static let sourceStreamUUID = UUID(uuidString: "527A5CC3-0BAB-40A2-8913-21505188A8E1")!
    static let sinkStreamUUID = UUID(uuidString: "013C2084-5517-411B-848B-FE6C391052BC")!

    /// 스트림 이름. 앱은 이 이름으로 싱크 스트림을 찾는다.
    static let sourceStreamName = "NoMakeUp Camera.video"
    static let sinkStreamName = "NoMakeUp Camera.sink"

    /// 내보내는 영상 형식. 확장이 시작할 때 고정되므로 앱이 이 크기로 맞춰 보낸다.
    static let width: Int32 = 1920
    static let height: Int32 = 1080
    static let frameRate: Int32 = 30
    static let pixelFormat = kCVPixelFormatType_32BGRA
}
