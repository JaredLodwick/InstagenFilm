//
//  FilmKernels.metal
//  Film simulation engine — compute kernels
//
//  The pipeline models what physically happens to a piece of film:
//
//    halationExtract   Light bright enough to punch through the emulsion
//                      is gathered into a low-resolution "will bounce back
//                      off the film base" map.
//    exposeActivate    Photons activate silver halide crystals. Activation
//                      is stochastic (Poisson), so grain is a consequence
//                      of the physics, not an overlay. Activated fraction
//                      is converted back to an effective exposure and run
//                      through each layer's H&D characteristic curve to
//                      get dye density.
//    blurH / blurV     Two jobs share these separable Gaussian passes:
//                      (1) dye-cloud diffusion — developed dye spreads a
//                      few pixels, per layer; (2) halation spread — the
//                      extracted highlight map is blurred very wide at
//                      quarter resolution before exposeActivate reads it.
//    printThrough      The negative is "printed": each channel's positive
//                      value grows with the density of the dye that absorbs
//                      the complementary colour, per-stock balance and
//                      paper contrast applied, then display gamma.
//
//  Density textures pack the three layers as RGB in layer order:
//  .r = blue-sensitive layer (yellow dye), .g = green-sensitive (magenta),
//  .b = red-sensitive (cyan). All internal textures are linear rgba16Float.
//
//  FilmUniforms MUST match the Swift struct in FilmEngine.swift field for
//  field. Everything is float4/int4/uint4 so the layout is unambiguous.
//

#include <metal_stdlib>
using namespace metal;

struct FilmUniforms {
    float4 sens0;        // blue-sensitive layer:  rgb = sensitivity, w = speed
    float4 sens1;        // green-sensitive layer
    float4 sens2;        // red-sensitive layer
    float4 hdA0;         // per layer: x = gamma, y = toe, z = shoulder, w = dMin
    float4 hdA1;
    float4 hdA2;
    float4 hdB0;         // per layer: x = dMax, y = crystals per pixel, zw unused
    float4 hdB1;
    float4 hdB2;
    float4 dyeRadius;    // dye diffusion radius per layer (xyz), w unused
    float4 halation;     // x = strength, y = threshold, z unused, w unused
    float4 halationTint; // rgb = tint of the reflected light
    float4 print;        // rgb = print balance, w = paper contrast
    float4 print2;       // x = display gamma exponent (1/gamma), y = print lift,
                         // z = paper toe (density units, 0 = off)
    float4 misc;         // x = exposure scale, y = monochrome flag, z = input-is-sRGB flag
    int4   tile;         // x = expose origin Y, y = print origin Y, z = halo rows, w unused
    uint4  seedVec;      // x = per-photo seed
    float4 filmBase;     // rgb = unexposed base+mask transmittance (debug negative view only)
    float4 debug;        // x = clean-develop flag (expectation instead of the Poisson draw),
                         // y = layer index for the layerView debug kernel, zw unused
    float4 paper;        // print paper H&D (print stage v3): x = DMin, y = DMax,
                         // z = centre (log10 paper exposure), w = steepness
    float4 halationWeights; // per-layer halation weights (differentiation
                         // pass): xyz in layer order [blue, green, red]-
                         // sensitive, w unused. Appended at the END: every
                         // pre-existing field offset is unchanged.
    float4 hdr;          // HDR gain pass (printGainMap only): x = toe-
                         // applied key eff (frame luminance median),
                         // y = ratio floor, z = gain slope, w = gain cap
    float4 hdr2;         // x = halation boost, y = image width,
                         // z = image height, w unused. Also appended.
};

struct BlurUniforms {
    float4 radii;        // per-channel blur radius in pixels (xyz), w unused
};

// MARK: - Random number generation
//
// Splitmix-style stream seeded per pixel per layer from a hash of the
// pixel's GLOBAL coordinates plus the per-photo seed, so a photo always
// develops identically for a given seed, and tiles can be processed in any
// order without changing the result.

static uint rngNext(thread uint &state) {
    state += 0x9E3779B9u;
    uint z = state;
    z = (z ^ (z >> 16)) * 0x85EBCA6Bu;
    z = (z ^ (z >> 13)) * 0xC2B2AE3Du;
    return z ^ (z >> 16);
}

static float randUniform(thread uint &state) {
    // Top 24 bits -> [0, 1) with full float mantissa precision.
    return float(rngNext(state) >> 8) * (1.0f / 16777216.0f);
}

static float randGaussian(thread uint &state) {
    // Box-Muller.
    float u1 = max(randUniform(state), 1e-7f);
    float u2 = randUniform(state);
    return sqrt(-2.0f * log(u1)) * cos(6.28318530718f * u2);
}

static uint pixelSeed(uint x, uint y, uint layer, uint seed) {
    uint h = seed ^ (x * 0x9E3779B1u) ^ (y * 0x85EBCA77u) ^ (layer * 0x27D4EB2Fu);
    h ^= h >> 15;
    h *= 0x2C1B3C6Du;
    h ^= h >> 12;
    h *= 0x297A2D39u;
    h ^= h >> 15;
    return h;
}

// Poisson draw for the number of activated crystals in one pixel of one
// layer. Exact Knuth sampler for small means (deep shadows, where grain
// character matters most and counts are tiny); normal approximation for
// large means, where the distribution is indistinguishable from Gaussian.
static float poissonSample(float lambda, thread uint &rng) {
    if (lambda <= 0.0f) return 0.0f;
    if (lambda < 30.0f) {
        float L = exp(-lambda);
        float p = 1.0f;
        int k = 0;
        do {
            k++;
            p *= randUniform(rng);
        } while (p > L && k < 200);
        return float(k - 1);
    }
    float g = randGaussian(rng);
    return max(lambda + sqrt(lambda) * g, 0.0f);
}

// MARK: - Colour helpers

static float3 decodeSRGB(float3 c) {
    float3 lo = c / 12.92f;
    float3 hi = pow((c + 0.055f) / 1.055f, float3(2.4f));
    return mix(lo, hi, step(float3(0.04045f), c));
}

static float3 readScene(texture2d<float, access::read> src, uint2 coord, float decodeFlag) {
    float3 rgb = src.read(coord).rgb;
    if (decodeFlag > 0.5f) rgb = decodeSRGB(rgb);
    return rgb;
}

// MARK: - H&D characteristic curve
//
// Density as a function of log10 exposure: flat at dMin below the toe,
// flat at dMax above the shoulder, power segment in between. A first
// approximation of the true S-curve (see README).

static float hdDensity(float logE, float gamma, float toe, float shoulder,
                       float dMin, float dMax) {
    float t = clamp((logE - toe) / max(shoulder - toe, 1e-4f), 0.0f, 1.0f);
    return dMin + (dMax - dMin) * pow(t, gamma);
}

// MARK: - Halation extraction
//
// Runs at quarter resolution. Averages a 4x4 block (4 taps) of scene
// luminance and keeps only the part above the stock's threshold, with a
// smooth knee — halation is a highlights-only phenomenon. The result is
// blurred wide by the blur passes and read by exposeActivate as extra
// exposure arriving from behind the emulsion.

kernel void halationExtract(texture2d<float, access::read>  src [[texture(0)]],
                            texture2d<float, access::write> dst [[texture(1)]],
                            constant FilmUniforms &u        [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;

    int2 base = int2(gid) * 4;
    int2 limit = int2(src.get_width(), src.get_height()) - 1;
    const int2 offs[4] = { int2(0, 0), int2(2, 0), int2(0, 2), int2(2, 2) };
    float lum = 0.0f;
    for (int i = 0; i < 4; i++) {
        int2 c = clamp(base + offs[i], int2(0), limit);
        float3 rgb = readScene(src, uint2(c), u.misc.z);
        lum += dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
    }
    lum *= 0.25f;

    float thr = u.halation.y;
    float over = clamp((lum - thr) / max(1.0f - thr, 1e-4f), 0.0f, 1.0f);
    float h = over * over * (3.0f - 2.0f * over);   // smoothstep knee
    dst.write(float4(h, 0.0f, 0.0f, 1.0f), gid);
}

// MARK: - Separable Gaussian blur (dye diffusion + halation spread)
//
// Per-channel radius: dye clouds spread by different amounts per layer,
// and halation uses only the red channel of its map. A radius below 0.5
// passes the channel through untouched. Weights are normalised, so this
// is a diffusion of dye AMOUNT (density), not a blur of a finished image.

static float channelWeight(float fk, float radius) {
    if (radius < 0.5f) return (fk == 0.0f) ? 1.0f : 0.0f;
    if (abs(fk) > ceil(radius)) return 0.0f;
    float sigma = radius * 0.5f;
    return exp(-(fk * fk) / (2.0f * sigma * sigma));
}

kernel void blurH(texture2d<float, access::read>  src [[texture(0)]],
                  texture2d<float, access::write> dst [[texture(1)]],
                  constant BlurUniforms &b            [[buffer(0)]],
                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float radii[3] = { b.radii.x, b.radii.y, b.radii.z };
    int maxR = min(int(ceil(max(b.radii.x, max(b.radii.y, b.radii.z)))), 128);
    float acc[3] = { 0.0f, 0.0f, 0.0f };
    float wsum[3] = { 0.0f, 0.0f, 0.0f };
    int w = int(src.get_width());
    for (int k = -maxR; k <= maxR; k++) {
        int sx = clamp(int(gid.x) + k, 0, w - 1);
        float3 v = src.read(uint2(sx, gid.y)).rgb;
        float pv[3] = { v.x, v.y, v.z };
        for (int c = 0; c < 3; c++) {
            float wgt = channelWeight(float(k), radii[c]);
            acc[c] += pv[c] * wgt;
            wsum[c] += wgt;
        }
    }
    float3 out = float3(acc[0] / max(wsum[0], 1e-6f),
                        acc[1] / max(wsum[1], 1e-6f),
                        acc[2] / max(wsum[2], 1e-6f));
    dst.write(float4(out, 1.0f), gid);
}

kernel void blurV(texture2d<float, access::read>  src [[texture(0)]],
                  texture2d<float, access::write> dst [[texture(1)]],
                  constant BlurUniforms &b            [[buffer(0)]],
                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float radii[3] = { b.radii.x, b.radii.y, b.radii.z };
    int maxR = min(int(ceil(max(b.radii.x, max(b.radii.y, b.radii.z)))), 128);
    float acc[3] = { 0.0f, 0.0f, 0.0f };
    float wsum[3] = { 0.0f, 0.0f, 0.0f };
    int h = int(src.get_height());
    for (int k = -maxR; k <= maxR; k++) {
        int sy = clamp(int(gid.y) + k, 0, h - 1);
        float3 v = src.read(uint2(gid.x, sy)).rgb;
        float pv[3] = { v.x, v.y, v.z };
        for (int c = 0; c < 3; c++) {
            float wgt = channelWeight(float(k), radii[c]);
            acc[c] += pv[c] * wgt;
            wsum[c] += wgt;
        }
    }
    float3 out = float3(acc[0] / max(wsum[0], 1e-6f),
                        acc[1] / max(wsum[1], 1e-6f),
                        acc[2] / max(wsum[2], 1e-6f));
    dst.write(float4(out, 1.0f), gid);
}

// MARK: - Exposure and crystal activation (the core simulation)
//
// For each pixel and layer:
//   1. Layer exposure E = dot(scene, sensitivity), plus halation exposure
//      arriving from behind: the (already blurred) halation map scaled by
//      strength, distributed across layers by dot(tint, sensitivity) and
//      the stock's per-layer halation weights (u.halationWeights) - the
//      physical asymmetry of halation: the returning light has been
//      filtered by two passes through the emulsion and meets the
//      red-sensitive layer first, so a rem-jet-stripped stock takes it
//      overwhelmingly there (Tungsten 800T: weights (0.25, 0.45, 1.85);
//      (1, 1, 1) elsewhere leaves the tint distribution untouched).
//   2. Each crystal activates with probability p = 1 - exp(-E * speed)
//      (the chance at least one photon hit it). The activated count is a
//      Poisson draw with mean crystalsPerPixel * p.
//   3. The activated fraction is an unbiased estimate of p; inverting the
//      activation curve recovers an effective exposure E' that carries
//      the Poisson noise. Grain IS that noise — nothing is added later.
//   4. E' runs through the layer's H&D curve to give dye density.
//
// Writes into a tile of the density texture; gid is tile-local and the
// tile's global origin is in u.tile.x. Reads of the source are clamped,
// which gives the dye-diffusion halo its edge behaviour.

static float layerDensity(float3 scene, float halExposure,
                          float4 sens, float4 hdA, float4 hdB,
                          float4 tint, uint rngSeed, bool clean) {
    float E = dot(scene, sens.rgb) + halExposure * dot(tint.rgb, sens.rgb);
    E = max(E, 0.0f);
    float speed = sens.w;
    float p = 1.0f - exp(-E * speed);
    float n = hdB.y;                                  // crystals per pixel
    float activated;
    if (clean) {
        // Clean develop (debug): the EXPECTED activated count
        // instead of a Poisson draw. f then equals p exactly, the
        // recovered exposure is the true E, and the density is the
        // grain-free mean - same H&D, same everything, no noise.
        activated = n * p;
    } else {
        uint rng = rngSeed;
        activated = poissonSample(n * p, rng);
    }
    float f = clamp(activated / max(n, 1.0f), 0.0f, 0.9999f);
    // Invert activation to recover the noisy effective exposure. When
    // f == 0 the pixel developed nothing: logE falls below the toe and
    // the H&D curve returns dMin, as it should.
    float eEff = -log(1.0f - f) / max(speed, 1e-4f);
    float logE = log10(max(eEff, 1e-7f));
    return hdDensity(logE, hdA.x, hdA.y, hdA.z, hdA.w, hdB.x);
}

kernel void exposeActivate(texture2d<float, access::read>   src [[texture(0)]],
                           texture2d<float, access::sample> hal [[texture(1)]],
                           texture2d<float, access::write> dst [[texture(2)]],
                           constant FilmUniforms &u            [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;

    int gx = int(gid.x);
    int gy = int(gid.y) + u.tile.x;
    int2 limit = int2(src.get_width(), src.get_height()) - 1;
    int2 sc = clamp(int2(gx, gy), int2(0), limit);
    float3 scene = readScene(src, uint2(sc), u.misc.z) * u.misc.x;

    // Halation arrives from the whole frame, so it is sampled from the
    // quarter-resolution map with normalised coordinates. It is
    // scaled by the same exposure scale as the direct scene light
    // (u.misc.x: stock scale x user trim x negative-metering
    // factor) - halation IS scene light that took a detour through
    // the film base, so when metering turns the scene down, the
    // halation must come down with it. Before bug #6 it was left
    // unscaled, which was only harmless while the exposure scale
    // stayed near 1.
    constexpr sampler halSampler(coord::normalized, address::clamp_to_edge,
                                 filter::linear);
    float2 ncoord = (float2(gx, gy) + 0.5f) / float2(src.get_width(), src.get_height());
    float halExposure = hal.sample(halSampler, ncoord).r * u.halation.x * u.misc.x;

    float4 sens[3] = { u.sens0, u.sens1, u.sens2 };
    float4 hdA[3]  = { u.hdA0,  u.hdA1,  u.hdA2 };
    float4 hdB[3]  = { u.hdB0,  u.hdB1,  u.hdB2 };
    float3 d;
    for (int layer = 0; layer < 3; layer++) {
        uint seed = pixelSeed(uint(max(gx, 0)), uint(max(gy, 0)),
                              uint(layer), u.seedVec.x);
        d[layer] = layerDensity(scene, halExposure * u.halationWeights[layer],
                                sens[layer], hdA[layer],
                                hdB[layer], u.halationTint, seed,
                                u.debug.x > 0.5f);
    }
    dst.write(float4(d, 1.0f), gid);
}

// MARK: - Print-through
//
// The negative is printed onto paper (print stage v3, 2026-12-16):
// the paper is a real H&D emulsion, not the power law this kernel
// ran through v2.1. Light through a dye of density D reaches the
// paper in proportion to 10^-D; the paper darkens with that
// exposure along its own characteristic curve, and the print's
// value is the paper's reflectance:
//   pe  = 10^(-eff' * contrast) * printBalance   (paper exposure)
//   S   = 0.5 * (1 + tanh(steepness * (log10(pe) - centre)))
//   P   = DMin + (DMax - DMin) * S               (paper density)
//   out = (lift + (1 - lift) * 10^(-P))^(1/gamma)
// Subtracting the per-layer dMin (base + fog + orange mask) is
// what sets the print's black point. Channel mapping follows the
// dyes: the red channel of the print is controlled by cyan dye
// (red-sensitive layer, density .b), green by magenta (.g), blue
// by yellow (.r).
//
// The H&D shape is the point: shadows crush toward
// (10^-DMax)^(1/gamma) (true black, reached smoothly through the
// tanh toe), highlights roll off toward (10^-DMin)^(1/gamma)
// (a soft shoulder - no hard clip at any paper grade, which is
// what the old (10^(eff*C) - 1) * balance law could not do: its
// highlights clipped or its exposure guard strangled the key).
// Paper parameters ride in u.paper (per stock; see FilmStock).
//
// Before the paper curve, eff passes through the paper toe
// (print2.z, per stock): eff' = eff^2 / (eff + toe). The toe is a
// density-referenced subtraction - it tends to (eff - toe) for
// dense pixels and compresses the bottom of the shadow leg
// quadratically - which re-references the lifted shadow floor
// every ProRAW negative carries before the paper sees it (print
// stage v2). The auto-print solver's paperDisplay() replays this
// exact curve, and the grain cloud's PrintDensitySampler inverts
// it in closed form (atanh for the tanh).
//
// gid covers the tile's valid rows only; the density tile is read at
// +halo rows and the output written at +printOriginY.

kernel void printThrough(texture2d<float, access::read>  density [[texture(0)]],
                         texture2d<float, access::write> dst     [[texture(1)]],
                         constant FilmUniforms &u                [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= density.get_width()) return;
    uint dy = gid.y + uint(u.tile.z);
    if (dy >= density.get_height()) return;

    float3 d = density.read(uint2(gid.x, dy)).rgb;
    float3 dMin = float3(u.hdA0.w, u.hdA1.w, u.hdA2.w);
    float3 eff = max(d - dMin, float3(0.0f));
    float toe = u.print2.z;
    if (toe > 1e-4f) {
        eff = eff * eff / (eff + float3(toe));
    }
    float contrast = u.print.w;

    float3 effForChannel;
    if (u.misc.y > 0.5f) {
        // Monochrome: layers were collapsed, so any channel carries the
        // same density; the green (middle) layer is the canonical one.
        effForChannel = float3(eff.g);
    } else {
        effForChannel = float3(eff.b, eff.g, eff.r);  // cyan -> red, magenta -> green, yellow -> blue
    }

    // Paper exposure: light through the negative, times the
    // printer's per-channel gain (the effective print balance,
    // auto-print factors already folded in).
    float3 pe = pow(10.0f, -effForChannel * contrast) * u.print.rgb;
    float3 logPe = log10(max(pe, float3(1e-6f)));
    float3 sCurve = 0.5f + 0.5f * tanh(u.paper.w * (logPe - u.paper.z));
    float3 paperDensity = u.paper.x + (u.paper.y - u.paper.x) * sCurve;
    float3 rgb = pow(10.0f, -paperDensity);
    // Print lift: raises the black point toward (but never to) white.
    rgb = u.print2.y + (1.0f - u.print2.y) * rgb;
    rgb = pow(max(rgb, float3(0.0f)), float3(u.print2.x));
    dst.write(float4(rgb, 1.0f), uint2(gid.x, gid.y + uint(u.tile.y)));
}

// MARK: - Debug stage renders (dev-data pass 2)
//
// Side renders for tuning, computed from the same developed density
// tiles the print used. None of them feeds back into development:
// the print a shot gets is bit-identical whether or not these run.
//
// negativeView  The developed film AS FILM - the "real negative
//   looking negative": light through the negative on a lightbox.
//   Per print channel, transmittance t = 10^-eff (eff = density -
//   dMin, the same eff printThrough reads), mapped through the dye
//   correspondence (red channel <- cyan dye = layer 2, green <-
//   magenta = layer 1, blue <- yellow = layer 0; monochrome uses
//   the middle layer for all three, as printThrough does). The
//   result is multiplied by the stock's filmBase - the unexposed
//   base+mask transmittance, which is what makes blank colour
//   negative orange - and display-gamma encoded (print2.x) so it
//   reads on screen the way a lightbox photo would. NO paper
//   curve, NO toe, NO balance, NO lift: this is the negative, not
//   a print of it. An unexposed pixel (eff == 0) renders exactly
//   filmBase^(1/gamma); a fully exposed pixel renders near black.
//   Tile addressing mirrors printThrough (read at +halo, write at
//   +printOriginY).
//
// layerView  One dye layer's effective density as grayscale:
//   grey = 1 - clamp(eff / (dMax - dMin)) - eff 0 (no dye) is
//   white, the layer's maximum eff is black, linear in density
//   between. The layer is u.debug.y. Same tile addressing.
//
// halationView  The halation extraction mask (the blurred
//   quarter-resolution map exposeActivate consumed), as grayscale:
//   mask value 0 -> black, 1 (full halation) -> white. Rendered at
//   the map's native quarter resolution.

kernel void negativeView(texture2d<float, access::read>  density [[texture(0)]],
                         texture2d<float, access::write> dst     [[texture(1)]],
                         constant FilmUniforms &u                [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= density.get_width()) return;
    uint dy = gid.y + uint(u.tile.z);
    if (dy >= density.get_height()) return;

    float3 d = density.read(uint2(gid.x, dy)).rgb;
    float3 dMin = float3(u.hdA0.w, u.hdA1.w, u.hdA2.w);
    float3 eff = max(d - dMin, float3(0.0f));

    float3 t;
    if (u.misc.y > 0.5f) {
        t = float3(pow(10.0f, -eff.g));
    } else {
        t = float3(pow(10.0f, -eff.b),   // cyan dye (layer 2) absorbs red
                   pow(10.0f, -eff.g),   // magenta dye (layer 1) absorbs green
                   pow(10.0f, -eff.r));  // yellow dye (layer 0) absorbs blue
    }
    float3 rgb = pow(max(u.filmBase.rgb * t, float3(0.0f)), float3(u.print2.x));
    dst.write(float4(rgb, 1.0f), uint2(gid.x, gid.y + uint(u.tile.y)));
}

kernel void layerView(texture2d<float, access::read>  density [[texture(0)]],
                      texture2d<float, access::write> dst     [[texture(1)]],
                      constant FilmUniforms &u                [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= density.get_width()) return;
    uint dy = gid.y + uint(u.tile.z);
    if (dy >= density.get_height()) return;

    float4 hdA[3] = { u.hdA0, u.hdA1, u.hdA2 };
    float4 hdB[3] = { u.hdB0, u.hdB1, u.hdB2 };
    int layer = clamp(int(u.debug.y + 0.5f), 0, 2);
    float3 d = density.read(uint2(gid.x, dy)).rgb;
    float eff = max(d[layer] - hdA[layer].w, 0.0f);
    float span = max(hdB[layer].x - hdA[layer].w, 1e-4f);
    float gray = 1.0f - clamp(eff / span, 0.0f, 1.0f);
    dst.write(float4(gray, gray, gray, 1.0f), uint2(gid.x, gid.y + uint(u.tile.y)));
}

kernel void halationView(texture2d<float, access::read>  hal [[texture(0)]],
                         texture2d<float, access::write> dst [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    uint2 c = min(gid, uint2(hal.get_width() - 1, hal.get_height() - 1));
    float h = clamp(hal.read(c).r, 0.0f, 1.0f);
    dst.write(float4(h, h, h, 1.0f), gid);
}

// MARK: - Print preview (viewfinder approximation)
//
// The preview pipeline (FilmPreview.swift) replays the development
// math in pointwise form so the viewfinder can show approximately
// what the loaded stock will print - colour, contrast, key, cast,
// halation - before the shutter fires. It is a READ-ONLY
// approximation: nothing here feeds development, and no existing
// kernel above is touched. The differences from the real pipeline
// are deliberate and documented in PREVIEW-NOTES.md:
//
//   * The input is the camera's PROCESSED preview feed (sRGB,
//     tone-mapped, highlight-clipped), not the ProRAW decode
//     development uses. Colour / contrast / key track closely;
//     highlight headroom does not exist in the feed, so the
//     brightest highlights print a little harder than they will
//     from the negative.
//   * The negative stage is the CLEAN develop pointwise: with the
//     expected crystal activation (f == p), the recovered exposure
//     is the true E, so density = hdDensity(log10(E)) exactly -
//     the same identity the engine's clean debug render relies
//     on. Crystal sampling (grain) is not simulated here; a
//     cheap density-space noise in previewPrint gives the mood.
//   * Dye diffusion is skipped: at preview resolution the stocks'
//     dye spreads are sub-pixel.
//   * Negative metering and the auto-print solve run in
//     FilmPreview.swift on 64x64 statistics, with the same
//     targets, clamps and curve as the engine's stages.
//
// PreviewUniforms is a preview-local block (not FilmUniforms):
// the head mirrors the engine's field order for the shared
// parameters so the values are filled the same way, and the
// preview-only fields (grain, frame counter) ride at the end.

struct PreviewUniforms {
    float4 sens0;        // layer sensitivities, w = speed (unused:
    float4 sens1;        // the clean identity needs no speed)
    float4 sens2;
    float4 hdA0;         // per layer: gamma, toe, shoulder, dMin
    float4 hdA1;
    float4 hdA2;
    float4 hdB0;         // per layer: x = dMax, y = crystals per pixel
    float4 hdB1;
    float4 hdB2;
    float4 halation;     // x = strength, y = threshold
    float4 halationTint; // rgb = tint of the reflected light
    float4 halationWeights; // per-layer halation weights, layer order
    float4 print;        // rgb = EFFECTIVE print balance (stock x
                         // user balance x solver exposure/balance),
                         // w = effective paper contrast
    float4 print2;       // x = 1/display gamma, y = print lift,
                         // z = paper toe
    float4 paper;        // paper H&D: DMin, DMax, centre, steepness
    float4 misc;         // x = total exposure scale (stock scale x
                         // user trim x preview metering factor),
                         // y = monochrome flag, zw unused
    float4 grain;        // x = preview grain strength (0 = off;
                         // ~0.55 = the shipped reduced level),
                         // yzw unused
    uint4  frame;        // x = frame counter (grain animation seed)
};

// The preview negative, pointwise: layer exposure from the scene
// plus halation arriving from behind (tint-distributed, per-layer
// weighted, metered by the same misc.x as the direct light -
// exactly exposeActivate's arrangement), then the H&D curve on
// log10(E). With f == p the activation inversion is the identity,
// so this is the engine's clean-develop density.
static float3 previewDensity(float3 scene, float halSample,
                             constant PreviewUniforms &u) {
    float4 sens[3] = { u.sens0, u.sens1, u.sens2 };
    float4 hdA[3]  = { u.hdA0,  u.hdA1,  u.hdA2 };
    float4 hdB[3]  = { u.hdB0,  u.hdB1,  u.hdB2 };
    float halExposure = halSample * u.halation.x * u.misc.x;
    float3 d;
    for (int layer = 0; layer < 3; layer++) {
        float E = u.misc.x * dot(scene, sens[layer].rgb)
                + halExposure * u.halationWeights[layer]
                    * dot(u.halationTint.rgb, sens[layer].rgb);
        E = max(E, 0.0f);
        d[layer] = hdDensity(log10(max(E, 1e-7f)),
                             hdA[layer].x, hdA[layer].y, hdA[layer].z,
                             hdA[layer].w, hdB[layer].x);
    }
    return d;
}

// Linearize the processed preview feed: sample the sRGB-encoded
// video frame and decode it to linear, at preview resolution.
kernel void previewLinearize(texture2d<float, access::sample> src [[texture(0)]],
                             texture2d<float, access::write>  dst [[texture(1)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge,
                        filter::linear);
    float2 uv = (float2(gid) + 0.5f)
              / float2(dst.get_width(), dst.get_height());
    float3 enc = src.sample(s, uv).rgb;
    dst.write(float4(decodeSRGB(enc), 1.0f), gid);
}

// Halation extraction for the preview: halationExtract's knee
// math, but the input is already linear (the linearized feed), so
// no sRGB decode is applied. Runs at quarter preview resolution;
// the shared blurH/blurV passes spread the map (their
// BlurUniforms layout is unchanged).
kernel void previewHalationExtract(texture2d<float, access::read>  src [[texture(0)]],
                                   texture2d<float, access::write> dst [[texture(1)]],
                                   constant PreviewUniforms &u       [[buffer(0)]],
                                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;

    int2 base = int2(gid) * 4;
    int2 limit = int2(src.get_width(), src.get_height()) - 1;
    const int2 offs[4] = { int2(0, 0), int2(2, 0), int2(0, 2), int2(2, 2) };
    float lum = 0.0f;
    for (int i = 0; i < 4; i++) {
        int2 c = clamp(base + offs[i], int2(0), limit);
        float3 rgb = src.read(uint2(c)).rgb;
        lum += dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
    }
    lum *= 0.25f;

    float thr = u.halation.y;
    float over = clamp((lum - thr) / max(1.0f - thr, 1e-4f), 0.0f, 1.0f);
    float h = over * over * (3.0f - 2.0f * over);   // smoothstep knee
    dst.write(float4(h, 0.0f, 0.0f, 1.0f), gid);
}

// The preview negative at full preview resolution: the linearized
// feed plus the blurred halation map, through previewDensity.
kernel void previewNegative(texture2d<float, access::read>   src [[texture(0)]],
                            texture2d<float, access::sample> hal [[texture(1)]],
                            texture2d<float, access::write>  dst [[texture(2)]],
                            constant PreviewUniforms &u        [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float3 scene = src.read(gid).rgb;
    constexpr sampler halSampler(coord::normalized, address::clamp_to_edge,
                                 filter::linear);
    float2 ncoord = (float2(gid) + 0.5f)
                  / float2(src.get_width(), src.get_height());
    float halSample = hal.sample(halSampler, ncoord).r;
    dst.write(float4(previewDensity(scene, halSample, u), 1.0f), gid);
}

// The preview print: printThrough's paper H&D, pointwise, with
// the effective print stock (auto-print factors and Lab Controls
// already folded into u.print / u.print2 on the CPU side), plus
// the optional preview grain. The grain is density-space noise
// added to eff BEFORE the paper curve, so the paper's own local
// contrast shapes its visibility the way it shapes the real
// grain's: per-layer Gaussian draws (the engine's RNG, seeded
// per frame so the grain animates), sigma scaled from the
// layer's crystal population (fewer crystals per pixel = louder
// grain, the engine's 1/sqrt(n) law) and shaped by the layer's
// position on its H&D curve (t recovered from the density:
// grain grows as exposure climbs the curve). It is a mood
// texture at reduced strength - NOT the crystal grain; the
// developed print's grain is the Poisson draw's, and no
// pointwise preview can reproduce its pattern.
kernel void previewPrint(texture2d<float, access::read>  density [[texture(0)]],
                         texture2d<float, access::write> dst     [[texture(1)]],
                         constant PreviewUniforms &u             [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;

    float3 d = density.read(gid).rgb;
    float3 dMin = float3(u.hdA0.w, u.hdA1.w, u.hdA2.w);
    float3 eff = max(d - dMin, float3(0.0f));

    if (u.grain.x > 0.001f) {
        float3 dMax = float3(u.hdB0.x, u.hdB1.x, u.hdB2.x);
        float3 gam  = float3(u.hdA0.x, u.hdA1.x, u.hdA2.x);
        float3 n    = float3(u.hdB0.y, u.hdB1.y, u.hdB2.y);
        bool mono = u.misc.y > 0.5f;
        for (int layer = 0; layer < 3; layer++) {
            float span = max(dMax[layer] - dMin[layer], 1e-4f);
            float t = pow(clamp(eff[layer] / span, 0.0f, 1.0f),
                          1.0f / max(gam[layer], 0.01f));
            float sigma = u.grain.x * 0.12f
                        * sqrt(150.0f / max(n[layer], 1.0f))
                        * (0.35f + 0.65f * t) * (span / 2.2f);
            // Monochrome prints carry ONE silver image: the same
            // draw in every channel, or the grain would go colour.
            uint seedLayer = mono ? 1u : uint(layer);
            uint rng = pixelSeed(gid.x, gid.y, seedLayer, u.frame.x);
            eff[layer] = max(eff[layer] + randGaussian(rng) * sigma, 0.0f);
        }
    }

    float toe = u.print2.z;
    if (toe > 1e-4f) {
        eff = eff * eff / (eff + float3(toe));
    }
    float contrast = u.print.w;

    float3 effForChannel;
    if (u.misc.y > 0.5f) {
        effForChannel = float3(eff.g);
    } else {
        effForChannel = float3(eff.b, eff.g, eff.r);  // cyan -> red, magenta -> green, yellow -> blue
    }

    float3 pe = pow(10.0f, -effForChannel * contrast) * u.print.rgb;
    float3 logPe = log10(max(pe, float3(1e-6f)));
    float3 sCurve = 0.5f + 0.5f * tanh(u.paper.w * (logPe - u.paper.z));
    float3 paperDensity = u.paper.x + (u.paper.y - u.paper.x) * sCurve;
    float3 rgb = pow(10.0f, -paperDensity);
    rgb = u.print2.y + (1.0f - u.print2.y) * rgb;
    rgb = pow(max(rgb, float3(0.0f)), float3(u.print2.x));
    dst.write(float4(rgb, 1.0f), gid);
}

// Statistics pass for the preview solver: point-sample the raw
// feed on the statistics grid (the CPU solver reads these two
// small textures back), writing the linearized scene and the
// pointwise density (halation sampled from the current blurred
// map) side by side. Grid sampling mirrors the engine's CPU
// samplers - no filtering, the distribution is the point.
kernel void previewStats(texture2d<float, access::sample> src        [[texture(0)]],
                         texture2d<float, access::sample> hal        [[texture(1)]],
                         texture2d<float, access::write>  densityOut [[texture(2)]],
                         texture2d<float, access::write>  linearOut  [[texture(3)]],
                         constant PreviewUniforms &u                 [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= densityOut.get_width() || gid.y >= densityOut.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge,
                        filter::nearest);
    float2 uv = (float2(gid) + 0.5f)
              / float2(densityOut.get_width(), densityOut.get_height());
    float3 scene = decodeSRGB(src.sample(s, uv).rgb);
    linearOut.write(float4(scene, 1.0f), gid);
    float halSample = hal.sample(s, uv).r;
    densityOut.write(float4(previewDensity(scene, halSample, u), 1.0f), gid);
}

// Present the print texture in the drawable with the same
// centred aspect-fill crop the raw preview layer applies
// (resizeAspectFill), so the preview's framing matches the
// viewfinder it replaces.
kernel void previewDisplay(texture2d<float, access::sample> src [[texture(0)]],
                           texture2d<float, access::write>  dst [[texture(1)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge,
                        filter::linear);
    float2 dstSize = float2(dst.get_width(), dst.get_height());
    float2 srcSize = float2(src.get_width(), src.get_height());
    float scale = max(dstSize.x / srcSize.x, dstSize.y / srcSize.y);
    float2 visible = dstSize / scale;             // src pixels shown
    float2 origin = (srcSize - visible) * 0.5f;   // centred crop
    float2 uv = (origin + (float2(gid) + 0.5f) / scale) / srcSize;
    dst.write(src.sample(s, uv), gid);
}

// MARK: - HDR gain map
//
// printGainMap  Per-pixel EDR gain for the developed print,
// computed from the same density tiles printThrough consumed, in
// the same pass layout (read at +tile.z halo, write at +tile.y).
// The caller encodes this gain over the SDR print as an ISO HDR
// gain map HEIC; the SDR print itself is bit-identical whether
// or not this pass runs.
//
// The gain is anchored to RATIOS of negative exposure energy,
// never to post-print absolutes: the auto-printer keys the
// frame's median density to the stock's print key and the paper
// shoulder rolls the highlights off, so a bright print can sit
// entirely below SDR white (shot D477CA11: print max luminance
// 0.908) while its glare still carries several times the keyed
// exposure. Anchoring to the print's own values would find
// nothing to extend on exactly the shots that need it.
//
//   effLum = luminance of the per-channel eff (toe applied, dye
//            layers mapped to print channels - the same values
//            printThrough feeds the paper curve)
//   r      = 10 ^ ((effLum - hdr.x) * print contrast), where
//            hdr.x is the toe-applied eff at the frame's
//            luminance-eff median (CPU, from the same density
//            statistics the auto-printer solved from)
//   rEff   = r * (1 + hdr2.x * halation), the halation map
//            sampled at global frame coords (quarter resolution,
//            mapped as exposeActivate maps it)
//   gain   = 1 while rEff <= hdr.y (the ratio floor); above it,
//            min(hdr.w, (rEff / hdr.y) ^ hdr.z)
//
// Offline calibration (replay-work/hdr_pass.py: 8 archived
// scenes + D477CA11 exact from its recorded histograms): floor
// 2.6, slope 1.6, halation boost 2.0, cap 4.0 puts D477's glare
// core at extended ~2.9 with 0.6% of pixels above 1.0, and the
// archived bright-window scenes at 3-15% above 1.0 peaking at
// the paper reflectance ceiling x cap (~3.56).
kernel void printGainMap(texture2d<float, access::read>  density [[texture(0)]],
                         texture2d<float, access::write> gainOut [[texture(1)]],
                         texture2d<float, access::read>  hal     [[texture(2)]],
                         constant FilmUniforms &u                [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= density.get_width()) return;
    uint dy = gid.y + uint(u.tile.z);
    if (dy >= density.get_height()) return;

    float3 d = density.read(uint2(gid.x, dy)).rgb;
    float3 dMin = float3(u.hdA0.w, u.hdA1.w, u.hdA2.w);
    float3 eff = max(d - dMin, float3(0.0f));
    float toe = u.print2.z;
    if (toe > 1e-4f) {
        eff = eff * eff / (eff + float3(toe));
    }
    float3 effForChannel;
    if (u.misc.y > 0.5f) {
        effForChannel = float3(eff.g);
    } else {
        effForChannel = float3(eff.b, eff.g, eff.r);
    }
    float effLum = dot(effForChannel, float3(0.2126f, 0.7152f, 0.0722f));
    float r = pow(10.0f, (effLum - u.hdr.x) * u.print.w);

    float2 hn = float2((float(gid.x) + 0.5f) / max(u.hdr2.y, 1.0f),
                       (float(gid.y + uint(u.tile.y)) + 0.5f)
                           / max(u.hdr2.z, 1.0f));
    uint2 hc = uint2(min(uint(hn.x * float(hal.get_width())),
                         hal.get_width() - 1),
                     min(uint(hn.y * float(hal.get_height())),
                         hal.get_height() - 1));
    float h = hal.read(hc).r;

    float rEff = r * (1.0f + u.hdr2.x * h);
    float gain = 1.0f;
    if (rEff > u.hdr.y) {
        gain = min(u.hdr.w, pow(rEff / u.hdr.y, u.hdr.z));
    }
    gainOut.write(float4(gain, gain, gain, 1.0f),
                  uint2(gid.x, gid.y + uint(u.tile.y)));
}
