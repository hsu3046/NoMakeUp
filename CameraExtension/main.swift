// NoMakeUp Camera — Core Media I/O 카메라 확장 진입점.
// 이 프로세스는 보정을 하지 않는다. NoMakeUp 앱이 보정한 프레임을 싱크 스트림으로 받아
// 통화 앱이 읽는 소스 스트림으로 넘기기만 한다 (D-003).
// Copyright (C) 2026 AIB Inc. (https://www.aib.vote) — GPL-3.0

import CoreMediaIO
import Foundation

let providerSource = CameraProviderSource(clientQueue: nil)
CMIOExtensionProvider.startService(provider: providerSource.provider)
CFRunLoopRun()
