// Shared by every scene. LiveScene.swift prepends this file to each Scene.metal.
#include <metal_stdlib>
using namespace metal;

// Points use the pond's convention: x runs 0...aspect, y runs 0...1 downward.
struct Scene {
    float time;
    float aspect;
    float energy;      // 0...1, how much the cursor has moved recently
    float delta;
    float2 cursor;
    float2 velocity;
    float2 drift;      // the cursor, followed slowly
    float2 resolution;
    float2 pulse;      // where the cursor last moved quickly
    float pulseAge;
    float fade;
};

struct SceneVertex {
    float4 position [[position]];
    float2 uv;
};

constexpr sampler imageSampler(address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr sampler mirrorSampler(address::mirrored_repeat, filter::linear, mip_filter::linear);

vertex SceneVertex sceneVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return {float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), uv};
}

float hash11(float p) {
    p = fract(p * 0.1031);
    p *= p + 33.33;
    return fract(p * (p + p));
}

float hash21(float2 p) {
    float3 q = fract(p.xyx * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

float2 hash22(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.xx + q.yz) * q.zy);
}

float hash31(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

float3 hash33(float3 p) {
    p = fract(p * float3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.xxy + p.yxx) * p.zyx);
}

float noise2(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * f * (f * (f * 6 - 15) + 10);
    return mix(mix(hash21(i), hash21(i + float2(1, 0)), f.x),
               mix(hash21(i + float2(0, 1)), hash21(i + 1), f.x), f.y);
}

float noise3(float3 p) {
    float3 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    float4 low = float4(hash31(i), hash31(i + float3(1, 0, 0)), hash31(i + float3(0, 1, 0)), hash31(i + float3(1, 1, 0)));
    float4 high = float4(hash31(i + float3(0, 0, 1)), hash31(i + float3(1, 0, 1)), hash31(i + float3(0, 1, 1)), hash31(i + 1));
    float4 z = mix(low, high, f.z);
    float2 y = mix(z.xz, z.yw, f.x);
    return mix(y.x, y.y, f.y);
}

float fbm2(float2 p, int octaves) {
    float sum = 0, amplitude = 0.5;
    // Rotating every octave hides the lattice that value noise is built on.
    float2x2 turn = float2x2(float2(0.80, 0.60), float2(-0.60, 0.80));
    for (int i = 0; i < octaves; ++i) {
        sum += amplitude * noise2(p);
        p = turn * p * 2.03 + 17.1;
        amplitude *= 0.5;
    }
    return sum;
}

float2 rotate(float2 p, float angle) {
    float c = cos(angle), s = sin(angle);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

float segmentDistance(float2 p, float2 a, float2 b) {
    float2 ab = b - a;
    return length(p - a - ab * saturate(dot(p - a, ab) / max(dot(ab, ab), 1e-9)));
}

// Fills the screen with an image without stretching it.
float2 coverUV(float2 uv, float screenAspect, texture2d<float> image) {
    float imageAspect = float(image.get_width()) / float(image.get_height());
    float2 fill = float2(min(1.0, screenAspect / imageAspect), min(1.0, imageAspect / screenAspect));
    return (uv - 0.5) * fill + 0.5;
}

float3 filmic(float3 x) {
    return saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
}

// Dark gradients band badly in 8 bits, so every scene ends with a little dither.
float4 finish(float3 color, float2 pixel, constant Scene &scene) {
    float grain = hash21(pixel + fract(scene.time) * 61.7) + hash21(pixel + 19.3 + fract(scene.time) * 37.1) - 1;
    return float4(saturate(color * smoothstep(0.0, 1.0, scene.fade) + grain / 255.0), 1);
}
