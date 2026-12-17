#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Signed Distance Function for a Rounded Box
float sdRoundedBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// Simple Pseudo-Random Noise
float hash12(float2 p) {
    float3 p3  = fract(float3(p.xyx) * .1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

[[ stitchable ]] half4 refractiveGlass(
    float2 position,
    SwiftUI::Layer layer,
    float2 glassSize,      // The logical size of the glass object (width, height)
    float2 containerSize,  // The total size of the drawing context (width+pad, height+pad)
    float cornerRadius,
    float zoom,
    float distortion,
    float bevelSize,
    float aberration,
    float rimSize,
    float rimStrength,
    float specularStrength,
    float lightAngle,
    float lightIntensity,
    float blurStrength,
    float sparkleStrength,
    float noiseStrength,
    half4 tintColor,
    float tintIntensity,
    float2 inertia,
    float warpStrength,
    float time,
    float rippleStrength,
    float rippleFrequency,
    float rippleSpeed,
    float2 rippleOrigin, // Offset from center where ripples start
    float enablePhysicsVal,  // 0.0 or 1.0
    float enableRipplesVal,  // 0.0 or 1.0
    float hdrBoost           // EDR peak multiplier (0 = SDR only, 2+ = bright HDR highlights)
) {
    bool enablePhysics = enablePhysicsVal > 0.5;
    bool enableRipples = enableRipplesVal > 0.5;

    // 1. Center Calculation
    float2 center = containerSize / 2.0;
    float2 p = position - center;
    float2 halfSize = glassSize / 2.0;
    
    // --- SAFETY MASK ---
    float maxDim = max(glassSize.x, glassSize.y);
    if (length(p) > maxDim * 1.25) {
        return half4(0.0);
    }
    
    // 2. Jelly / Fluid Physics Deformation
    float2 normalizedP = p / halfSize;
    float distFromCenter = length(normalizedP);
    
    float2 lagDeformation = float2(0.0);
    float2 shearDeformation = float2(0.0);
    
    if (enablePhysics) {
        // A. Lag Deformation
        lagDeformation = inertia * warpStrength * distFromCenter;
        
        // B. Shear / Wobble
        shearDeformation = float2(
            inertia.x * normalizedP.y * 0.4,
            inertia.y * normalizedP.x * 0.4
        ) * warpStrength;
    }
    
    // Apply Warp
    float2 warpP = p + lagDeformation - shearDeformation;
    
    if (enablePhysics) {
        // C. Elastic Pinch
        float pinchStrength = 0.003 * warpStrength;
        warpP *= float2(
            1.0 + abs(inertia.y) * pinchStrength,
            1.0 + abs(inertia.x) * pinchStrength
        );
    }
    
    // Clamp radius
    float r = min(cornerRadius, min(halfSize.x, halfSize.y));
    
    // SDF Logic
    float d = sdRoundedBox(warpP, halfSize, r);
    
    // Masking
    if (d > 0.0) {
        return half4(0.0);
    }
    
    // --- Normals ---
    float eps = 1.0;
    float dx = sdRoundedBox(warpP + float2(eps, 0), halfSize, r) - sdRoundedBox(warpP - float2(eps, 0), halfSize, r);
    float dy = sdRoundedBox(warpP + float2(0, eps), halfSize, r) - sdRoundedBox(warpP - float2(0, eps), halfSize, r);
    float2 normal = normalize(float2(dx, dy));
    
    // --- Ripple Logic ---
    float2 rippleRefraction = float2(0.0);
    float waveSlope = 0.0;
    float2 pDir = float2(0.0); // Needed later for ripple specular if re-added
    
    if (enableRipples) {
        // Calculate radial distance from the touch point (rippleOrigin)
        // p is relative to center, rippleOrigin is relative to center.
        float2 pRipple = p - rippleOrigin;
        float dist = length(pRipple);
        pDir = dist > 0.001 ? pRipple / dist : float2(0.0);
        
        // Wave function
        float wavePhase = dist * rippleFrequency - time * rippleSpeed;
        waveSlope = cos(wavePhase); // Derivative gives us the "tilt" of the wave
        
        // 1. Ripple Refraction (Displacement)
        // We displace pixels radially based on the wave slope.
        // Multiplier 15.0 makes the effect visible
        rippleRefraction = pDir * waveSlope * rippleStrength * 15.0;
    }
    
    float distToEdge = abs(d);
    
    // Bevel Logic
    float validBevelWidth = min(min(halfSize.x, halfSize.y), bevelSize);
    float bevelFactor = smoothstep(validBevelWidth, 0.0, distToEdge);
    
    // Displacement
    float2 centerDisp = -p * zoom * (1.0 - bevelFactor);
    
    // Thicker Glass Simulation:
    // Create a non-linear curve for the edge refraction to simulate the high IOR at grazing angles.
    // Adding a power curve causes the displacement to ramp up sharply at the edge,
    // creating a "flip" or warp where the background inverts.
    float edgeCurve = bevelFactor + pow(bevelFactor, 4.0) * 3.0; 
    float2 edgeDisp = normal * distortion * edgeCurve;
    
    float2 inertiaDisp = float2(0.0);
    
    if (enablePhysics) {
        inertiaDisp = -inertia * warpStrength * 0.5;
    }
    
    // Combine ALL displacements
    float2 displacement = centerDisp + edgeDisp + inertiaDisp + rippleRefraction;
    
    // Speckle Noise (Grain)
    float speckleN = hash12(position * 0.5);
    float2 speckleOffset = (float2(speckleN) - 0.5) * 2.0;
    displacement += speckleOffset * noiseStrength * 5.0;
    
    // --- Spectral Chromatic Aberration & Blur ---
    
    float aberrationMulti = 3.0 * bevelFactor + 1.0; 
    
    // Determine sample count.
    int count = 1;
    if (blurStrength > 0.0 || aberration > 0.0) {
        count = 15;
    }
    
    float3 accumColor = float3(0.0);
    float3 accumWeight = float3(0.0);
    float accumAlpha = 0.0;
    
    float blurRadius = blurStrength * 5.0;
    
    for (int i = 0; i < count; i++) {
        // Normalized progress from 0.0 to 1.0
        float progress = float(i) / float(max(1, count - 1));
        
        // Map progress to spectral range t: [-1, 1]
        // t = -1.0 (Red side), t = 0.0 (Green center), t = 1.0 (Blue side)
        float t = mix(-1.0, 1.0, progress);
        
        // Calculate Spectral Weights (Triangle distribution)
        float w_r = smoothstep(1.0, 0.0, abs(t - (-1.0))); // Peak at -1
        float w_g = smoothstep(1.0, 0.0, abs(t - 0.0));    // Peak at 0
        float w_b = smoothstep(1.0, 0.0, abs(t - 1.0));    // Peak at 1
        
        float3 spectralWeight = float3(w_r, w_g, w_b);
        
        // Calculate Displaced Position for this wavelength
        float2 spectralDisp = displacement * (1.0 + aberration * aberrationMulti * t);
        
        // Calculate Blur Offset (Bokeh)
        float2 blurOffset = float2(0.0);
        if (blurStrength > 0.0 && count > 1) {
            float theta = 2.39996 * float(i);
            float rRel = sqrt(float(i)) / sqrt(float(count - 1));
            blurOffset = float2(cos(theta), sin(theta)) * rRel * blurRadius;
        }
        
        // Sample texture (with Alpha)
        float2 samplePos = position + spectralDisp + blurOffset;
        half4 sample = layer.sample(samplePos);
        
        // Accumulate weighted by spectral channel
        accumColor += float3(sample.rgb) * spectralWeight;
        accumWeight += spectralWeight;
        
        // Accumulate Alpha (average it)
        accumAlpha += float(sample.a);
    }
    
    // Normalize color
    accumWeight = max(accumWeight, float3(0.001)); // Prevent div by zero
    half3 finalColor = half3(accumColor / accumWeight);
    
    // Normalize Alpha
    float finalAlpha = accumAlpha / float(count);
    
    // Tinting
    half3 transmission = mix(half3(1.0), tintColor.rgb, tintIntensity);
    finalColor *= transmission;
    
    // Lighting
    float rad = lightAngle * 3.14159265 / 180.0;
    float2 lightDir = float2(cos(rad), sin(rad));
    
    // Calculate light interaction with the edge normal
    float diffuse = dot(normal, lightDir);
    
    // Main Rim/Bevel Light
    float rimMask = smoothstep(rimSize, 0.0, distToEdge);
    float rimDirectional = smoothstep(-0.2, 0.8, diffuse);
    float rim = rimMask * rimDirectional;
    
    // 1. Entry Light (Reflection side)
    float entrySpecular = smoothstep(0.5, 0.8, diffuse);
    
    // 2. Exit Light (Transmission side - opposite edge)
    float exitSpecular = smoothstep(0.5, 0.8, -diffuse);
    
    // Combine them
    float specular = (entrySpecular + exitSpecular) * bevelFactor;
    
    float sparkleRandom = hash12(position * 0.7 + 13.0);
    float sparkle = smoothstep(0.995, 1.0, sparkleRandom) * sparkleStrength * 2.0;
    
    // Combine Light
    float totalLight = rim * rimStrength + specular * specularStrength * lightIntensity + sparkle;

    // EDR peak boost — push specular/rim highlights beyond SDR white (1.0)
    // into Extended Dynamic Range for genuine glow on OLED screens
    float lightPeak = max(totalLight - 0.3, 0.0);
    totalLight += lightPeak * lightPeak * hdrBoost * 6.0;

    // Final Alpha Composition
    // Ensure that even if background is transparent, the lights (rim/specular) are visible.
    // We increase alpha by the light intensity, clamped to 1.0.
    float outAlpha = clamp(finalAlpha + totalLight, 0.0, 1.0);

    // Return with calculated alpha to allow transparency
    return half4(finalColor + half3(totalLight), outAlpha);
}
