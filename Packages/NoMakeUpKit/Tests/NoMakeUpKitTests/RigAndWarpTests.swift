import Foundation
import simd
import Testing
@testable import NoMakeUpKit

// 합성 얼굴: 1920×1080 중앙, 눈 사이 200px
private let frontal = SyntheticFace.landmarks(eyeMid: Vec2(960, 480), iod: 200)

@Suite("얼굴 리그")
struct RigTests {
    @Test("정면 얼굴의 축·거리·턱")
    func frontalRig() throws {
        let rig = try #require(RigBuilder.build(from: frontal))
        #expect(abs(rig.iod - 200) < 0.5)
        #expect(simd_distance(rig.eyeMid, Vec2(960, 480)) < 0.5)
        #expect(simd_distance(rig.eyeAxis, Vec2(1, 0)) < 1e-4)
        #expect(simd_distance(rig.downAxis, Vec2(0, 1)) < 1e-4)
        #expect(rig.contour.count == RigBuilder.contourSamples)
        #expect(rig.contour[0].x < rig.contour[rig.contour.count - 1].x)
        // 합성 윤곽의 턱 끝: eyeMid + (0, 0.05·iod + 1.25·iod)
        #expect(simd_distance(rig.chin, Vec2(960, 480 + 260)) < 2)
        #expect(abs(rig.yaw) < 0.01)
        // 입: 합성 입술 타원 (0, 0.85·iod), 반폭 0.32·iod
        let mouth = try #require(rig.mouth)
        #expect(simd_distance(mouth.center, Vec2(960, 480 + 170)) < 1)
        #expect(abs(mouth.halfWidth - 64) < 1)
        #expect(mouth.leftCorner.x < mouth.rightCorner.x)
        #expect(rig.leftEye.outline.count == 8)
        #expect(rig.leftBrow.count == 6 && rig.leftBrow.centroid.x < rig.rightBrow.centroid.x)
    }

    @Test("윤곽 순서가 뒤집혀 와도 왼쪽→오른쪽으로 정렬")
    func reversedContour() throws {
        var raw = frontal
        raw.regions[.faceContour]?.reverse()
        let rig = try #require(RigBuilder.build(from: raw))
        #expect(rig.contour[0].x < rig.contour[rig.contour.count - 1].x)
    }

    @Test("roll 이 있어도 아래 축은 턱을 향한다")
    func rolledFace() throws {
        let roll: Float = 0.4
        let raw = SyntheticFace.landmarks(eyeMid: Vec2(960, 480), iod: 200, roll: roll)
        let rig = try #require(RigBuilder.build(from: raw))
        #expect(simd_distance(rig.eyeAxis, Vec2(cos(roll), sin(roll))) < 1e-3)
        #expect(simd_dot(rig.chin - rig.eyeMid, rig.downAxis) > 200)
    }

    @Test("코가 한쪽으로 치우치면 yaw 가 커진다")
    func yawProxy() throws {
        let raw = SyntheticFace.landmarks(eyeMid: Vec2(960, 480), iod: 200, noseShift: -0.4)
        let rig = try #require(RigBuilder.build(from: raw))
        #expect(rig.yaw > 0.3)
    }
}

@Suite("변형 계획")
struct PlannerTests {
    let rig = RigBuilder.build(from: frontal)!

    @Test("슬라이더 0 이면 연산 없음")
    func identity() {
        #expect(WarpPlanner.plan(rig: rig, params: BeautyParams()).isEmpty)
        #expect(WarpPlanner.plan(rig: rig, params: BeautyParams(faceWidth: -1, eyeSize: 1), strength: 0).isEmpty)
    }

    @Test("얼굴 좁히기는 윤곽을 중심 쪽으로, 턱 끝은 그대로")
    func narrowMovesInward() {
        let ops = WarpPlanner.plan(rig: rig, params: BeautyParams(faceWidth: -1))
        #expect(!ops.isEmpty)
        for op in ops where op.kind == .move {
            let lateral = op.center.x - rig.eyeMid.x
            #expect(lateral * op.vector.x < 0, "중심 쪽이어야 한다")
            #expect(simd_length(op.vector) <= 0.5 * op.radius, "접힘 방지 상한")
            #expect(simd_distance(op.center, rig.chin) > 1, "턱 끝 점에는 연산이 없다")
        }
    }

    @Test("턱 길이: 턱 끝이 아래(+)·위(−)로, 이마 쪽 윤곽은 그대로")
    func chinMovesVertically() {
        for sign: Float in [1, -1] {
            let ops = WarpPlanner.plan(rig: rig, params: BeautyParams(chinLength: sign))
            let chinOp = ops.first { simd_distance($0.center, rig.chin) < 1 }
            #expect(chinOp != nil, "턱 끝 연산이 있어야 한다")
            if let chinOp { #expect(chinOp.vector.y * sign > 10) }
            for op in ops {
                #expect(op.center.y > rig.eyeMid.y + 0.7 * rig.iod, "턱 근처 윤곽점만 움직인다")
                #expect(simd_length(op.vector) <= 0.4 * op.radius + 1e-3)
            }
            // 출력에서 턱 끝 자리의 내용: 길게(+)면 원본의 위쪽에서 온다
            let source = WarpField(ops: ops).sourcePoint(for: rig.chin)
            #expect((source.y - rig.chin.y) * sign < -10)
        }
    }

    @Test("턱선 V라인: 아래턱 옆면이 안쪽으로, 볼 윗부분·턱 끝은 거의 그대로")
    func jawlineTapers() {
        let ops = WarpPlanner.plan(rig: rig, params: BeautyParams(jawline: 1))
        #expect(!ops.isEmpty)
        let chinDepth = rig.chin.y - rig.eyeMid.y
        for op in ops {
            let t = (op.center.y - rig.eyeMid.y) / chinDepth
            #expect(t > 0.4 && t < 0.97, "턱 모서리 띠 밖 (t=\(t))")
            #expect((op.center.x - rig.eyeMid.x) * op.vector.x < 0, "중심 쪽이어야 한다")
        }
    }

    @Test("입 폭·크기: 입꼬리가 바깥으로, 입이 커진다")
    func mouthWidthAndSize() throws {
        let mouth = try #require(rig.mouth)
        let widen = WarpField(ops: WarpPlanner.plan(rig: rig, params: BeautyParams(mouthWidth: 1)))
        // 넓히면 출력의 입꼬리 자리에는 원본의 더 안쪽 내용이 온다
        #expect(widen.sourcePoint(for: mouth.rightCorner).x < mouth.rightCorner.x - 5)
        #expect(widen.sourcePoint(for: mouth.leftCorner).x > mouth.leftCorner.x + 5)
        // 두 입꼬리 연산은 서로 겹치지 않는다 (가운데는 거의 그대로)
        #expect(simd_distance(widen.sourcePoint(for: mouth.center), mouth.center) < 0.5)

        let enlarge = WarpField(ops: WarpPlanner.plan(rig: rig, params: BeautyParams(mouthSize: 1)))
        let probe = mouth.center + Vec2(20, 0)
        #expect(simd_distance(enlarge.sourcePoint(for: probe), mouth.center) < 20 / 1.08)
    }

    @Test("고개를 크게 돌리면 보정이 꺼진다")
    func yawFadesOut() throws {
        let turned = try #require(RigBuilder.build(from:
            SyntheticFace.landmarks(eyeMid: Vec2(960, 480), iod: 200, noseShift: -0.8)))
        #expect(abs(turned.yaw) > 0.65)
        #expect(WarpPlanner.plan(rig: turned, params: BeautyParams(faceWidth: -1, eyeSize: 1)).isEmpty)
    }
}

@Suite("변형 수식 (CPU 기준 구현)")
struct WarpFieldTests {
    let rig = RigBuilder.build(from: frontal)!

    @Test("영향 범위 밖은 정확히 항등")
    func outsideIsIdentity() throws {
        let ops = WarpPlanner.plan(rig: rig, params: BeautyParams(faceWidth: -1, eyeSize: 1))
        let field = WarpField(ops: ops)
        let bounds = try #require(WarpField.bounds(of: ops))
        for x in stride(from: Float(0.5), to: 1920, by: 37) {
            for y in stride(from: Float(0.5), to: 1080, by: 29) {
                let p = Vec2(x, y)
                let inside = all(p .>= bounds.min) && all(p .<= bounds.max)
                if !inside { #expect(field.sourcePoint(for: p) == p) }
            }
        }
    }

    /// 출력 → 원본 매핑의 야코비안 행렬식이 모든 곳에서 양수면 영상이 접히지 않는다.
    @Test("슬라이더 극단값에서도 접힘 없음",
          arguments: [
              BeautyParams(faceWidth: -1, eyeSize: 1), BeautyParams(faceWidth: 1, eyeSize: -1),
              BeautyParams(faceWidth: -1, eyeSize: -1), BeautyParams(faceWidth: 1, eyeSize: 1),
              // 형태 슬라이더 전부 극단값 (방향 조합 4가지)
              BeautyParams(faceWidth: -1, chinLength: 1, jawline: 1, eyeSize: 1, mouthWidth: 1, mouthSize: 1),
              BeautyParams(faceWidth: 1, chinLength: -1, jawline: -1, eyeSize: -1, mouthWidth: -1, mouthSize: -1),
              BeautyParams(faceWidth: -1, chinLength: -1, jawline: 1, eyeSize: 1, mouthWidth: -1, mouthSize: 1),
              BeautyParams(faceWidth: 1, chinLength: 1, jawline: -1, eyeSize: -1, mouthWidth: 1, mouthSize: -1),
          ])
    func noFolding(params: BeautyParams) throws {
        for roll: Float in [0, 0.35] {
            let rig = try #require(RigBuilder.build(from:
                SyntheticFace.landmarks(eyeMid: Vec2(960, 480), iod: 200, roll: roll)))
            let ops = WarpPlanner.plan(rig: rig, params: params)
            let field = WarpField(ops: ops)
            let bounds = try #require(WarpField.bounds(of: ops))
            var minDet: Float = .greatestFiniteMagnitude
            let h: Float = 0.5
            for x in stride(from: bounds.min.x, through: bounds.max.x, by: 3) {
                for y in stride(from: bounds.min.y, through: bounds.max.y, by: 3) {
                    let p = Vec2(x, y)
                    let dx = (field.sourcePoint(for: p + Vec2(h, 0)) - field.sourcePoint(for: p - Vec2(h, 0))) / (2 * h)
                    let dy = (field.sourcePoint(for: p + Vec2(0, h)) - field.sourcePoint(for: p - Vec2(0, h))) / (2 * h)
                    minDet = min(minDet, dx.x * dy.y - dx.y * dy.x)
                }
            }
            #expect(minDet > 0.3, "최소 행렬식 \(minDet) (roll \(roll))")
        }
    }

    @Test("눈 확대: 눈 중심 근처 내용이 커진다")
    func eyeEnlarges() {
        let ops = WarpPlanner.plan(rig: rig, params: BeautyParams(eyeSize: 1))
        let field = WarpField(ops: ops)
        let c = rig.leftEye.center
        let probe = c + Vec2(10, 0)
        // 확대면 출력의 10px 지점이 원본에서는 10px 보다 안쪽에서 온다
        let source = field.sourcePoint(for: probe)
        #expect(simd_distance(source, c) < 10 / 1.15)
    }

    @Test("얼굴 좁히기: 볼 윤곽이 실제로 안쪽으로 이동")
    func cheekMovesInward() {
        let ops = WarpPlanner.plan(rig: rig, params: BeautyParams(faceWidth: -1))
        let field = WarpField(ops: ops)
        // 출력에서 윤곽점 자리에 보이는 내용은 원본의 더 바깥쪽에서 온다
        let cheek = rig.contour[5]
        let source = field.sourcePoint(for: cheek)
        #expect(abs(source.x - rig.eyeMid.x) > abs(cheek.x - rig.eyeMid.x) + 5)
    }
}

@Suite("평활")
struct SmootherTests {
    @Test("정지 + 잡음 입력의 떨림이 줄어든다")
    func reducesNoise() {
        var generator = SystemRandomNumberGenerator()
        var filter = OneEuroFilter2D()
        let truth = Vec2(500, 500)
        var rawError: Float = 0, filteredError: Float = 0
        for i in 0..<300 {
            let noise = Vec2(Float.random(in: -2...2, using: &generator), Float.random(in: -2...2, using: &generator))
            let out = filter.filter(truth + noise, time: Double(i) / 30, params: OneEuroParams(), scale: 200)
            if i > 30 {
                rawError += simd_length_squared(noise)
                filteredError += simd_length_squared(out - truth)
            }
        }
        #expect(filteredError < rawError * 0.25)
    }

    @Test("등속 이동을 크게 늦지 않게 따라간다")
    func followsMotion() {
        var filter = OneEuroFilter2D()
        var lag: Float = 0
        for i in 0..<60 {
            let x = Vec2(Float(i) * 10, 0) // 300 px/s, iod 200 → 1.5 iod/s
            let out = filter.filter(x, time: Double(i) / 30, params: OneEuroParams(), scale: 200)
            lag = simd_distance(out, x)
        }
        #expect(lag < 30, "지연 \(lag)px (1프레임 이동량의 3배 이내)")
    }
}
