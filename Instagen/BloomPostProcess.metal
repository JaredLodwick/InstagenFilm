#include <metal_stdlib>
using namespace metal;

// ──────────────────────────────────────────────
// Bloom post-process: extract bright → blur → composite
// Used by RealityKit ARView.renderCallbacks.postProcess
// ──────────────────────────────────────────────

// Extract pixels above a brightness threshold with a soft knee
// so the bloom edge is smooth rather than hard-clipped.
kernel void bloomExtractBright(
    texture2d<half, access::read> source [[texture(0)]],
    texture2d<half, access::write> dest [[texture(1)]],
    constant float &threshold [[buffer(0)]],
    constant float &knee [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= source.get_width() || gid.y >= source.get_height()) return;

    half4 color = source.read(gid);
    half luminance = dot(color.rgb, half3(0.2126h, 0.7152h, 0.0722h));

    // Soft knee: smooth ramp from 0 at (threshold - knee) to 1 at (threshold + knee)
    half t = half(threshold);
    half k = half(knee);

    half contribution;
    if (luminance >= t + k) {
        contribution = 1.0h;
    } else if (luminance <= t - k) {
        contribution = 0.0h;
    } else {
        half edge = clamp((luminance - t + k) / (2.0h * k + 0.0001h), 0.0h, 1.0h);
        contribution = edge * edge;
    }

    dest.write(half4(color.rgb * contribution, 1.0h), gid);
}

// Additive composite: original + bloom * intensity
kernel void bloomComposite(
    texture2d<half, access::read> original [[texture(0)]],
    texture2d<half, access::read> bloom [[texture(1)]],
    texture2d<half, access::write> dest [[texture(2)]],
    constant float &intensity [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= original.get_width() || gid.y >= original.get_height()) return;

    half4 orig = original.read(gid);
    half4 glow = bloom.read(gid);

    dest.write(half4(orig.rgb + glow.rgb * half(intensity), orig.a), gid);
}
