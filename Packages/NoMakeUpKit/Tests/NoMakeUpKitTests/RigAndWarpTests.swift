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

    @Test("턱선 −: 턱 모서리는 안으로, 턱 끝 옆은 그대로, 모서리~턱 끝이 곧아진다 (V 가 아니라 각)")
    func jawlineSlimsWithAngle() {
        let tuning = WarpTuning()
        let chinDepth = rig.chin.y - rig.eyeMid.y
        let shifts = WarpPlanner.jawLateralShifts(rig: rig, jaw: -1, chinDepth: chinDepth, tuning: tuning)
        var straightBefore: Float = 0, straightAfter: Float = 0
        for (i, p) in rig.contour.enumerated() {
            let t = (p.y - rig.eyeMid.y) / chinDepth
            let outward: Float = p.x < rig.eyeMid.x ? -1 : 1
            if t < 0.35 || t >= tuning.jawChinDepth {
                #expect(shifts[i] == 0, "관자놀이 쪽과 턱 끝은 움직이지 않는다 (t=\(t))")
            } else {
                #expect(shifts[i] * outward < 0, "갸름: 안쪽으로 (t=\(t))")
            }
        }
        // 곧음: 모서리~턱 끝 옆 사이 점들이 둘을 잇는 선에서 벗어난 정도가 줄어든다 (한쪽만 본다)
        let side = rig.contour.enumerated().filter { $0.element.x < rig.eyeMid.x }
        func lateralAt(_ points: [(Int, Vec2)], _ depth: Float) -> Float {
            for k in 1..<points.count {
                let (a, b) = (points[k - 1].1, points[k].1)
                let (da, db) = ((a.y - rig.eyeMid.y) / chinDepth, (b.y - rig.eyeMid.y) / chinDepth)
                if da <= depth && depth <= db { return a.x + (b.x - a.x) * (depth - da) / (db - da) }
            }
            return .nan
        }
        let before = side.map { ($0.offset, $0.element) }
        let after = side.map { ($0.offset, $0.element + Vec2(shifts[$0.offset], 0)) }
        // 목표 현: 원래 모서리를 안으로 maxJawCornerMove 옮긴 점 → 원래 턱 끝 옆 점 (왼쪽이라 안쪽 = +x)
        let g0 = lateralAt(before, tuning.jawCornerDepth), c0 = lateralAt(before, tuning.jawChinDepth)
        for (points, isAfter) in [(before, false), (after, true)] {
            let g = isAfter ? g0 + tuning.maxJawCornerMove * rig.iod : g0, c = c0
            var worst: Float = 0
            for (_, p) in points {
                let t = (p.y - rig.eyeMid.y) / chinDepth
                guard t > tuning.jawCornerDepth, t < tuning.jawChinDepth else { continue }
                let chord = g + (c - g) * (t - tuning.jawCornerDepth) / (tuning.jawChinDepth - tuning.jawCornerDepth)
                worst = max(worst, abs(p.x - chord))
            }
            if isAfter { straightAfter = worst } else { straightBefore = worst }
        }
        #expect(straightBefore > 3, "합성 윤곽은 둥글다")
        #expect(straightAfter < 0.5, "펴진 뒤 현에서 벗어남 \(straightAfter)px")
    }

    @Test("턱선 +: 턱 모서리가 밖으로, 턱 끝은 그대로")
    func jawlineWidens() {
        let chinDepth = rig.chin.y - rig.eyeMid.y
        let shifts = WarpPlanner.jawLateralShifts(rig: rig, jaw: 1, chinDepth: chinDepth, tuning: WarpTuning())
        // 모서리(깊이 0.62) 바로 위 점은 바깥으로
        let corner = rig.contour.indices.filter {
            let t = (rig.contour[$0].y - rig.eyeMid.y) / chinDepth
            return t > 0.45 && t <= 0.62
        }
        #expect(!corner.isEmpty)
        for i in corner {
            let outward: Float = rig.contour[i].x < rig.eyeMid.x ? -1 : 1
            #expect(shifts[i] * outward > 0)
        }
        let chinIndex = rig.contour.firstIndex { simd_distance($0, rig.chin) < 0.01 }!
        #expect(shifts[chinIndex] == 0)
    }

    @Test("얼굴 크기: −면 얼굴 전체가 작아지고 +면 커진다 (눈 사이·턱까지 함께)")
    func faceSizeScalesWholeFace() {
        for sign: Float in [-1, 1] {
            let ops = WarpPlanner.plan(rig: rig, params: BeautyParams(faceSize: sign))
            #expect(ops.count == 1 && ops[0].kind == .scale)
            let field = WarpField(ops: ops)
            let center = ops[0].center
            // 작게(−) 면 출력의 턱 자리 내용은 원본의 더 바깥(중심에서 먼 곳)에서 온다
            let chinSource = field.sourcePoint(for: rig.chin)
            #expect((simd_distance(chinSource, center) - simd_distance(rig.chin, center)) * sign < -3)
            let eyes = simd_distance(field.sourcePoint(for: rig.leftEye.center), field.sourcePoint(for: rig.rightEye.center))
            #expect((eyes - rig.iod) * sign < -3)
        }
    }

    @Test("코 폭·길이: 콧볼이 안으로(−), 코끝이 위로(−), 윗입술은 거의 그대로")
    func noseWidthAndLength() throws {
        let narrow = WarpField(ops: WarpPlanner.plan(rig: rig, params: BeautyParams(noseWidth: -1)))
        // 좁히면 출력의 콧볼 자리에는 원본의 더 바깥 내용이 온다
        #expect(narrow.sourcePoint(for: rig.noseLeft).x < rig.noseLeft.x - 3)
        #expect(narrow.sourcePoint(for: rig.noseRight).x > rig.noseRight.x + 3)

        let short = WarpField(ops: WarpPlanner.plan(rig: rig, params: BeautyParams(noseLength: -1)))
        // 짧게(코끝 위로)면 출력의 코끝 자리에는 원본의 더 아래 내용이 온다
        #expect(short.sourcePoint(for: rig.noseTip).y > rig.noseTip.y + 3)
        let upperLip = try #require(rig.mouth).center - Vec2(0, 0.1 * rig.iod)
        #expect(simd_distance(short.sourcePoint(for: upperLip), upperLip) < 1)
    }

    @Test("코 길이: 콧등 끝이 한쪽으로 치우쳐도 두 콧볼이 코끝과 함께 비슷하게 움직인다")
    func noseLengthMovesBothAlae() throws {
        var raw = SyntheticFace.landmarks(eyeMid: Vec2(640, 300), iod: 200)
        // 실제 Vision 의 콧등 선은 코 가운데라는 보장이 없다 → 끝을 0.06 iod 옆으로
        raw.regions[.noseCrest] = raw.regions[.noseCrest]!.map { $0 + Vec2(12, 0) }
        let rig = try #require(RigBuilder.build(from: raw))
        let field = WarpField(ops: WarpPlanner.plan(rig: rig, params: BeautyParams(noseLength: -1)))
        func lift(_ p: Vec2) -> Float { field.sourcePoint(for: p).y - p.y }
        let tip = lift(rig.noseTip)
        let left = lift(rig.noseLeft), right = lift(rig.noseRight)
        #expect(tip > 5)
        #expect(left > 0.6 * tip && right > 0.6 * tip, "코끝 \(tip) 콧볼 \(left) / \(right)")
        #expect(min(left, right) / max(left, right) > 0.85, "좌우 콧볼 차이")
        let upperLip = try #require(rig.mouth).center - Vec2(0, 0.1 * rig.iod)
        #expect(abs(lift(upperLip)) < 1)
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

    @Test("완전한 옆얼굴(코끝이 윤곽 끝을 넘음)이면 보정이 꺼진다")
    func yawFadesOut() throws {
        let turned = try #require(RigBuilder.build(from:
            SyntheticFace.landmarks(eyeMid: Vec2(960, 480), iod: 200, noseShift: -3)))
        #expect(abs(turned.yaw) > 0.999)
        #expect(WarpPlanner.plan(rig: turned, params: BeautyParams(faceWidth: -1, eyeSize: 1)).isEmpty)
    }

    @Test("30° 안팎(yaw ≈ 0.8)에서는 보정이 그대로 걸린다 (D-018)")
    func moderateYawKeepsFullStrength() throws {
        let turned = try #require(RigBuilder.build(from:
            SyntheticFace.landmarks(eyeMid: Vec2(960, 480), iod: 200, noseShift: -0.8)))
        #expect(abs(turned.yaw) > 0.65 && abs(turned.yaw) < 0.95)
        #expect(WarpPlanner.yawGain(turned.yaw) == 1)
        #expect(!WarpPlanner.plan(rig: turned, params: BeautyParams(faceWidth: -1, eyeSize: 1)).isEmpty)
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
              BeautyParams(faceSize: -1, faceWidth: -1, chinLength: 1, jawline: -1, eyeSize: 1, mouthWidth: 1, mouthSize: 1),
              BeautyParams(faceSize: 1, faceWidth: 1, chinLength: -1, jawline: 1, eyeSize: -1, mouthWidth: -1, mouthSize: -1),
              BeautyParams(faceSize: 1, faceWidth: -1, chinLength: -1, jawline: -1, eyeSize: 1, mouthWidth: -1, mouthSize: 1),
              BeautyParams(faceSize: -1, faceWidth: 1, chinLength: 1, jawline: 1, eyeSize: -1, mouthWidth: 1, mouthSize: -1),
              BeautyParams(faceWidth: -1, jawline: 1), BeautyParams(faceWidth: 1, jawline: -1),
              // 코를 더한 극단 조합 (눈·입과 함께)
              BeautyParams(faceSize: -1, eyeSize: 1, noseWidth: -1, noseLength: -1, mouthWidth: 1, mouthSize: 1),
              BeautyParams(faceSize: 1, eyeSize: -1, noseWidth: 1, noseLength: 1, mouthWidth: -1, mouthSize: -1),
              BeautyParams(faceWidth: -1, chinLength: -1, jawline: -1, eyeSize: 1, noseWidth: 1, noseLength: -1, mouthSize: -1),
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
