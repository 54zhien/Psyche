#include <metal_stdlib>
#include <SwiftUI/SwiftUI.h>
using namespace metal;

// A radial impulse with a smaller return wave. Sample only the dot layer so
// a passing crest can never tint a transparent gap or a foreground control.
[[ stitchable ]] half4 psycheTempleWave(float2 position, SwiftUI::Layer layer,
                                       float2 origin, float front, float attack, float phase) {
    float2 delta = position - origin;
    float distance = length(delta);
    float lag = distance - front;
    if (lag < -108.0f || lag > 54.0f) {
        return layer.sample(position);
    }
    float crest = 1.0f - smoothstep(0.0f, 54.0f, abs(lag));
    float echo = 1.0f - smoothstep(0.0f, 49.0f, abs(lag + 59.0f));
    float2 direction = delta / max(1.0f, distance);
    float2 tangent = float2(-direction.y, direction.x);
    float drift = sin(position.x * 0.072f + position.y * 0.12f + phase);
    float2 displacement = direction * (6.2f * crest - 2.6f * echo) + tangent * drift * 1.5f * crest;
    half4 dot = layer.sample(position - displacement * attack);
    half light = half((crest + 0.21f * echo) * attack);
    dot.rgb = mix(dot.rgb, half3(dot.a, dot.a * 0.965h, dot.a * 0.76h), light * 0.8h);
    half glint = half(smoothstep(0.60f, 1.0f, drift)) * light;
    return dot * (1.0h + min(2.45h * light + 1.25h * glint, (1.0h - dot.a) / max(0.001h, dot.a)));
}
