// Metal 변형 셰이더 소스. 실행 시 컴파일한다 (SwiftPM·Xcode 어느 빌드에서도 같은 경로로 동작하도록).
// 수식은 WarpField.sourcePoint(for:) 와 반드시 같아야 한다 — 골든 테스트가 둘을 비교한다.
// 피부 보정의 마지막 적용도 여기서 한다: 원본 좌표 p 에서 1/4 해상도 계수(T0·T1)를 읽는다 (SkinShaderSource).

enum WarpShaderSource {
    static let kernelName = "warpKernel"

    static let source = header + SkinShaderSource.common + FeatureShaderSource.common + warp + SkinShaderSource.kernels

    private static let header = """
    #include <metal_stdlib>
    using namespace metal;

    """

    private static let warp = """

    // a = (center.x, center.y, radius, kind) / b = (vector.x, vector.y, 0, 0)
    struct WarpOp { float4 a; float4 b; };

    struct WarpUniforms {
        float2 size;        // 원본 텍스처 크기 (픽셀)
        float2 boundsMin;   // 영향 범위. 밖은 항등
        float2 boundsMax;
        uint sequentialCount; // ops[0 ..< sequentialCount] = scale(1)·shift(2), 차례로 적용
        uint moveCount;       // 그 뒤 moveCount 개 = move, 가중 평균 합성
        uint skinEnabled;     // 0 이면 피부 단계 없이 색을 그대로 쓴다
        float smoothAmount;
        float brightness;
        float tone;
        float redness;
    };

    kernel void warpKernel(texture2d<float, access::sample> src [[texture(0)]],
                           texture2d<float, access::write> dst [[texture(1)]],
                           constant WarpUniforms& u [[buffer(0)]],
                           texture2d<float, access::sample> coefA [[texture(2)]],  // (평균 a, 마스크)
                           texture2d<float, access::sample> coefB [[texture(3)]],  // (평균 b, 0)
                           constant WarpOp* ops [[buffer(1)]],
                           constant FeatureUniforms& fu [[buffer(2)]],
                           constant float2* featurePts [[buffer(3)]],
                           uint2 gid [[thread_position_in_grid]])
    {
        if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        float2 x = float2(gid) + 0.5;
        float2 p = x;
        if (all(x >= u.boundsMin) && all(x <= u.boundsMax)) {
            for (uint i = 0; i < u.sequentialCount; i++) {
                float2 c = ops[i].a.xy;
                float r = ops[i].a.z;
                float2 d = p - c;
                float along = dot(d, ops[i].b.zw);           // 타원 (b.zw = stretch, 0 이면 원)
                float r2 = (dot(d, d) - along * along) / (r * r);
                if (r2 < 1.0) {
                    float f = (1.0 - r2) * (1.0 - r2);
                    if (ops[i].a.w == 1.0) {          // scale
                        float k = 1.0 - 1.0 / ops[i].b.x;
                        p = c + d * (1.0 - k * f);
                    } else {                          // shift
                        p -= f * ops[i].b.xy;
                    }
                }
            }
            float2 acc = float2(0.0);
            float wsum = 0.0;
            float wmax = 0.0;
            for (uint i = u.sequentialCount; i < u.sequentialCount + u.moveCount; i++) {
                float2 d = p - ops[i].a.xy;
                float r = ops[i].a.z;
                float r2 = dot(d, d) / (r * r);
                if (r2 < 1.0) {
                    float f = (1.0 - r2) * (1.0 - r2);
                    acc += f * ops[i].b.xy;
                    wsum += f;
                    wmax = max(wmax, f);
                }
            }
            if (wsum > 0.0) { p -= acc / wsum * wmax; }
        }
        float2 uv = p / u.size;
        float4 color = src.sample(linearSampler, uv);
        if (u.skinEnabled != 0) {
            float4 ca = coefA.sample(linearSampler, uv);
            float m = ca.a;
            if (m > 0.002) {
                float3 c = color.rgb;
                if (u.smoothAmount > 0.0) {
                    float3 q = ca.rgb * c + coefB.sample(linearSampler, uv).rgb;
                    c = mix(c, q, clamp(u.smoothAmount * m, 0.0, 1.0));
                }
                color.rgb = skinColor(c, m, u.brightness, u.tone, u.redness);
            }
        }
        // 부위 색: 입술·눈 사각형 안에서만 전체 해상도로 마스크를 계산한다
        if (fu.lipAmount != 0.0 && all(p >= fu.lipMin) && all(p <= fu.lipMax)) {
            float m = lipMaskAt(p, fu, featurePts);
            if (m > 0.002) { color.rgb = lipColor(color.rgb, m, fu.lipAmount); }
        }
        if (fu.eyeAmount != 0.0 && all(p >= fu.eyeMin) && all(p <= fu.eyeMax)) {
            float m = eyeMaskAt(p, fu, featurePts);
            if (m > 0.002) { color.rgb = eyeColor(color.rgb, m, fu.eyeAmount); }
        }
        dst.write(color, gid);
    }

    """
}
