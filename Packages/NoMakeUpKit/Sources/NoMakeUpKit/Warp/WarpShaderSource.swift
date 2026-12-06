// Metal 변형 셰이더 소스. 실행 시 컴파일한다 (SwiftPM·Xcode 어느 빌드에서도 같은 경로로 동작하도록).
// 수식은 WarpField.sourcePoint(for:) 와 반드시 같아야 한다 — 골든 테스트가 둘을 비교한다.

enum WarpShaderSource {
    static let kernelName = "warpKernel"

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // a = (center.x, center.y, radius, kind) / b = (vector.x, vector.y, 0, 0)
    struct WarpOp { float4 a; float4 b; };

    struct WarpUniforms {
        float2 size;        // 원본 텍스처 크기 (픽셀)
        float2 boundsMin;   // 영향 범위. 밖은 항등
        float2 boundsMax;
        uint scaleCount;    // ops[0 ..< scaleCount] = scale
        uint moveCount;     // 그 뒤 moveCount 개 = move
    };

    kernel void warpKernel(texture2d<float, access::sample> src [[texture(0)]],
                           texture2d<float, access::write> dst [[texture(1)]],
                           constant WarpUniforms& u [[buffer(0)]],
                           constant WarpOp* ops [[buffer(1)]],
                           uint2 gid [[thread_position_in_grid]])
    {
        if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        float2 x = float2(gid) + 0.5;
        float2 p = x;
        if (all(x >= u.boundsMin) && all(x <= u.boundsMax)) {
            for (uint i = 0; i < u.scaleCount; i++) {
                float2 c = ops[i].a.xy;
                float r = ops[i].a.z;
                float2 d = p - c;
                float r2 = dot(d, d) / (r * r);
                if (r2 < 1.0) {
                    float f = (1.0 - r2) * (1.0 - r2);
                    float k = 1.0 - 1.0 / ops[i].b.x;
                    p = c + d * (1.0 - k * f);
                }
            }
            float2 acc = float2(0.0);
            float wsum = 0.0;
            float wmax = 0.0;
            for (uint i = u.scaleCount; i < u.scaleCount + u.moveCount; i++) {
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
        dst.write(src.sample(linearSampler, p / u.size), gid);
    }
    """
}
