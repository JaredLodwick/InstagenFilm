#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Multi-ripple reveal shader. Supports up to 4 concurrent ripples with stacking.
// Each ripple is (float2 touchPoint, float2 params) where params = (progress, direction).
// direction: +1.0 = reveal (hide generated), -1.0 = restore (show generated).
// baseAlpha: starting alpha before any active ripples (1.0 = opaque, 0.0 = transparent).
[[ stitchable ]] half4 rippleReveal(
    float2 position,
    SwiftUI::Layer layer,
    float2 size,
    float  baseAlpha,
    float2 r0_touch, float2 r0_params,
    float2 r1_touch, float2 r1_params,
    float2 r2_touch, float2 r2_params,
    float2 r3_touch, float2 r3_params,
    float2 dragOrigin,
    float  dragTime
) {
    float wavefrontWidth = 120.0;
    float halfWidth = wavefrontWidth * 0.5;

    // Corner coordinates for per-ripple max-radius computation
    float2 corners[4] = { float2(0), float2(size.x, 0), float2(0, size.y), size };

    // Ripple slot arrays
    float2 touches[4] = { r0_touch, r1_touch, r2_touch, r3_touch };
    float2 params[4]  = { r0_params, r1_params, r2_params, r3_params };

    // Start with base alpha (state after all completed ripples)
    float alphaMultiplier = baseAlpha;

    // Track strongest wavefront for spectral/glow effects
    float bestWavefrontMask = 0.0;
    float2 bestRadialDir = float2(0.0);

    // Process each active ripple (inactive slots have progress == 0)
    for (int i = 0; i < 4; i++) {
        float progress = params[i].x;
        float direction = params[i].y;

        if (abs(progress) < 0.001) continue;

        // Max radius: farthest corner from this ripple's touch point
        float maxR = 1.0;
        for (int c = 0; c < 4; c++) {
            maxR = max(maxR, length(touches[i] - corners[c]));
        }

        float dist = length(position - touches[i]);
        float wavefrontRadius = progress * maxR * 1.1;
        float distToWavefront = dist - wavefrontRadius;

        // Alpha: smooth transition matching wavefront ring width
        float insideRipple = smoothstep(halfWidth, -halfWidth, distToWavefront);

        // Target alpha: reveal → transparent (0), restore → opaque (1)
        float targetAlpha = direction > 0.0 ? 0.0 : 1.0;

        // Later ripples override earlier ones inside their wavefront
        alphaMultiplier = mix(alphaMultiplier, targetAlpha, insideRipple);

        // Wavefront ring bell curve
        float wavefrontMask = exp(-0.5 * (distToWavefront * distToWavefront) / (wavefrontWidth * wavefrontWidth * 0.25));
        wavefrontMask *= step(0.01, progress) * step(progress, 0.99);

        if (wavefrontMask > bestWavefrontMask) {
            bestWavefrontMask = wavefrontMask;
            bestRadialDir = (dist > 0.001) ? (position - touches[i]) / dist : float2(0.0);
        }
    }

    // Early exit: fully opaque, no wavefront, no drag
    if (bestWavefrontMask < 0.001 && alphaMultiplier > 0.999 && dragTime < 0.001) {
        return layer.sample(position);
    }

    // Drag ripple displacement (cosmetic, radial from drag origin)
    float2 dragDisplacement = float2(0.0);
    if (dragTime > 0.001) {
        float dragDist = length(position - dragOrigin);
        float dragWave = sin(dragDist * 0.3 - dragTime * 12.0);
        float dragFalloff = exp(-dragDist * 0.008) * dragTime;
        float dragMag = dragWave * dragFalloff * 6.0;
        float2 dragDir = (dragDist > 0.001) ? (position - dragOrigin) / dragDist : float2(0.0);
        dragDisplacement = dragDir * dragMag;
    }

    // Refraction + chromatic aberration at wavefront (matched to GlassShader style).
    // No additive glow — just displaced, spectrally-split image content.
    if (bestWavefrontMask > 0.01) {
        // No spatial distortion — only chromatic aberration (color fringing).
        // Aberration spreads red/blue in opposite radial directions from green.
        float2 aberrationDir = bestRadialDir * bestWavefrontMask * 50.0;
        float aberration = 0.8;

        // 15 spectral samples (consistent with GlassShader)
        float3 accumColor = float3(0.0);
        float3 accumWeight = float3(0.0);
        constexpr int sampleCount = 15;

        for (int i = 0; i < sampleCount; i++) {
            float progress = float(i) / float(sampleCount - 1);
            float t = mix(-1.0, 1.0, progress);

            // Spectral weights — smoothstep peaks (GlassShader style)
            float w_r = smoothstep(1.0, 0.0, abs(t - (-1.0)));
            float w_g = smoothstep(1.0, 0.0, abs(t - 0.0));
            float w_b = smoothstep(1.0, 0.0, abs(t - 1.0));
            float3 spectralWeight = float3(w_r, w_g, w_b);

            // Red/blue split in opposite radial directions, green stays centered
            float2 spectralDisp = aberrationDir * aberration * t + dragDisplacement;

            float2 samplePos = position + spectralDisp;
            half4 s = layer.sample(samplePos);

            accumColor += float3(s.rgb) * spectralWeight;
            accumWeight += spectralWeight;
        }

        accumWeight = max(accumWeight, float3(0.001));
        half3 finalColor = half3(accumColor / accumWeight);

        // Pure refraction — no additive glow, just the distorted image with alpha
        half outAlpha = half(alphaMultiplier);
        return half4(finalColor * outAlpha, outAlpha);
    }

    // Non-wavefront pixels (premultiplied alpha)
    float2 samplePos = position + dragDisplacement;
    half4 color = layer.sample(samplePos);

    return half4(color.rgb * half(alphaMultiplier), color.a * half(alphaMultiplier));
}

// Lightweight distortion-only shader for drag ripples on the original image layer.
[[ stitchable ]] float2 dragRippleDistortion(
    float2 position,
    float2 dragOrigin,
    float  dragTime
) {
    if (dragTime < 0.001) return position;
    float dist = length(position - dragOrigin);
    float wave = sin(dist * 0.3 - dragTime * 12.0);
    float falloff = exp(-dist * 0.008) * dragTime;
    float2 dir = (dist > 0.001) ? (position - dragOrigin) / dist : float2(0.0);
    return position + dir * wave * falloff * 6.0;
}
