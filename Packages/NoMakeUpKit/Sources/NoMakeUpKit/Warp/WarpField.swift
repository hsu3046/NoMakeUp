// 변형의 CPU 기준 구현. Metal 셰이더(WarpShaderSource)와 같은 수식이어야 한다.
// 테스트가 이 구현으로 접힘·항등·영향 범위를 검사하고, 셰이더 출력과도 비교한다.
//
// 역방향 매핑: 출력 픽셀 x 마다 원본의 어느 점을 가져올지 계산한다.
//   1) 차례로 적용하는 연산 (목록 순서대로)
//        scale: p = c + (p - c)·(1 - k·f(u)),  k = 1 - 1/배율
//        shift: p = p - f(u)·d
//   2) move 연산 합성:  p = p - (Σ f_i·d_i / Σ f_i) · max_i f_i
//   f(u) = (1 - u²)²,  u = |p - c| / 반경  (u ≥ 1 이면 0)
//        차례로 적용하는 연산은 타원도 된다: u² = (|d|² − (d·stretch)²) / 반경²  (stretch = 0 이면 원)
//
// move 합성을 "가중 평균 방향 × 가장 가까운 연산의 감쇠" 로 하는 이유:
// 단순 합(Σ f_i·d_i)은 윤곽점처럼 촘촘한 연산이 겹치는 가장자리에서 기울기가 연산 수만큼 커져
// 국소적으로 10배 가까이 압축된다 (테스트 "접힘 없음" 이 잡았다). 이 방식은 기울기가
// 연산 하나와 같은 수준(|d|·1.54/반경)으로 묶인다.
// 단, 평균은 방향이 반대인 연산이 가까이 있으면 가중치가 바뀌는 짧은 구간에서 방향이 뒤집혀
// 기울기가 커진다. 그래서 윤곽과 반대로 움직일 수 있는 입꼬리는 shift 로 따로 적용한다 (D-009).
// 차례로 합성한 변형의 행렬식은 각 행렬식의 곱이라 하나씩의 한계가 그대로 유지된다.

import simd

public struct WarpField: Sendable {
    /// 차례로 적용하는 연산 (scale, shift). 목록 순서를 유지한다.
    public let sequential: [WarpOp]
    public let moves: [WarpOp]

    public init(ops: [WarpOp]) {
        sequential = ops.filter { $0.kind.isSequential }
        moves = ops.filter { $0.kind == .move }
    }

    @inline(__always)
    static func falloff(_ r2: Float) -> Float {
        let a = 1 - r2
        return a * a
    }

    public func sourcePoint(for x: Vec2) -> Vec2 {
        var p = x
        for op in sequential {
            let d = p - op.center
            let along = simd_dot(d, op.stretch)
            let r2 = (simd_length_squared(d) - along * along) / (op.radius * op.radius)
            guard r2 < 1 else { continue }
            if op.kind == .scale {
                let k = 1 - 1 / op.vector.x
                p = op.center + d * (1 - k * Self.falloff(r2))
            } else {
                p -= Self.falloff(r2) * op.vector
            }
        }
        var accumulated = Vec2.zero
        var weightSum: Float = 0
        var weightMax: Float = 0
        for op in moves {
            let r2 = simd_length_squared(p - op.center) / (op.radius * op.radius)
            if r2 < 1 {
                let f = Self.falloff(r2)
                accumulated += f * op.vector
                weightSum += f
                weightMax = max(weightMax, f)
            }
        }
        guard weightSum > 0 else { return p }
        return p - accumulated / weightSum * weightMax
    }

    /// 모든 연산의 영향 원을 감싸는 사각형 (min, max). 이 밖은 항등 변환이다:
    /// 어느 scale·shift 원에도 들지 않으니 p = x 그대로이고, 어느 move 원에도 들지 않는다.
    public static func bounds(of ops: [WarpOp]) -> (min: Vec2, max: Vec2)? {
        guard !ops.isEmpty else { return nil }
        var lo = Vec2(repeating: .greatestFiniteMagnitude)
        var hi = Vec2(repeating: -.greatestFiniteMagnitude)
        for op in ops {
            lo = simd_min(lo, op.center - op.outerRadius)
            hi = simd_max(hi, op.center + op.outerRadius)
        }
        return (lo, hi)
    }
}
