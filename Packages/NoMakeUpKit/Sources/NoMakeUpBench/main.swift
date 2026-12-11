// nomakeup-bench — Phase 0 측정 도구 (설계 7·8장)
//
// 반드시 Release 로 실행한다:  swift run -c release nomakeup-bench …
// (Debug 는 직접 작성한 Swift 루프만 수십 배 느려져 병목을 잘못 짚게 된다)

import CoreVideo
import Foundation
import NoMakeUpKit

let usage = """
사용법:
  nomakeup-bench <영상 파일> [옵션]     녹화한 얼굴 영상으로 파이프라인 전체를 잰다
  nomakeup-bench --synthetic            얼굴 없이 변형(GPU)과 Vision 호출 비용만 잰다

옵션 (영상):
  --sweep              얼굴 찾기·랜드마크 주기 조합 4가지를 차례로 비교
  --redetect N         얼굴 찾기 주기 (기본 1 = 매 프레임)
  --every N            랜드마크 주기 (기본 1 = 매 프레임)
  --face-width V       -100 ~ 100 (기본 -50)
  --eye V              -100 ~ 100 (기본 50)
  --face-size V --chin V --jaw V --nose-width V --nose-length V
  --mouth-width V --mouth-size V                       -100 ~ 100 (기본 0)
  --skin V             피부 보정 0 ~ 100 (기본 0)
  --brightness V --tone V --redness V                 -100 ~ 100 (기본 0)
  --lip V --eye-bright V                               입술 색·눈 밝기 -100 ~ 100 (기본 0)
  --no-smooth          평활 끔
  --min-cutoff F       One-Euro 정지 차단 주파수 (기본 1.0)
  --beta F             One-Euro 속도 계수 (기본 1.5)
  --max-frames N       예열(처음 15프레임) 뒤 N 프레임만
"""

#if DEBUG
fputs("⚠️  Debug 빌드입니다. 수치를 믿으려면 `swift run -c release nomakeup-bench …` 로 실행하세요.\n\n", stderr)
#endif

nonisolated(unsafe) var args = Array(CommandLine.arguments.dropFirst()) // 최상위 코드에서만 순차적으로 쓴다
func takeValue(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}
func takeFlag(_ flag: String) -> Bool {
    guard let i = args.firstIndex(of: flag) else { return false }
    args.remove(at: i)
    return true
}

if args.isEmpty || takeFlag("--help") || takeFlag("-h") {
    print(usage)
    exit(args.isEmpty ? 1 : 0)
}

// MARK: - 합성 측정

func runSynthetic() throws {
    let width = 1920, height = 1080
    guard let frame = PixelBufferFactory.make(width: width, height: height, fill: { x, y in
        (UInt8(x & 0xFF), UInt8(y & 0xFF), UInt8((x ^ y) & 0xFF), 255)
    }) else { throw VideoFileReaderError.cannotRead("버퍼 생성 실패") }

    let renderer = try WarpRenderer()
    guard let rig = RigBuilder.build(from: SyntheticFace.landmarks(eyeMid: Vec2(960, 470), iod: 230)) else {
        throw VideoFileReaderError.cannotRead("합성 리그 실패")
    }
    let allShape = BeautyParams(faceSize: -1, faceWidth: -1, chinLength: 1, jawline: -1, eyeSize: 1,
                                noseWidth: -1, noseLength: -1, mouthWidth: 1, mouthSize: 1)
    var allBoth = allShape
    allBoth.skinSmooth = 1; allBoth.skinBrightness = 0.5; allBoth.skinTone = 0.5; allBoth.skinRedness = -0.5
    allBoth.lipColor = 1; allBoth.eyeBrightness = 1
    // 확장(목·높은 이마)은 기준색이 있을 때만 켜진다. 측정에서는 고정 기준색으로 켠다
    let cases: [(String, BeautyParams, Bool)] = [
        ("보정 없음 (복사만)", BeautyParams(), false),
        ("얼굴 폭 -100", BeautyParams(faceWidth: -1), false),
        ("눈 +100", BeautyParams(eyeSize: 1), false),
        ("얼굴 폭 -100 + 눈 +100", BeautyParams(faceWidth: -1, eyeSize: 1), false),
        ("형태 전부 극단", allShape, false),
        ("피부만 (스무딩 100)", BeautyParams(skinSmooth: 1), false),
        ("피부만 + 목·이마 확장", BeautyParams(skinSmooth: 1), true),
        ("입술·눈 색만", BeautyParams(lipColor: 1, eyeBrightness: 1), false),
        ("형태 + 피부 + 부위 색 전부", allBoth, false),
        ("전부 + 목·이마 확장", allBoth, true),
    ]
    let reference = SkinReference(luma: 0.6, chroma: SIMD2(-0.08, 0.12))
    print("합성 1920×1080, 눈 사이 230px, 각 300회\n")
    for (name, params, extended) in cases {
        let ops = WarpPlanner.plan(rig: rig, params: params)
        var skin = SkinPlanner.plan(rig: rig, params: params)
        if extended { skin?.reference = reference }
        let features = FeatureColorPlanner.plan(rig: rig, params: params)
        var gpu = RollingStat(), wall = RollingStat()
        for i in 0..<330 {
            let (_, t) = try renderer.render(frame, ops: ops, skin: skin, features: features)
            if i >= 30 { gpu.add(t.gpuMs); wall.add(t.wallMs) } // 처음 30회는 예열
        }
        print(String(format: "%-22@ 연산 %2d개%@%@   GPU p50 %.3f p95 %.3f ms   대기 포함 p50 %.3f p95 %.3f ms",
                     name as NSString, ops.count, (skin == nil ? "       " : " + 피부") as NSString,
                     (features == nil ? "    " : " + 색") as NSString,
                     gpu.percentile(0.5)!, gpu.percentile(0.95)!, wall.percentile(0.5)!, wall.percentile(0.95)!))
    }

    // 피부 기준색 측정 (CPU, 프레임마다)
    var sampling = RollingStat()
    let sampleClock = ContinuousClock()
    for i in 0..<330 {
        let start = sampleClock.now
        _ = SkinReferenceSampler.sample(frame, rig: rig)
        let elapsed = sampleClock.now - start
        if i >= 30 { sampling.add(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000) }
    }
    print(String(format: "\n피부 기준색 측정 (CPU) p50 %.3f p95 %.3f ms", sampling.percentile(0.5)!, sampling.percentile(0.95)!))

    // Vision 호출 자체의 바닥 비용 (얼굴 없음 → 얼굴 찾기만 하고 끝난다). 입력 배율별
    print("")
    for scale: Float in [1, 0.5] {
        let provider = VisionLandmarkProvider()
        provider.inputScale = scale
        var vision = RollingStat()
        let clock = ContinuousClock()
        for i in 0..<130 {
            let start = clock.now
            _ = try provider.detect(in: frame)
            let elapsed = clock.now - start
            if i >= 30 { vision.add(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000) }
        }
        print(String(format: "Vision 얼굴 찾기 (얼굴 없는 영상, 입력 ×%.1f) p50 %.2f p95 %.2f ms — 얼굴이 있으면 랜드마크 비용이 더해진다",
                     scale, vision.percentile(0.5)!, vision.percentile(0.95)!))
    }
}

// MARK: - 영상 측정

struct VideoRunConfig {
    var name: String
    var settings: PipelineSettings
}

let warmupFrames = 15

func runVideo(path: String, configs: [VideoRunConfig], maxFrames: Int?) async throws {
    let url = URL(fileURLWithPath: path)
    let pipeline = try FacePipeline()
    for config in configs {
        let reader = try await VideoFileReader(url: url)
        if !reader.isUpright {
            fputs("⚠️  회전 정보가 있는 영상입니다. Mac 카메라로 녹화한 가로 영상을 쓰세요 (QuickTime → 새로운 동영상 녹화).\n", stderr)
        }
        pipeline.reset()
        pipeline.settings = config.settings
        var count = 0
        while let (buffer, time) = reader.next() {
            _ = try pipeline.process(buffer, time: time)
            count += 1
            // 처음 몇 프레임은 모델 로딩·GPU 예열이라 통계에서 뺀다 (상태는 유지, 수치만 비움)
            if count == warmupFrames { pipeline.metrics.reset() }
            if let maxFrames, count >= maxFrames + warmupFrames { break }
        }
        let title = String(format: "■ %@ — %@ (%d×%d, %.0ffps 영상)",
                           config.name as NSString, url.lastPathComponent as NSString,
                           reader.width, reader.height, reader.nominalFrameRate)
        print(pipeline.metrics.snapshot().report(title: title))
        print()
    }
}

do {
    if takeFlag("--synthetic") {
        try runSynthetic()
    } else {
        let sweep = takeFlag("--sweep")
        var base = PipelineSettings()
        func percent(_ flag: String, _ fallback: Float = 0) -> Float {
            (takeValue(flag).flatMap(Float.init) ?? fallback) / 100
        }
        base.params = BeautyParams(
            faceSize: percent("--face-size"), faceWidth: percent("--face-width", -50), chinLength: percent("--chin"), jawline: percent("--jaw"),
            eyeSize: percent("--eye", 50), noseWidth: percent("--nose-width"), noseLength: percent("--nose-length"),
            mouthWidth: percent("--mouth-width"), mouthSize: percent("--mouth-size"),
            skinSmooth: percent("--skin"), skinBrightness: percent("--brightness"),
            skinTone: percent("--tone"), skinRedness: percent("--redness"),
            lipColor: percent("--lip"), eyeBrightness: percent("--eye-bright"))
        // 파일은 실시간보다 빨리 읽으므로 동기식으로 단계별 비용을 잰다 (비동기 효과는 앱 HUD 에서)
        base.asyncLandmarks = false
        base.redetectInterval = takeValue("--redetect").flatMap(Int.init) ?? 1
        base.landmarkEveryNFrames = takeValue("--every").flatMap(Int.init) ?? 1
        base.smoothingEnabled = !takeFlag("--no-smooth")
        if let v = takeValue("--min-cutoff").flatMap(Float.init) { base.smoothing.minCutoff = v }
        if let v = takeValue("--beta").flatMap(Float.init) { base.smoothing.beta = v }
        let maxFrames = takeValue("--max-frames").flatMap(Int.init)
        guard let path = args.first else {
            print(usage)
            exit(1)
        }

        var configs = [VideoRunConfig(
            name: "얼굴 찾기 \(base.redetectInterval)프레임마다 · 랜드마크 \(base.landmarkEveryNFrames)프레임마다",
            settings: base)]
        if sweep {
            configs = [(1, 1), (5, 1), (15, 1), (5, 2)].map { redetect, every in
                var s = base
                s.redetectInterval = redetect
                s.landmarkEveryNFrames = every
                return VideoRunConfig(name: "얼굴 찾기 \(redetect)프레임마다 · 랜드마크 \(every)프레임마다", settings: s)
            }
        }
        try await runVideo(path: path, configs: configs, maxFrames: maxFrames)
    }
} catch {
    fputs("오류: \(error)\n", stderr)
    exit(1)
}
