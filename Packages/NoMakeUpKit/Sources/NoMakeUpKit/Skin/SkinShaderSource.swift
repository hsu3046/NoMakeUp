// 피부 보정 셰이더 (1/4 해상도 준비 단계). 수식은 SkinPlan.mask(at:color:)·SkinGate.value·SkinColor.apply 와 같아야 한다.
//
// 가이드 필터 (He et al., 자기 자신을 안내 영상으로, 채널별):
//   mean = box(I), corr = box(I²), var = corr − mean²
//   a = var / (var + ε),  b = mean − a·mean
//   q = box(a)·I + box(b)
// 명암 차이가 √ε 보다 작은 곳(잡티·모공)은 a≈0 이라 평균으로, 큰 곳(눈썹·윤곽)은 a≈1 이라 그대로 남는다.
//
// 단계 (모두 가로세로 1/4 해상도, 텍스처 4장 T0 T1 U0 U1 을 돌려 쓴다):
// 계수 a·b 는 매끈해서 낮은 해상도로 구해 쌍선형으로 키워도 된다 (Fast Guided Filter, He & Sun 2015).
// 반 해상도에서는 박스 필터의 메모리 대역폭이 GPU 1ms 이상을 먹었다 (docs/PHASE0.md 측정 4).
//   skinPrepare    원본 → T0 = (I, 마스크), T1 = (I², 0)
//   skinBoxH       T0,T1 → U0,U1  가로 평균
//   skinBoxVCoef   U0,U1 → T0 = (a, 마스크), T1 = (b, 0)   세로 평균 + 계수
//   skinBoxH       T0,T1 → U0,U1
//   skinBoxV       U0,U1 → T0 = (평균 a, 마스크), T1 = (평균 b, 0)
// 마스크도 같은 박스 필터를 두 번 거쳐 가장자리가 한 번 더 부드러워진다.
// 마지막 적용은 변형 커널이 원본 좌표에서 T0·T1 을 읽어 한다 (WarpShaderSource).

enum SkinShaderSource {
    static let prepareKernel = "skinPrepare"
    static let boxHKernel = "skinBoxH"
    static let boxVCoefKernel = "skinBoxVCoef"
    static let boxVKernel = "skinBoxV"

    /// 변형 커널도 쓰는 구조체·함수.
    static let common = """
    struct SkinUniforms {
        float2 size;          // 원본 크기 (픽셀)
        float2 lowSize;       // 1/4 해상도 크기
        float2 boundsMin;     // 마스크가 0 이 아닐 수 있는 사각형 (원본 픽셀)
        float2 boundsMax;
        float feather;
        float holeMargin;
        float browHalfWidth;
        float epsilon;
        int radius;           // 1/4 해상도 박스 반경
        uint pad0; uint pad1; uint pad2;
        uint4 regionA;        // 얼굴 (시작, 개수), 구멍1
        uint4 regionB;        // 구멍2, 구멍3
        uint4 regionC;        // 눈썹1, 눈썹2
        uint4 regionD;        // 확장 얼굴, 목
        float4 gateA;         // chromaLow, chromaHigh, darkLow, darkHigh
        float4 gateB;         // brightLow, brightHigh, extendedFeather, 기준 밝기 (0 이면 확장 꺼짐)
        float2 refChroma;     // 기준 색 방향 (Cb, Cr) / Y
        float2 pad3;
    };

    // (Y, (Cb, Cr) / Y). SkinReference.components 와 같은 수식
    static float3 skinYC(float3 c) {
        float y = dot(c, float3(0.299, 0.587, 0.114));
        float cb = (c.b - y) * 0.564;
        float cr = (c.r - y) * 0.713;
        return float3(y, float2(cb, cr) / max(y, 0.05));
    }

    // 확장 구역의 피부색 관문. SkinGate.value 와 같은 수식
    static float skinGate(float3 c, constant SkinUniforms& u) {
        float refY = u.gateB.w;
        if (refY <= 0.0) { return 0.0; }
        float3 yc = skinYC(max(c, 0.0));
        float relative = length(yc.yz - u.refChroma) / max(length(u.refChroma), 0.05);
        float g = 1.0 - smoothstep(u.gateA.x, u.gateA.y, relative);
        g *= smoothstep(u.gateA.z * refY, u.gateA.w * refY, yc.x);
        g *= 1.0 - smoothstep(u.gateB.x * refY, u.gateB.y * refY, yc.x);
        return g;
    }

    static float sdPolygon(float2 p, constant float2* v, uint start, uint count) {
        float2 d0 = p - v[start];
        float d = dot(d0, d0);
        float s = 1.0;
        for (uint i = 0, j = count - 1; i < count; j = i, i++) {
            float2 vi = v[start + i];
            float2 vj = v[start + j];
            float2 e = vj - vi;
            float2 w = p - vi;
            float ee = dot(e, e);
            float2 b = w - e * (ee > 0.0 ? clamp(dot(w, e) / ee, 0.0, 1.0) : 0.0);
            d = min(d, dot(b, b));
            bool c0 = p.y >= vi.y;
            bool c1 = p.y < vj.y;
            bool c2 = e.x * w.y > e.y * w.x;
            if ((c0 && c1 && c2) || (!c0 && !c1 && !c2)) { s = -s; }
        }
        return s * sqrt(d);
    }

    static float distPolyline(float2 p, constant float2* v, uint start, uint count) {
        float2 d0 = p - v[start];
        float d = dot(d0, d0);
        for (uint i = 1; i < count; i++) {
            float2 e = v[start + i] - v[start + i - 1];
            float2 w = p - v[start + i - 1];
            float ee = dot(e, e);
            float2 b = w - e * (ee > 0.0 ? clamp(dot(w, e) / ee, 0.0, 1.0) : 0.0);
            d = min(d, dot(b, b));
        }
        return sqrt(d);
    }

    static float skinMaskAt(float2 p, float3 color, constant SkinUniforms& u, constant float2* pts) {
        if (any(p < u.boundsMin) || any(p > u.boundsMax) || u.regionA.y < 3) { return 0.0; }
        float m = smoothstep(0.0, u.feather, -sdPolygon(p, pts, u.regionA.x, u.regionA.y));
        if (m < 1.0 && u.gateB.w > 0.0 && u.regionD.y >= 3 && u.regionD.w >= 3) {
            float f = u.gateB.z;
            float inExtended = max(smoothstep(0.0, f, -sdPolygon(p, pts, u.regionD.x, u.regionD.y)),
                                   smoothstep(0.0, f, -sdPolygon(p, pts, u.regionD.z, u.regionD.w)));
            if (inExtended > 0.0) {
                m = max(m, inExtended * skinGate(color, u));
            }
        }
        if (m <= 0.0) { return 0.0; }
        uint2 holes[3] = { u.regionA.zw, u.regionB.xy, u.regionB.zw };
        for (int h = 0; h < 3; h++) {
            if (holes[h].y >= 3) {
                m *= smoothstep(u.holeMargin, u.holeMargin + u.feather,
                                sdPolygon(p, pts, holes[h].x, holes[h].y));
            }
        }
        uint2 brows[2] = { u.regionC.xy, u.regionC.zw };
        for (int k = 0; k < 2; k++) {
            if (brows[k].y >= 2) {
                m *= smoothstep(u.browHalfWidth, u.browHalfWidth + u.feather,
                                distPolyline(p, pts, brows[k].x, brows[k].y));
            }
        }
        return m;
    }

    static float3 skinColor(float3 rgb, float m, float brightness, float tone, float redness) {
        float3 c = max(rgb, 0.0);
        if (brightness != 0.0) {
            c = pow(c, float3(exp2(-0.5 * brightness * m)));
        }
        if (tone != 0.0 || redness != 0.0) {
            float y = dot(c, float3(0.299, 0.587, 0.114));
            float cb = (c.b - y) * 0.564;
            float cr = (c.r - y) * 0.713;
            cr *= 1.0 + 0.45 * redness * m;
            cb -= 0.035 * tone * m;
            cr += 0.02 * tone * m;
            float r = y + 1.403 * cr;
            float b = y + 1.773 * cb;
            float g = (y - 0.299 * r - 0.114 * b) / 0.587;
            c = float3(r, g, b);
        }
        return clamp(c, 0.0, 1.0);
    }
    """

    static let kernels = """
    kernel void skinPrepare(texture2d<float, access::sample> src [[texture(0)]],
                            texture2d<float, access::write> t0 [[texture(1)]],
                            texture2d<float, access::write> t1 [[texture(2)]],
                            constant SkinUniforms& u [[buffer(0)]],
                            constant float2* pts [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]])
    {
        if (gid.x >= t0.get_width() || gid.y >= t0.get_height()) { return; }
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        // 4×4 블록 평균: 블록 가운데에서 ±1픽셀 떨어진 네 점을 쌍선형으로 읽으면 각각 2×2 평균이다
        float2 center = (float2(gid) + 0.5) / u.lowSize * u.size;
        float3 color = 0.0;
        for (int k = 0; k < 4; k++) {
            float2 offset = float2((k & 1) ? 1.0 : -1.0, (k & 2) ? 1.0 : -1.0);
            color += src.sample(linearSampler, (center + offset) / u.size).rgb;
        }
        color *= 0.25;
        float m = skinMaskAt(center, color, u, pts);
        t0.write(float4(color, m), gid);
        t1.write(float4(color * color, 0.0), gid);
    }

    kernel void skinBoxH(texture2d<float, access::read> in0 [[texture(0)]],
                         texture2d<float, access::read> in1 [[texture(1)]],
                         texture2d<float, access::write> out0 [[texture(2)]],
                         texture2d<float, access::write> out1 [[texture(3)]],
                         constant SkinUniforms& u [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]])
    {
        int w = int(in0.get_width());
        if (int(gid.x) >= w || gid.y >= in0.get_height()) { return; }
        float4 a = 0.0, b = 0.0;
        for (int k = -u.radius; k <= u.radius; k++) {
            uint2 q = uint2(clamp(int(gid.x) + k, 0, w - 1), gid.y);
            a += in0.read(q);
            b += in1.read(q);
        }
        float n = float(2 * u.radius + 1);
        out0.write(a / n, gid);
        out1.write(b / n, gid);
    }

    static void boxV(texture2d<float, access::read> in0, texture2d<float, access::read> in1,
                     int radius, uint2 gid, thread float4& a, thread float4& b) {
        int h = int(in0.get_height());
        a = 0.0; b = 0.0;
        for (int k = -radius; k <= radius; k++) {
            uint2 q = uint2(gid.x, clamp(int(gid.y) + k, 0, h - 1));
            a += in0.read(q);
            b += in1.read(q);
        }
        float n = float(2 * radius + 1);
        a /= n; b /= n;
    }

    kernel void skinBoxVCoef(texture2d<float, access::read> in0 [[texture(0)]],
                             texture2d<float, access::read> in1 [[texture(1)]],
                             texture2d<float, access::write> out0 [[texture(2)]],
                             texture2d<float, access::write> out1 [[texture(3)]],
                             constant SkinUniforms& u [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]])
    {
        if (gid.x >= in0.get_width() || gid.y >= in0.get_height()) { return; }
        float4 mean, corr;
        boxV(in0, in1, u.radius, gid, mean, corr);
        float3 var = max(corr.rgb - mean.rgb * mean.rgb, 0.0);
        float3 a = var / (var + u.epsilon);
        float3 b = mean.rgb - a * mean.rgb;
        out0.write(float4(a, mean.a), gid);   // 알파 = 번진 마스크
        out1.write(float4(b, 0.0), gid);
    }

    kernel void skinBoxV(texture2d<float, access::read> in0 [[texture(0)]],
                         texture2d<float, access::read> in1 [[texture(1)]],
                         texture2d<float, access::write> out0 [[texture(2)]],
                         texture2d<float, access::write> out1 [[texture(3)]],
                         constant SkinUniforms& u [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]])
    {
        if (gid.x >= in0.get_width() || gid.y >= in0.get_height()) { return; }
        float4 a, b;
        boxV(in0, in1, u.radius, gid, a, b);
        out0.write(a, gid);
        out1.write(b, gid);
    }
    """
}
