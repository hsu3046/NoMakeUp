// swift-tools-version: 6.0
// NoMakeUpKit — 얼굴 보정 파이프라인 (캡처 → 랜드마크 → 평활 → 리그 → 변형)
// 앱과 측정 도구(nomakeup-bench)가 같은 코드를 쓴다.
// Copyright (C) 2026 AIB Inc. (https://www.aib.vote) — GPL-3.0

import PackageDescription

let package = Package(
    name: "NoMakeUpKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NoMakeUpKit", targets: ["NoMakeUpKit"]),
        .executable(name: "nomakeup-bench", targets: ["NoMakeUpBench"]),
    ],
    targets: [
        .target(name: "NoMakeUpKit"),
        .executableTarget(name: "NoMakeUpBench", dependencies: ["NoMakeUpKit"]),
        .testTarget(name: "NoMakeUpKitTests", dependencies: ["NoMakeUpKit"]),
    ]
)
