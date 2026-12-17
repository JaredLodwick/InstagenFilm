#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// ──────────────────────────────────────────────
// Simplex noise (Ashima Arts / Ian McEwan)
// ──────────────────────────────────────────────

static float3 mod289(float3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
static float2 mod289(float2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
static float3 permute(float3 x) { return mod289(((x * 34.0) + 1.0) * x); }

static float snoise(float2 v) {
    const float4 C = float4(
        0.211324865405187,
        0.366025403784439,
       -0.577350269189626,
        0.024390243902439
    );
    float2 i  = floor(v + dot(v, C.yy));
    float2 x0 = v - i + dot(i, C.xx);
    float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
    float4 x12 = x0.xyxy + C.xxzz;
    x12.xy -= i1;
    i = mod289(i);
    float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0))
                                    + i.x + float3(0.0, i1.x, 1.0));
    float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
    m = m * m;
    m = m * m;
    float3 x_ = 2.0 * fract(p * C.www) - 1.0;
    float3 h  = abs(x_) - 0.5;
    float3 ox = floor(x_ + 0.5);
    float3 a0 = x_ - ox;
    m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
    float3 g;
    g.x  = a0.x * x0.x  + h.x * x0.y;
    g.yz = a0.yz * x12.xz + h.yz * x12.yw;
    return 130.0 * dot(m, g);
}

// ──────────────────────────────────────────────
// fBM — fractional Brownian motion (layered noise)
// ──────────────────────────────────────────────

static float fbm(float2 p, float octaves, float lacunarity, float persistence) {
    float value = 0.0;
    float amplitude = 1.0;
    float frequency = 1.0;
    float maxAmp = 0.0;
    int oct = int(clamp(octaves, 1.0, 5.0));

    for (int i = 0; i < oct; i++) {
        value += snoise(p * frequency) * amplitude;
        maxAmp += amplitude;
        amplitude *= persistence;
        frequency *= lacunarity;
    }

    return value / maxAmp;   // normalized to roughly -1..1
}

// ──────────────────────────────────────────────
// Liquid metal: 2D noise texture drifting over a circular stroke
// ──────────────────────────────────────────────

[[ stitchable ]] half4 liquidMetal(
    float2 position,
    half4 color,
    float2 size,              // view dimensions
    float  time,              // elapsed seconds since start
    float2 tiltOffset,        // gyroscope XY shift (negated pitch/roll)
    float  driftAngle,        // direction noise travels (radians)
    float  density,           // noise feature scale
    float  contrast,          // pow exponent for highlight sharpness
    float  octaves,           // fBM layers (1 = smooth, 5 = detailed)
    float  lacunarity,        // frequency multiplier per octave
    float  persistence,       // amplitude decay per octave
    float  chromaticAmount,
    float  highlightIntensity,
    float  warmCoolBalance,   // 0 = cool-biased, 1 = warm-biased
    float  hdrBoost           // EDR peak multiplier (0 = SDR only, 2+ = bright HDR peaks)
) {
    if (color.a < 0.01h) return half4(0.0h);

    // 2D noise coordinates — a noise "sheet" drifts over the stroke
    // tiltOffset slides the pattern opposite to device tilt (Apple Cash hologram style)
    float2 noisePos = (position / size) * density + tiltOffset;
    float2 drift = float2(cos(driftAngle), sin(driftAngle)) * time * 0.4;

    // Sample fBM for R/G/B with chromatic spatial offset
    float chromOffset = chromaticAmount * 0.08;
    float nR = fbm(noisePos + drift + float2(chromOffset, 0.0), octaves, lacunarity, persistence) * 0.5 + 0.5;
    float nG = fbm(noisePos + drift,                            octaves, lacunarity, persistence) * 0.5 + 0.5;
    float nB = fbm(noisePos + drift - float2(chromOffset, 0.0), octaves, lacunarity, persistence) * 0.5 + 0.5;

    // Concentrate into highlights
    nR = pow(nR, contrast);
    nG = pow(nG, contrast);
    nB = pow(nB, contrast);

    // Warm/cool color balance
    float warmBias = 0.7 + warmCoolBalance * 0.6;
    float coolBias = 0.7 + (1.0 - warmCoolBalance) * 0.6;

    half3 result = half3(
        half(nR * highlightIntensity * warmBias),
        half(nG * highlightIntensity),
        half(nB * highlightIntensity * coolBias)
    );

    // EDR peak boost — selectively push bright highlights beyond SDR white (1.0)
    // into Extended Dynamic Range for genuine glow on OLED screens
    half3 peak = max(result - half3(0.4h), half3(0.0h));
    result += peak * peak * half(hdrBoost * 4.0);

    return half4(result * color.a, color.a);
}

// ──────────────────────────────────────────────
// Metallic background: tilt-driven textured highlight
// ──────────────────────────────────────────────

[[ stitchable ]] half4 metallicBg(
    float2 position,
    half4 color,
    float2 size,
    float2 gradientDir,       // normalized direction of the highlight band
    float  chromaticAmount,
    float  time,
    float  displayScale,
    float  noiseScale,
    float  highlightIntensity,
    float  highlightWidth,
    float  noiseSpeed,
    float2 tiltOffset,        // gyroscope XY shift (slides highlight over surface)
    float  hdrBoost           // EDR peak multiplier
) {
    // Normalize position to 0..1, apply tilt shift to slide the highlight
    float2 uv = position / size;
    float2 shiftedUV = uv + tiltOffset;

    // Project shifted position onto gradient axis
    float axisPos = dot(shiftedUV - 0.5, gradientDir) + 0.5;

    // Broad gaussian-like highlight band
    float highlightCenter = 0.5;
    float diff = axisPos - highlightCenter;
    float highlight = highlightIntensity * exp(-(diff * diff) / (2.0 * highlightWidth * highlightWidth));

    // Noise UV — also shifted by tilt so noise moves with the highlight
    float2 pixelPos = position * displayScale;
    float2 noiseUV = pixelPos / noiseScale + float2(time * noiseSpeed, 0.0) + tiltOffset * 5.0;
    float nCenter = snoise(noiseUV) * 0.5 + 0.5;

    // Chromatic aberration: sample noise at offset positions along gradient dir for R and B
    float aberrationOffset = chromaticAmount * 0.6;
    float2 rNoiseUV = noiseUV + gradientDir * aberrationOffset;
    float2 bNoiseUV = noiseUV - gradientDir * aberrationOffset;
    float nR = snoise(rNoiseUV) * 0.5 + 0.5;
    float nB = snoise(bNoiseUV) * 0.5 + 0.5;

    // Noise is only visible proportional to highlight brightness
    half3 texturedHighlight = half3(
        half(nR * highlight),
        half(nCenter * highlight),
        half(nB * highlight)
    );

    // EDR peak boost — only bright highlight peaks, not the noise floor
    half3 bgPeak = max(texturedHighlight - half3(0.15h), half3(0.0h));
    texturedHighlight += bgPeak * bgPeak * half(hdrBoost * 40.0);

    return half4(texturedHighlight, 1.0h);
}
