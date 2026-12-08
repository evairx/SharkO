struct Quad {
    float4 rect;
    float4 prect;
    float4 size;
    float4 radii;
    float4 fill;
    float4 border;
    float4 xform;
    float4 extra;
};

StructuredBuffer<Quad> quads : register(t0);
Texture2D<float> glyphAtlas : register(t1);
Texture2D<float4> imageTexture : register(t2);
SamplerState imageSampler : register(s0);

cbuffer Frame : register(b0) {
    float2 viewport;
    uint baseQuad;
    uint padding;
};

struct VertexOutput {
    float4 position : SV_POSITION;
    float2 local : TEXCOORD0;
    nointerpolation float4 size : TEXCOORD1;
    nointerpolation float4 radii : TEXCOORD2;
    nointerpolation float4 fill : TEXCOORD3;
    nointerpolation float4 border : TEXCOORD4;
    nointerpolation uint mode : TEXCOORD5;
    nointerpolation float4 xform : TEXCOORD6;
    nointerpolation float4 extra : TEXCOORD7;
};

VertexOutput vsMain(uint vertexId : SV_VertexID, uint instanceId : SV_InstanceID) {
    const float2 corners[6] = {
        float2(0, 0), float2(1, 0), float2(0, 1),
        float2(0, 1), float2(1, 0), float2(1, 1)
    };
    Quad q = quads[baseQuad + instanceId];
    float2 corner = corners[vertexId];
    float2 xy = lerp(q.rect.xy, q.rect.zw, corner);
    float2 pixel = lerp(q.prect.xy, q.prect.zw, corner);

    VertexOutput o;
    o.position = float4(xy.x / viewport.x * 2 - 1, 1 - xy.y / viewport.y * 2, 0, 1);
    o.local = pixel;
    o.size = q.size;
    o.radii = q.radii;
    o.fill = q.fill;
    o.border = q.border;
    o.mode = (uint)q.size.w;
    o.xform = q.xform;
    o.extra = q.extra;
    return o;
}

float roundedDistance(float2 p, float2 halfSize, float4 radii) {
    float radius;
    if (p.y < 0) {
        radius = p.x < 0 ? radii.x : radii.y;
    } else {
        radius = p.x < 0 ? radii.w : radii.z;
    }
    float2 q = abs(p) - halfSize + radius;
    return length(max(q, 0)) + min(max(q.x, q.y), 0) - radius;
}

// Rotates a local offset by the quad's xform (cos, sin).
float2 rotLocal(float2 p, float4 xform) {
    return float2(xform.x * p.x + xform.y * p.y, -xform.y * p.x + xform.x * p.y);
}

// Fast erf approximation (max error < 1.5e-4) for analytical Gaussian box shadows.
float2 erfApprox(float2 x) {
    float2 s = sign(x);
    float2 a = abs(x);
    float2 t = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    t *= t;
    return s - s / (t * t);
}

float roundedBoxShadowX(float x, float y, float sigma, float corner, float2 halfSize) {
    float delta = min(halfSize.y - corner - abs(y), 0.0);
    float curved = halfSize.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
    float2 integral = 0.5 + 0.5 * erfApprox((x + float2(-curved, curved)) * (0.70710678 / sigma));
    return integral.y - integral.x;
}

float roundedBoxShadow(float2 p, float2 halfSize, float sigma, float corner) {
    float c = min(corner, min(halfSize.x, halfSize.y));
    float low = p.y - halfSize.y;
    float high = p.y + halfSize.y;
    float start = clamp(-3.0 * sigma, low, high);
    float end = clamp(3.0 * sigma, low, high);
    float span = end - start;
    if (span <= 0.0) return 0.0;
    float step = span / 8.0;
    float y = start + step * 0.5;
    float val = 0.0;
    [unroll]
    for (int k = 0; k < 8; k++) {
        float g = exp(-(y * y) / (2.0 * sigma * sigma)) / (2.50662827 * sigma);
        val += roundedBoxShadowX(p.x, p.y - y, sigma, c, halfSize) * g * step;
        y += step;
    }
    return saturate(val);
}

// Shared underwater palette & silky stylized caustic network used by BOTH the
// ocean water shader (mode 11) and 3D sharks (psMesh) for cohesive integration.
float3 oceanDepthColor(float y) {
    float3 topCol = float3(0.056, 0.335, 0.525);
    float3 midCol = float3(0.022, 0.155, 0.285);
    float3 botCol = float3(0.008, 0.054, 0.120);
    return y < 0.44
        ? lerp(topCol, midCol, smoothstep(0.0, 0.44, y))
        : lerp(midCol, botCol, smoothstep(0.44, 1.0, y));
}

float waterCaustic(float2 p, float t) {
    float2 a = p * 2.1 + float2(t * 0.24, -t * 0.16);
    float2 b = p * 2.8 + float2(-t * 0.19, t * 0.21);
    float w1 = sin(a.x + sin(a.y * 1.25 + t * 0.72)) * cos(a.y + cos(a.x * 1.15 - t * 0.58));
    float w2 = sin(b.x * 1.15 - cos(b.y + t * 0.85)) * cos(b.y * 0.95 + sin(b.x - t * 0.52));
    float ridge = 1.0 - abs(w1 + w2) * 0.52;
    return pow(saturate(ridge), 3.6);
}

float4 psMain(VertexOutput i) : SV_TARGET {
    if (i.mode == 1) {
        float coverage = glyphAtlas.Load(int3((int2)i.local, 0));
        return i.fill * coverage;
    }

    if (i.mode == 2) {
        float4 color = imageTexture.Sample(imageSampler, i.local);
        float2 p = (i.local - 0.5) * i.size.xy * 2;
        float distance = roundedDistance(p, i.size.xy, i.radii);
        return color * saturate(0.5 - distance);
    }

    if (i.mode == 9) {
        float2 p = rotLocal(i.local, i.xform);
        float2 uv = (p / max(i.size.xy * 2.0, 1.0)) + 0.5;
        float4 color = imageTexture.Sample(imageSampler, uv);
        float2 q = abs(p) - i.size.xy;
        float alpha = saturate(0.5 - (min(max(q.x, q.y), 0.0) + length(max(q, 0.0))));
        return color * alpha * i.fill.a;
    }

    if (i.mode == 6) {
        float2 p = i.local;
        float t = dot(p, i.extra.xy) / max(i.extra.z, 0.0001) * 0.5 + 0.5;
        t = saturate(t);
        float distance = roundedDistance(p, i.size.xy, i.radii);
        float alpha = saturate(0.5 - distance);
        return lerp(i.fill, i.border, t) * alpha;
    }

    if (i.mode == 7) {
        float2 p = i.local;
        float2 d = p - i.extra.xy;
        float2 l = float2(i.xform.x * d.x + i.xform.y * d.y, -i.xform.y * d.x + i.xform.x * d.y);
        float ry = i.extra.w > 0 ? i.extra.w : i.extra.z;
        float t = saturate(length(float2(l.x / max(i.extra.z, 0.0001), l.y / max(ry, 0.0001))));
        float distance = roundedDistance(p, i.size.xy, i.radii);
        float alpha = saturate(0.5 - distance);
        return lerp(i.fill, i.border, t) * alpha;
    }

    if (i.mode == 8) {
        float2 p = i.local - i.extra.xy;
        float distance = abs(length(p) - i.extra.z) - i.size.z * 0.5;
        float alpha = saturate(0.5 - distance);
        return i.fill * alpha;
    }

    if (i.mode == 10) {
        float2 p = i.local;
        float2 l = float2(i.xform.x * p.x + i.xform.y * p.y, -i.xform.y * p.x + i.xform.x * p.y);
        float rx = max(i.extra.z, 0.0001);
        float ry = max(i.extra.w, 0.0001);
        float2 n = float2(l.x / rx, l.y / ry);
        float d = length(n);
        if (d < 0.001) return i.fill;
        float2 g = float2(l.x / (rx * rx), l.y / (ry * ry));
        float distPx = (d - 1.0) * d / max(length(g), 1e-6);
        float alpha = saturate(0.5 - distPx);
        return i.fill * alpha;
    }

    if (i.mode == 11) {
        // Stylized-real DX11 underwater ocean shader: pelagic depth gradient,
        // animated Snell's-window surface underside, volumetric god-rays,
        // caustics, and true 2D wave-equation optical refraction.
        float2 uv = saturate(i.local / max(i.size.xy * 2.0, 1.0) + 0.5);
        float aspect = i.size.x / max(i.size.y, 1.0);
        float t = i.extra.x;
        float hasWave = i.extra.y;

        float2 slope = float2(0.0, 0.0);
        float waveH = 0.0;
        if (hasWave > 0.5) {
            float4 wTex = imageTexture.Sample(imageSampler, uv);
            // Byte 128 encodes exact zero slope/height in BGRA8_UNORM.
            slope = (wTex.rg - (128.0 / 255.0)) * 2.0;
            waveH = (wTex.b - (128.0 / 255.0)) * 2.0;
        }

        // Gentle, silky refraction that softly bends rays & caustics behind the sharks.
        float2 wuv = saturate(uv + slope * float2(0.016, 0.022));
        float sx = wuv.x * aspect;

        // 1. Base pelagic depth gradient + sunlit overhead Snell's-window dome.
        float3 col = oceanDepthColor(wuv.y);
        float sunDome = exp(-pow((wuv.x - 0.5) * 1.30, 2.0) - wuv.y * 2.75);
        col += float3(0.095, 0.34, 0.48) * sunDome;

        // 2. Animated refracted ocean surface underside along the top edge.
        float surfY = 0.028
            + 0.011 * sin(sx * 3.4 + t * 1.15)
            + 0.006 * sin(sx * 7.2 - t * 1.65)
            + 0.003 * cos(sx * 13.5 + t * 2.25);
        float distSurf = wuv.y - surfY;
        float aboveSurf = smoothstep(0.028, -0.018, distSurf);
        float crestLine = exp(-abs(distSurf) * 38.0);
        float surfCaustic = waterCaustic(float2(sx * 1.9, wuv.y * 8.5 + t * 0.12), t * 1.05);
        float surfFade = exp(-max(distSurf, 0.0) * 11.5);
        col += float3(0.24, 0.66, 0.84) * aboveSurf * 0.52;
        col += float3(0.52, 0.90, 1.00) * crestLine * (0.28 + 0.24 * surfCaustic);
        col += float3(0.28, 0.78, 0.95) * surfCaustic * surfFade * 0.22;

        // 3. Volumetric diagonal god-rays drifting in sync with surface waves.
        float rx = (wuv.x - 0.5) * aspect - wuv.y * 0.26;
        float r1 = sin(rx * 4.6 + t * 0.32) * 0.5 + 0.5;
        float r2 = sin(rx * 8.5 - t * 0.23 + 1.6) * 0.5 + 0.5;
        float r3 = sin(rx * 14.8 + t * 0.46 + 3.2) * 0.5 + 0.5;
        float rays = pow(r1 * 0.52 + r2 * 0.32 + r3 * 0.16, 2.35);
        float rayDepth = smoothstep(0.0, 0.06, wuv.y) * exp(-wuv.y * 1.80);
        float centerCalm = 0.74 + 0.26 * smoothstep(0.05, 0.46, abs(wuv.x - 0.5));
        col += float3(0.26, 0.76, 0.96) * rays * rayDepth * centerCalm * 0.26;

        // 4. Ambient underwater caustic shimmer + whisper-soft stylized mouse ripples.
        float midCaustic = waterCaustic(float2(sx * 1.05 - wuv.y * 0.22, wuv.y * 1.85), t * 0.78);
        col += float3(0.18, 0.62, 0.84) * midCaustic * exp(-uv.y * 2.15) * 0.10;

        if (hasWave > 0.5) {
            float slopeMag = length(slope);
            if (slopeMag > 0.004) {
                float3 Nw = normalize(float3(-slope.x * 0.85, -slope.y * 0.85, 1.0));
                float3 Lsun = normalize(float3(0.26, -0.74, 0.62));
                float litDelta = dot(Nw, Lsun) - Lsun.z;
                // Stylized, velvety aqua glow on sunlit slopes — no harsh chrome or dark shadows.
                float softGlow = smoothstep(0.008, 0.14, slopeMag);
                col += float3(0.09, 0.34, 0.50) * max(litDelta, 0.0) * 0.55;
                col *= 1.0 + max(min(litDelta, 0.0), -0.35) * 0.12;
                col += float3(0.08, 0.30, 0.44) * (0.28 + 0.72 * midCaustic) * softGlow * 0.22;
                float crestFocus = pow(saturate(waveH * 1.15), 1.6);
                col += float3(0.10, 0.36, 0.52) * crestFocus * 0.18;
            }
        }

        // 5. Deep abyss vignette & soft seafloor mist so kelp blends organically.
        float edgeVignette = 1.0 - 0.22 * pow(length((uv - float2(0.5, 0.42)) * float2(1.15, 1.0)), 2.0);
        col *= saturate(edgeVignette);
        return float4(saturate(col), 1.0);
    }

    if (i.mode == 12) {
        // Refined, understated DX11 underwater transition shader:
        // stays completely out of the way so the giant 3D whale shark's own body
        // drives the wipe, adding only soft oceanic depth & silky edge blending.
        float2 uv = saturate(i.local / max(i.size.xy * 2.0, 1.0) + 0.5);
        float aspect = i.size.x / max(i.size.y, 1.0);
        float u = saturate(i.size.z);
        float t = i.extra.x;
        float2 sharkUv = i.extra.yz;
        float kind = i.extra.w;

        float sx = uv.x * aspect;
        float caust = waterCaustic(float2(sx * 1.15 - t * 0.25, uv.y * 1.75), t * 0.85);
        float dyShark = uv.y - sharkUv.y;
        float softCurve = 0.08 * exp(-dyShark * dyShark * 4.0) + 0.024 * sin(uv.y * 4.2 - t * 1.6);

        if (kind < 0.5) {
            // Kind 0 (behind 3D whale shark): velvety deep-ocean wipe tucked tightly
            // behind the whale's giant torso (no bright neon rings or harsh lines).
            float curtain = 0.0;
            if (u >= 0.46 && u < 0.58) {
                float p = smoothstep(0.46, 0.57, u);
                float frontX = lerp(-0.20, 1.25, p) + softCurve;
                curtain = smoothstep(-0.18, 0.18, frontX - uv.x);
            } else if (u >= 0.58 && u <= 0.65) {
                curtain = 1.0;
            } else if (u > 0.65 && u < 0.86) {
                float p = smoothstep(0.65, 0.85, u);
                float trailX = lerp(-0.20, 1.25, p) - softCurve * 0.65;
                curtain = smoothstep(-0.18, 0.18, uv.x - trailX);
            }

            if (curtain < 0.002) return float4(0.0, 0.0, 0.0, 0.0);

            float3 deepTop = float3(0.020, 0.095, 0.172);
            float3 deepBot = float3(0.012, 0.062, 0.122);
            float3 col = lerp(deepTop, deepBot, smoothstep(0.0, 1.0, uv.y));
            // Whisper-soft ambient underwater caustics inside the veil (never loud).
            col += float3(0.04, 0.18, 0.28) * caust * exp(-uv.y * 1.35) * 0.22;
            return float4(col * curtain, curtain);
        }

        // Kind 1 (in front of 3D whale shark): ultra-subtle cinematic deep-water
        // edge vignette & faint depth mist as the giant passes right across the lens.
        float env = smoothstep(0.28, 0.54, u) * (1.0 - smoothstep(0.66, 0.88, u));
        if (env < 0.002) return float4(0.0, 0.0, 0.0, 0.0);

        float edgeVig = pow(saturate(length((uv - 0.5) * float2(1.15, 1.02))), 2.4);
        float vigA = saturate(edgeVig * env * 0.22);
        float mistA = saturate((0.025 + 0.035 * caust) * env);
        float3 vigCol = float3(0.008, 0.042, 0.092);
        float3 mistCol = float3(0.09, 0.34, 0.50);

        float3 premulRgb = mistCol * mistA + vigCol * (vigA * (1.0 - mistA));
        float finalA = saturate(mistA + vigA * (1.0 - mistA));
        return float4(premulRgb, finalA);
    }

    if (i.mode == 13) {
        // Real frosted-glass card: live GPU backdrop blur + subtle edge lens
        // refraction + luminous ocean glass sheen + directional specular rim.
        float dist = roundedDistance(i.local, i.size.xy, i.radii);
        float outerCov = saturate(0.5 - dist);
        if (outerCov <= 0.0) return float4(0, 0, 0, 0);
        float innerCov = saturate(0.5 - (dist + i.size.z));

        float2 halfSz = max(i.size.xy, float2(1.0, 1.0));
        float2 uv01 = saturate(i.local / (halfSz * 2.0) + 0.5);
        float2 invVp = 1.0 / max(viewport, float2(1.0, 1.0));
        float2 baseUv = i.position.xy * invVp;

        // Subtle optical bevel refraction near the rounded perimeter.
        float edgeBend = smoothstep(-16.0, 0.0, dist);
        float2 dirN = i.local * rsqrt(max(dot(i.local, i.local), 1.0));
        float2 refrUv = clamp(baseUv + dirN * (edgeBend * 2.6) * invVp, invVp * 0.5, 1.0 - invVp * 0.5);

        // 17-tap 2-ring Gaussian disk blur of the live rendered backdrop.
        float rPx = max(i.extra.x, 1.0);
        float specAmt = i.extra.y;
        float3 bgBlur = imageTexture.Sample(imageSampler, refrUv).rgb * 0.16;

        const float2 ring1[6] = {
            float2( 1.000,  0.000), float2( 0.500,  0.866), float2(-0.500,  0.866),
            float2(-1.000,  0.000), float2(-0.500, -0.866), float2( 0.500, -0.866)
        };
        const float2 ring2[10] = {
            float2( 0.951,  0.309), float2( 0.588,  0.809), float2( 0.000,  1.000),
            float2(-0.588,  0.809), float2(-0.951,  0.309), float2(-0.951, -0.309),
            float2(-0.588, -0.809), float2( 0.000, -1.000), float2( 0.588, -0.809),
            float2( 0.951, -0.309)
        };
        [unroll]
        for (int k1 = 0; k1 < 6; k1++) {
            float2 suv = clamp(refrUv + ring1[k1] * (rPx * 0.48) * invVp, invVp * 0.5, 1.0 - invVp * 0.5);
            bgBlur += imageTexture.Sample(imageSampler, suv).rgb * 0.08;
        }
        [unroll]
        for (int k2 = 0; k2 < 10; k2++) {
            float2 suv = clamp(refrUv + ring2[k2] * rPx * invVp, invVp * 0.5, 1.0 - invVp * 0.5);
            bgBlur += imageTexture.Sample(imageSampler, suv).rgb * 0.036;
        }

        // Un-premultiply fill tint and build layered oceanic glass body.
        float fillA = saturate(i.fill.a);
        float3 fillTint = fillA > 0.001 ? (i.fill.rgb / fillA) : float3(0.03, 0.12, 0.22);

        // Luminous skylight sheen near the top + soft diagonal glass sweep.
        float topSheen = pow(saturate(1.0 - uv01.y * 1.45), 1.55);
        float diagSweep = exp(-pow((uv01.x * 0.68 + uv01.y * 0.92 - 0.34) * 2.6, 2.0));
        float botDepth = smoothstep(0.45, 1.0, uv01.y);
        float3 glassBody = lerp(bgBlur, fillTint, fillA);
        glassBody += float3(0.055, 0.145, 0.235) * (topSheen * 0.42 * specAmt);
        glassBody += float3(0.045, 0.125, 0.205) * (diagSweep * 0.34 * specAmt);
        glassBody *= (1.0 - botDepth * 0.14);

        // Soft inner top & bottom glass bevel glow (thick frosted crystal feel).
        float innerDist = max(0.0, -dist);
        float topInnerBevel = exp(-innerDist / 8.0) * smoothstep(0.42, 0.0, uv01.y) * (0.70 + 0.30 * exp(-pow((uv01.x - 0.35) * 2.1, 2.0)));
        float botInnerBevel = exp(-innerDist / 5.5) * smoothstep(0.66, 1.0, uv01.y);
        glassBody += float3(0.24, 0.56, 0.84) * (topInnerBevel * 0.22 * specAmt);
        glassBody += float3(0.14, 0.42, 0.70) * (botInnerBevel * 0.14 * specAmt);

        // Directional specular glass rim along the crisp outer stroke.
        float bordA = saturate(i.border.a);
        float3 bordRgb = bordA > 0.001 ? (i.border.rgb / bordA) : float3(0.32, 0.62, 0.86);
        float topRim = pow(saturate(1.0 - uv01.y * 1.85), 1.35) * (0.68 + 0.32 * exp(-pow((uv01.x - 0.38) * 2.0, 2.0)));
        float botRim = pow(saturate(uv01.y * 1.85 - 0.85), 1.55);
        float3 rimColor = lerp(bordRgb, float3(0.62, 0.88, 1.00), saturate(topRim * 0.85 * specAmt));
        rimColor = lerp(rimColor, float3(0.34, 0.68, 0.94), saturate(botRim * 0.45 * specAmt));
        float rimAlpha = saturate(bordA * (0.72 + 0.52 * topRim * specAmt + 0.24 * botRim * specAmt));

        float borderMask = saturate(outerCov - innerCov);
        float3 finalRgb = lerp(glassBody, lerp(glassBody, rimColor, rimAlpha), borderMask / max(outerCov, 0.0001));
        return float4(finalRgb * outerCov, outerCov);
    }

    if (i.mode == 14) {
        // Analytical 2D Gaussian rounded-box shadow (single quad, zero banding).
        float sigma = max(i.extra.x, 0.5);
        float corner = i.local.y < 0
            ? (i.local.x < 0 ? i.radii.x : i.radii.y)
            : (i.local.x < 0 ? i.radii.w : i.radii.z);
        float cov = roundedBoxShadow(i.local, i.size.xy, sigma, corner);
        return i.fill * cov;
    }

    if (i.mode == 15) {
        // Underwater typed-letter shader: concentric aqueous ripples,
        // shimmering underwater caustics, and rising micro-bubbles.
        float2 p = i.local;
        float rMax = max(i.size.x, 1.0);
        float t = saturate(i.extra.x);
        float seed = i.extra.y;
        float dist = length(p);
        float ang = atan2(p.y, p.x);

        // Smooth fade envelope (fast entry, silky underwater decay).
        float env = smoothstep(0.0, 0.08, t) * pow(saturate(1.0 - t), 1.35);
        float edgeMask = smoothstep(rMax, rMax * 0.72, dist);

        // Crisp, thin liquid water rings (never foggy/blurry behind text).
        float ease = 1.0 - pow(1.0 - t, 2.2);
        float r1 = lerp(3.0, rMax * 0.88, ease);
        float r2 = lerp(1.5, rMax * 0.56, ease);
        float wobbleScale = smoothstep(6.0, 26.0, r1);
        float wobble = (sin(ang * 3.0 + seed * 6.28318 + t * 4.5) * 0.70
                      + cos(ang * 5.0 - seed * 4.1 - t * 3.2) * 0.28) * wobbleScale;
        float ring1 = exp(-pow((dist + wobble - r1) / 1.25, 2.0)) * 0.28;
        float ring2 = exp(-pow((dist - wobble * 0.5 - r2) / 1.05, 2.0)) * 0.16 * smoothstep(0.06, 0.28, t);

        // Very subtle underwater caustic glint without muddying the text.
        float caust = waterCaustic(p * 0.075 + float2(seed * 3.7, -t * 1.6), t * 4.2 + seed * 7.0);
        float bloomR = lerp(5.0, rMax * 0.36, ease);
        float radialBell = exp(-(dist * dist) / max(bloomR * bloomR, 1.0));
        float caustGlow = (0.04 + 0.11 * caust) * radialBell * pow(saturate(1.0 - t), 1.6);

        // 3 delicate buoyant micro-bubbles drifting upward from the letter.
        float bubbleSum = 0.0;
        float bubbleSpec = 0.0;
        [unroll]
        for (int b = 0; b < 3; b++) {
            float bf = (float)b;
            float h1 = frac(sin(seed * 91.7 + bf * 37.3 + 1.9) * 43758.5453);
            float h2 = frac(sin(seed * 53.1 + bf * 71.9 + 4.3) * 28461.2317);
            float bt = saturate((t - bf * 0.06) / (0.86 - bf * 0.08));
            float bEnv = smoothstep(0.0, 0.14, bt) * (1.0 - smoothstep(0.68, 1.0, bt));
            float2 bPos = float2(
                (h1 - 0.5) * 14.0 + sin(bt * 8.0 + h2 * 6.28318) * 2.8,
                3.0 - bt * (16.0 + h2 * 14.0)
            );
            float bRad = 1.35 + h1 * 1.15;
            float bd = length(p - bPos);
            float bRim = smoothstep(bRad + 0.7, bRad - 0.15, bd) * smoothstep(bRad * 0.35, bRad * 0.85, bd);
            float bGlint = exp(-pow(length(p - (bPos + float2(-bRad * 0.32, -bRad * 0.32))) / max(bRad * 0.36, 0.3), 2.0));
            bubbleSum += bRim * 0.45 * bEnv;
            bubbleSpec += bGlint * 0.55 * bEnv;
        }

        float3 aqua = float3(0.32, 0.82, 1.00);
        float3 glintCol = float3(0.84, 0.97, 1.00);
        float alpha = saturate((ring1 + ring2 + caustGlow) * env * edgeMask + bubbleSum * edgeMask + bubbleSpec * edgeMask);
        float3 col = aqua * ((ring1 + ring2 + caustGlow) * env * edgeMask + bubbleSum * edgeMask)
                   + glintCol * (bubbleSpec * edgeMask + ring1 * 0.25 * env * edgeMask);
        return float4(col, alpha);
    }

    float distance = roundedDistance(i.local, i.size.xy, i.radii);
    float outer = saturate(0.5 - distance);
    float inner = saturate(0.5 - (distance + i.size.z));
    if (i.mode == 3 || i.mode == 5) {
        float radialDistance = length(i.local - i.border.xy) / i.border.z;
        float radial = 1 - smoothstep(0, 0.7, radialDistance);
        if (i.mode == 5) {
            float ring = 1 - smoothstep(0, 2.5, abs(distance));
            radial *= ring;
        }
        return i.fill * radial * outer;
    }
    if (i.mode == 4) {
        float ring = 1 - smoothstep(0, max(i.size.z, 0.5), abs(distance));
        float2 radial = i.local / max(i.size.xy, 1);
        radial *= rsqrt(max(dot(radial, radial), 0.0001));
        float direction = dot(radial, i.border.xy);
        float core = smoothstep(i.border.z, 1, direction);
        float halo = smoothstep(0.78, 1, direction);
        return i.fill * (0.72 * core + 0.22 * halo) * ring * i.border.w;
    }
    return i.fill * inner + i.border * (outer - inner);
}

// ---------------------------------------------------------------------------
// 3D Skinned Mesh Pipeline (Hardware GPU Skinning + Underwater Shading)
// ---------------------------------------------------------------------------

struct MeshVertex {
    float3 pos;
    uint joints;
    float3 nrm;
    uint weights;
    float2 uv;
};

StructuredBuffer<MeshVertex> meshVerts : register(t3);

cbuffer MeshFrame : register(b1) {
    column_major float4x4 meshModel;
    column_major float4x4 meshViewProj;
    float4 meshLightAlpha;
    float4 meshFog;
    float4 meshCamPos;
    float4 meshWater; // x = time, y = viewportY, z = viewportH, w = causticEnable
    column_major float4x4 meshBones[32];
};

cbuffer MeshMaterial : register(b2) {
    float4 matBaseColor;
    float4 matEmissive;
    float4 matParams;
};

struct MeshVSOut {
    float4 position : SV_POSITION;
    float3 worldPos : TEXCOORD0;
    float3 worldNrm : TEXCOORD1;
    float2 uv : TEXCOORD2;
};

MeshVSOut vsMesh(uint vertexId : SV_VertexID) {
    MeshVertex v = meshVerts[vertexId];
    float3 localPos = v.pos;
    float3 localNrm = v.nrm;

    if (meshCamPos.w > 0.5) {
        uint j0 = v.joints & 255u;
        uint j1 = (v.joints >> 8u) & 255u;
        uint j2 = (v.joints >> 16u) & 255u;
        uint j3 = (v.joints >> 24u) & 255u;
        float w0 = (float)(v.weights & 255u) * (1.0 / 255.0);
        float w1 = (float)((v.weights >> 8u) & 255u) * (1.0 / 255.0);
        float w2 = (float)((v.weights >> 16u) & 255u) * (1.0 / 255.0);
        float w3 = (float)((v.weights >> 24u) & 255u) * (1.0 / 255.0);
        float wsum = w0 + w1 + w2 + w3;
        if (wsum > 0.001) {
            float invSum = 1.0 / wsum;
            w0 *= invSum;
            w1 *= invSum;
            w2 *= invSum;
            w3 *= invSum;
            float4x4 skin = meshBones[j0] * w0 + meshBones[j1] * w1 + meshBones[j2] * w2 + meshBones[j3] * w3;
            localPos = mul(skin, float4(v.pos, 1.0)).xyz;
            localNrm = mul((float3x3)skin, v.nrm);
        }
    }

    float4 worldPos = mul(meshModel, float4(localPos, 1.0));
    MeshVSOut o;
    o.position = mul(meshViewProj, worldPos);
    o.worldPos = worldPos.xyz;
    o.worldNrm = mul((float3x3)meshModel, localNrm);
    o.uv = v.uv;
    return o;
}

float3 acesFilmic(float3 x) {
    return saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
}

float4 psMesh(MeshVSOut i, bool isFrontFace : SV_IsFrontFace) : SV_TARGET {
    float3 N = normalize(i.worldNrm);
    if (!isFrontFace) N = -N;
    float3 V = normalize(meshCamPos.xyz - i.worldPos);
    float3 L = normalize(meshLightAlpha.xyz);

    // Match the vertical depth of the ocean shader at this pixel's screen Y.
    float screenY = meshWater.z > 1.0 ? saturate((i.position.y - meshWater.y) / meshWater.z) : 0.45;
    float3 localOcean = oceanDepthColor(screenY);
    float depthSun = lerp(1.16, 0.74, screenY);

    // glTF baseColorFactor is linear; texture PNG is sRGB -> convert to linear.
    float3 albedo = matBaseColor.rgb;
    if (matEmissive.w > 0.5) {
        float3 texSrgb = imageTexture.Sample(imageSampler, i.uv).rgb;
        albedo *= pow(max(texSrgb, 0.0001), 2.2);
    }

    // 1. Depth-adaptive underwater hemisphere ambient (deep abyss -> sunlit surface).
    float hemi = N.y * 0.5 + 0.5;
    float3 ambient = lerp(float3(0.045, 0.16, 0.31), float3(0.22, 0.54, 0.78) * depthSun, hemi);

    // 2. Overhead SunKey light attenuated naturally with water depth.
    float ndotl = saturate(dot(N, L) * 0.82 + 0.18);
    float3 sunKey = float3(0.80, 0.95, 1.0) * (ndotl * 1.08 * depthSun);

    // 3. Upper-back-left CyanRim directional light.
    float3 Lrim = normalize(float3(-0.62, 0.52, -0.58));
    float ndotRim = saturate(dot(N, Lrim));
    float3 rimLight = float3(0.30, 0.84, 1.0) * (ndotRim * 0.40 * depthSun);

    // 4. Soft OceanBounce from below (illuminates pearlescent white belly).
    float3 Lbounce = normalize(float3(0.22, -0.92, 0.32));
    float ndotBounce = saturate(dot(N, Lbounce));
    float3 bounceLight = float3(0.22, 0.62, 0.88) * (ndotBounce * 0.44);

    // 5. Live synchronized underwater caustics rippling across the shark's back & wings!
    float3 causticLight = float3(0.0, 0.0, 0.0);
    if (meshWater.w > 0.5 && matParams.z > 0.05) {
        float topMask = smoothstep(0.05, 0.78, N.y);
        float caust = waterCaustic(i.worldPos.xz * 0.52 + float2(i.worldPos.y * 0.16, 0.0), meshWater.x * 1.05);
        float caustDepth = lerp(0.55, 0.14, screenY) * (1.0 - meshFog.w * 0.55);
        causticLight = float3(0.34, 0.88, 1.0) * (caust * topMask * caustDepth);
    }

    float3 diffuse = albedo * (ambient + sunKey + rimLight + bounceLight) + causticLight * (0.35 + 0.65 * albedo);

    // 6. Broad satin sheen + crisp wet clearcoat specular (matches preview_34.png).
    float3 H = normalize(L + V);
    float ndoth = saturate(dot(N, H));
    float ndotv = saturate(dot(N, V));
    float fresnel = 0.04 + 0.96 * pow(1.0 - ndotv, 4.0);
    float satinSpec = pow(ndoth, max(matParams.y * 0.28, 8.0)) * (matParams.x * 0.34 * depthSun);
    float coatSpec = pow(ndoth, matParams.y) * (matParams.x * (0.62 + 0.80 * fresnel) * depthSun);
    float3 specColor = float3(0.84, 0.96, 1.0) * (satinSpec + coatSpec);

    // 7. Beer-Lambert optical absorption (red attenuates faster in deep water).
    float3 absorb = exp(-meshFog.w * float3(0.55, 0.16, 0.04));
    float3 linearLit = (diffuse + specColor) * absorb + matEmissive.rgb * 1.4;
    float3 srgbLit = pow(acesFilmic(linearLit * 1.04), 1.0 / 2.2);

    // 8. Soft underwater rim scatter & screen-Y-matched pelagic fog so the shark
    // melts organically into the surrounding water column instead of looking pasted.
    float rimWrap = pow(1.0 - ndotv, 3.4) * matParams.z;
    float3 waterRimColor = saturate(localOcean * 1.85 + float3(0.06, 0.24, 0.36));
    srgbLit = lerp(srgbLit, waterRimColor, saturate(rimWrap * 0.85));

    float fogBlend = saturate(meshFog.w * 1.15 + (meshWater.w > 0.5 ? 0.08 : 0.0));
    float3 finalFogCol = meshWater.w > 0.5 ? localOcean : meshFog.rgb;
    float3 finalRgb = lerp(srgbLit, finalFogCol, fogBlend);
    float alpha = saturate(meshLightAlpha.w * matBaseColor.a);
    return float4(saturate(finalRgb) * alpha, alpha);
}
