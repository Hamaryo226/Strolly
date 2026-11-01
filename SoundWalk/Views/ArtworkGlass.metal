#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// 角の丸い四角の符号付き距離（内側が負）
static float roundBox(float2 p, float b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// 曲が変わったときにジャケットの上に出るガラス（`ArtworkGlassTransition`）の、レンズの曲がり。
// 内側は虫眼鏡のように少し大きく見せ、縁は内側の絵を引き伸ばしたように強く曲げ、縁ほど色をずらす（色収差）。
// ジャケット全体を覆うので、縁でもジャケットの外は読まない
// center: ガラスの中心, halfSize: 半分の大きさ, radius: 角の丸み, strength: 効きの強さ（0で何もしない）,
// bulge: 内側の膨らみ（玉のときは大きく）, rim: 縁の曲がる幅, bounds: ジャケットの大きさ（外は読まない）
[[ stitchable ]] half4 artworkGlassLens(float2 position, SwiftUI::Layer layer, float2 center, float halfSize,
                                        float radius, float strength, float bulge, float rim, float2 bounds) {
    half4 base = layer.sample(position);
    if (strength <= 0.001 || halfSize <= 1.0) return base;
    float2 p = position - center;
    float d = roundBox(p, halfSize, radius);
    if (d > 0.0) return base;

    float e = -d;
    float h = clamp(e / max(rim, 1.0), 0.0, 1.0);
    // 外向きの向き（距離の傾き）
    float2 dx = float2(1.0, 0.0), dy = float2(0.0, 1.0);
    float2 n = float2(roundBox(p + dx, halfSize, radius) - roundBox(p - dx, halfSize, radius),
                      roundBox(p + dy, halfSize, radius) - roundBox(p - dy, halfSize, radius));
    n = length(n) > 0.0001 ? normalize(n) : float2(0.0);

    float r01 = clamp(length(p) / halfSize, 0.0, 1.0);
    float2 lens = -p * bulge * (1.0 - r01 * r01);
    float edge = pow(1.0 - h, 2.2);
    float2 offset = (lens - n * edge * rim * 0.95) * strength;
    float split = (edge * 10.0 + 0.6) * strength;

    // ジャケットの外（透明）を読まないよう、内側に収める
    float2 lo = float2(0.5), hi = bounds - 0.5;
    half4 cr = layer.sample(clamp(position + offset + n * split, lo, hi));
    half4 cg = layer.sample(clamp(position + offset, lo, hi));
    half4 cb = layer.sample(clamp(position + offset - n * split, lo, hi));
    half4 glass = half4(cr.r, cg.g, cb.b, cg.a);
    // 縁のぎざぎざを消す
    float aa = clamp(e / 1.2, 0.0, 1.0);
    return mix(base, glass, half(aa));
}
