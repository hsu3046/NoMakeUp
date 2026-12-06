// 부위 색 셰이더 함수 (변형 커널이 부른다). 수식은 FeatureColorPlan 의 lipMask·eyeMask·FeatureColor 와 같아야 한다.
// sdPolygon 은 SkinShaderSource.common 의 것을 쓴다 (먼저 이어 붙인다).

enum FeatureShaderSource {
    static let common = """
    struct FeatureUniforms {
        float2 lipMin;  float2 lipMax;     // 입술 영역 (원본 픽셀). min > max 면 없음
        float2 eyeMin;  float2 eyeMax;     // 두 눈 영역
        float lipFeather;
        float eyeFeather;
        float lipAmount;
        float eyeAmount;
        uint4 lips;                        // 바깥 입술 (시작, 개수), 안쪽 입술
        uint4 eyes;                        // 왼쪽 눈, 오른쪽 눈
    };

    static float lipMaskAt(float2 p, constant FeatureUniforms& f, constant float2* pts) {
        if (f.lips.y < 3) { return 0.0; }
        float h = 0.5 * f.lipFeather;               // 윤곽선 위에서 0.5, 안팎으로 h 씩 전이
        float m = smoothstep(-h, h, -sdPolygon(p, pts, f.lips.x, f.lips.y));
        if (m > 0.0 && f.lips.w >= 3) {
            m *= smoothstep(-h, h, sdPolygon(p, pts, f.lips.z, f.lips.w));
        }
        return m;
    }

    static float eyeMaskAt(float2 p, constant FeatureUniforms& f, constant float2* pts) {
        float m = 0.0;
        if (f.eyes.y >= 3) { m = max(m, smoothstep(0.0, f.eyeFeather, -sdPolygon(p, pts, f.eyes.x, f.eyes.y))); }
        if (f.eyes.w >= 3) { m = max(m, smoothstep(0.0, f.eyeFeather, -sdPolygon(p, pts, f.eyes.z, f.eyes.w))); }
        return m;
    }

    static float3 featureFromYCbCr(float y, float cb, float cr) {
        float r = y + 1.403 * cr;
        float b = y + 1.773 * cb;
        float g = (y - 0.299 * r - 0.114 * b) / 0.587;
        return clamp(float3(r, g, b), 0.0, 1.0);
    }

    static float3 lipColor(float3 rgb, float m, float s) {
        float3 c = max(rgb, 0.0);
        float k = s * m;
        float y0 = dot(c, float3(0.299, 0.587, 0.114));
        float cb0 = (c.b - y0) * 0.564;
        float cr0 = (c.r - y0) * 0.713;
        float gain;                                 // 두 색차 같은 배율 → 색상 유지
        float y;
        if (k > 0.0) {                              // 진하게: 주로 어둡게 + 바이브런스 채도
            gain = 1.0 + 0.35 * k * max(0.0, 1.0 - length(float2(cb0, cr0)) / 0.25);
            y = y0 * (1.0 - 0.12 * k);
        } else {                                    // 연하게: 채도 줄이고 조금 밝게
            gain = 1.0 + 0.5 * k;
            y = y0 * (1.0 - 0.04 * k);
        }
        return featureFromYCbCr(y, cb0 * gain, cr0 * gain);
    }

    static float3 eyeColor(float3 rgb, float m, float s) {
        return clamp(pow(max(rgb, 0.0), float3(exp2(-0.6 * s * m))), 0.0, 1.0);
    }
    """
}
