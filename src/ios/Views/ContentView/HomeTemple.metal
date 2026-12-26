#include <metal_stdlib>
using namespace metal;

struct TempleDot {
    float4 position [[position]];
    float diameter [[point_size]];
    float4 ink;
    float3 profile; // radius, Gaussian standard deviation, half extent in points
};

vertex TempleDot psycheTempleParticles(uint index [[vertex_id]],
                                       device const float4 *points [[buffer(0)]],
                                       constant float4 *frame [[buffer(1)]]) {
    const float4 viewport = frame[0];
    const float4 tint = frame[1];
    const float4 particle = points[index];
    const float seed = fract(float(index) * 0.618034f);
    float2 offset = 0.0f;
    float energy = 0.0f;
    // Independent impulses start immediately. No moving radius, no texture
    // displacement. Each tap adds a fresh velocity to the existing motion.
    for (uint i = 0; i < uint(tint.w); ++i) {
        float4 tap = frame[2 + i];
        float2 delta = particle.xy - tap.xy;
        float distance2 = dot(delta, delta);
        float reach = 0.17f + 0.83f * exp(-distance2 / (0.115f * viewport.x * viewport.x));
        float angle = 6.283185f * seed + tap.w;
        float2 direction = float2(cos(angle), sin(angle)) + 0.33f * delta * rsqrt(distance2 + 1.0f);
        float spring = reach * sin((12.0f + 6.0f * seed) * tap.z) * exp(-4.9f * tap.z)
                       * (1.0f - smoothstep(0.72f, 1.0f, tap.z));
        offset += direction * spring * (14.0f + 8.0f * seed);
        energy += abs(spring);
    }
    float2 pos = particle.xy + offset;
    float blur = smoothstep(viewport.w, viewport.w + 62.0f, pos.y);
    float radius = particle.z * (1.0f + min(energy, 1.0f) * 0.23f);
    float sigma = blur * 4.25f;
    float extent = radius + 1.0f / viewport.z + sigma * 2.75f;
    float opacity = particle.w * (tint.x > 0.9f ? 0.76f : 0.65f)
                  * (1.0f - 0.68f * blur) * (1.0f + min(energy, 1.0f));
    TempleDot out;
    out.position = float4(pos / viewport.xy * float2(2, -2) + float2(-1, 1), 0, 1);
    out.diameter = extent * 2.0f * viewport.z;
    out.ink = float4(mix(tint.xyz, float3(1.0f, 0.965f, 0.78f), min(0.72f, energy)), opacity);
    out.profile = float3(radius, sigma, extent);
    return out;
}

fragment half4 psycheTempleDot(TempleDot in [[stage_in]], float2 uv [[point_coord]]) {
    float radius = in.profile.x;
    float sigma = in.profile.y;
    float d = length((uv - 0.5f) * 2.0f * in.profile.z);
    float aa = max(fwidth(d) * 0.55f, 0.12f);
    float crisp = 1.0f - smoothstep(radius - aa, radius + aa, d);
    // Broaden each dot's footprint while preserving its integrated intensity.
    // Only the background blurs, so list text and avatars always stay sharp.
    float variance = radius * radius * 0.5f + sigma * sigma;
    float gaussian = 0.5f * radius * radius / variance * exp(-0.5f * d * d / variance);
    float a = saturate(in.ink.a * mix(crisp, gaussian, smoothstep(0.0f, 1.2f, sigma)));
    return half4(half3(in.ink.rgb * a), half(a));
}
