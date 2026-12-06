// 공용 기하 도우미.
// 좌표계 규칙: 이 패키지의 모든 좌표는 "픽셀, 원점 왼쪽 위, y 는 아래로" 다.
// 픽셀 중심은 (i + 0.5, j + 0.5). Vision(원점 왼쪽 아래)에서 온 값은 제공자에서 한 번만 변환한다.

import simd

public typealias Vec2 = SIMD2<Float>

/// 반시계 방향 90도 회전 (y 아래 좌표계에서는 화면상 시계 방향).
@inline(__always)
func perpendicular(_ v: Vec2) -> Vec2 { Vec2(-v.y, v.x) }

@inline(__always)
func clamp01(_ x: Float) -> Float { min(max(x, 0), 1) }

/// GLSL 의 smoothstep 과 같다.
@inline(__always)
func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    let t = clamp01((x - edge0) / (edge1 - edge0))
    return t * t * (3 - 2 * t)
}

extension Array where Element == Vec2 {
    var centroid: Vec2 {
        isEmpty ? .zero : reduce(Vec2.zero, +) / Float(count)
    }
}

/// 점열을 호 길이 기준으로 `count` 개 균등 재표본한다 (양 끝점은 유지).
/// 엔진마다 윤곽 점 개수가 달라도 리그는 항상 같은 개수를 갖게 하려는 용도.
func resamplePolyline(_ points: [Vec2], count: Int) -> [Vec2] {
    guard points.count >= 2, count >= 2 else { return points }
    var cumulative: [Float] = [0]
    cumulative.reserveCapacity(points.count)
    for i in 1..<points.count {
        cumulative.append(cumulative[i - 1] + simd_distance(points[i - 1], points[i]))
    }
    let total = cumulative[cumulative.count - 1]
    guard total > 0 else { return Array(repeating: points[0], count: count) }

    var result: [Vec2] = []
    result.reserveCapacity(count)
    var segment = 1
    for k in 0..<count {
        let target = total * Float(k) / Float(count - 1)
        while segment < points.count - 1 && cumulative[segment] < target { segment += 1 }
        let length = cumulative[segment] - cumulative[segment - 1]
        let t = length > 0 ? clamp01((target - cumulative[segment - 1]) / length) : 0
        result.append(points[segment - 1] + (points[segment] - points[segment - 1]) * t)
    }
    return result
}
