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

// The water backdrop is seen through the same camera as the 3D sharks: a 0.60 rad vertical field
// of view looking straight ahead (+z), y up. Distances are scene units. The app places its kelp
// on the same seafloor (`ocean_floor_depth` in app-html/ocean.zig).
static const float oceanTanHalfFov = 0.30934;
static const float oceanSurfaceHeight = 2.4;
static const float oceanFloorDepth = 4.0;

float hash11(float n) {
    return frac(sin(n * 12.9898) * 43758.5453);
}

// The polynomial sine of the CPU stand-in (`fastSin8` in src/raster.zig), so `oceanStill` matches it.
float fastSin(float x) {
    float a = x - round(x * (1.0 / 6.2831853)) * 6.2831853;
    float y = a * (4.0 / 3.14159265) - a * abs(a) * (4.0 / (3.14159265 * 3.14159265));
    return (y * abs(y) - y) * 0.225 + y;
}

// Light shafts of the still ocean: distance ahead, place across, half width, strength.
static const float4 oceanStillShafts[7] = {
    float4(6.5, -2.6, 0.30, 0.9),
    float4(8.0, -0.6, 0.22, 0.7),
    float4(7.0, 1.9, 0.34, 1.0),
    float4(11.0, -4.4, 0.20, 0.6),
    float4(12.5, 0.9, 0.25, 0.75),
    float4(10.0, 4.2, 0.28, 0.8),
    float4(15.0, -1.8, 0.22, 0.55),
};

// The still water the CPU draws before the GPU takes over (`Raster.oceanFallback`). The first
// GPU frames start from it and fade into the live water, so the switch does not jump.
float3 oceanStill(float2 uv, float aspect) {
    float vy = uv.y;
    float ndc = uv.x * 2.0 - 1.0;
    float halfSpan = aspect * oceanTanHalfFov;
    float rayY = (1.0 - vy * 2.0) * oceanTanHalfFov;

    float3 col = oceanDepthColor(vy);
    col += float3(0.040, 0.20, 0.30) * exp(-vy * 3.4) + float3(0.18, 0.62, 0.84) * (0.035 * exp(-vy * 2.15));

    if (rayY > 0.0) {
        float sz = oceanSurfaceHeight / rayY;
        float vis = exp(-sz / 8.5) * smoothstep(0.0, 0.05, rayY);
        col += float3(0.16, 0.50, 0.70) * ((0.30 + 0.30 * smoothstep(0.02, 0.30, rayY)) * vis);
        if (vis > 0.003) {
            float sx = ndc * halfSpan * sz;
            float q = sx + fastSin(sx * 0.8 + (0.6 * sz + 1.3)) * 0.45;
            float wave = fastSin(q * 3.1 + 0.9 * sz) + fastSin(q * -1.7 + (2.6 * sz + 2.1)) + fastSin(q * -1.4 + (-2.9 * sz + 4.0));
            float ridge = max(1.0 - abs(wave) * 0.42, 0.0);
            ridge *= ridge;
            ridge *= ridge;
            float swell = fastSin(sx * 0.62 + 0.35 * sz);
            col += (float3(0.016, 0.050, 0.070) * swell + float3(0.186, 0.484, 0.595) * ridge) * vis;
        }
    }

    float light = 0.0;
    [unroll]
    for (int k = 0; k < 7; k++) {
        float4 sh = oceanStillShafts[k];
        float hy = rayY * sh.x;
        float below = oceanSurfaceHeight - hy;
        float amp = (below >= 0.0 && hy >= -oceanFloorDepth) ? sh.w * 0.25 * exp(-below * 0.30) * exp(-sh.x / 15.0) : 0.0;
        if (amp > 0.002) {
            float dx = (ndc * sh.x * halfSpan - (sh.y - below * 0.24)) / sh.z;
            float bump = max(1.0 - dx * dx * 0.25, 0.0);
            bump *= bump;
            light += bump * bump * amp;
        }
    }
    col += float3(0.20, 0.66, 0.84) * light;

    if (rayY < 0.0) {
        float floorMix = exp(-(oceanFloorDepth / -rayY) / 8.0);
        col = col * (1.0 - floorMix) + float3(0.034, 0.131, 0.205) * floorMix;
    }

    float hx = ndc * 0.5 * 1.15;
    float dv = vy - 0.42;
    return col * (1.0 - (hx * hx + dv * dv) * 0.22);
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
        return color * saturate(0.5 - distance) * i.fill.a;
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
        // Underwater volume seen from a camera: water colour by view elevation, the underside of
        // the surface overhead, light shafts standing in the water, the seafloor below, and the
        // 2D wave-equation refraction of the pointer ripples.
        float2 uv = saturate(i.local / max(i.size.xy * 2.0, 1.0) + 0.5);
        float aspect = i.size.x / max(i.size.y, 1.0);
        float t = i.extra.x;
        float hasWave = i.extra.y;
        // How far the camera still is behind its resting point. Every pattern below is anchored
        // to the water, so it streams toward the viewer while the camera flies in.
        float pull = max(i.extra.z, 0.0);
        // Share of the still CPU water in the picture, 1 on the first GPU frame.
        float still = saturate(i.extra.w);
        if (still >= 1.0) return float4(saturate(oceanStill(uv, aspect)), 1.0);
        // How far the camera has panned to the right, in scene units; the water stays in place.
        float pan = i.size.z;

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
        float3 ray = normalize(float3(
            (wuv.x * 2.0 - 1.0) * aspect * oceanTanHalfFov,
            (1.0 - wuv.y * 2.0) * oceanTanHalfFov,
            1.0));

        // 1. Water colour by view elevation: lit from above, dark toward the abyss.
        float3 col = oceanDepthColor(wuv.y);
        col += float3(0.040, 0.20, 0.30) * exp(-wuv.y * 3.4);

        // 2. The underside of the surface, a rippled sheet of light overhead. Caustic ridges ride
        // on slow swells; it is brightest straight above and fades into the water with distance.
        float surfCaustic = 0.0;
        if (ray.y > 0.0) {
            float s = oceanSurfaceHeight / ray.y;
            float2 p = float2(ray.x * s + pan, ray.z * s - pull);
            float swell = sin(p.x * 0.62 + p.y * 0.35 + t * 0.9) + 0.6 * sin(p.x * -0.41 + p.y * 0.83 - t * 0.7);
            surfCaustic = waterCaustic(p * 0.46 + swell * 0.10, t * 1.05);
            float fine = waterCaustic(p * 1.25 + float2(t * 0.06, -t * 0.04), t * 1.5);
            float vis = exp(-s / 8.5) * smoothstep(0.0, 0.05, ray.y);
            float overhead = smoothstep(0.02, 0.30, ray.y);
            float3 sheet = float3(0.16, 0.50, 0.70) * (0.30 + 0.20 * swell * 0.5 + 0.30 * overhead);
            sheet += float3(0.30, 0.78, 0.96) * (0.55 * surfCaustic + 0.25 * fine * surfCaustic);
            col += sheet * vis;
        }

        // 3. Light shafts: near-vertical columns of sunlight standing at fixed places in the water,
        // in rows every `gap` units ahead. Near columns are wide and pass by the camera as it moves;
        // far ones are thin and lost in the haze. Columns lean a little as they descend.
        float shafts = 0.0;
        const float gap = 4.5;
        float firstRow = ceil((0.6 - 2.2 - pull) / gap);
        [unroll]
        for (int row = 0; row < 5; row++) {
            float n = firstRow + (float)row;
            float d = n * gap + 2.2 + pull;
            float s = d / ray.z;
            float hx = ray.x * s + pan;
            float hy = ray.y * s;
            float below = oceanSurfaceHeight - hy;
            float inWater = step(0.0, below) * step(-oceanFloorDepth, hy);
            float u = hx + below * 0.24 + t * 0.04;
            const float cell = 1.9;
            float c = floor(u / cell);
            float r1 = hash11(c * 7.13 + n * 13.71);
            float r2 = hash11(c * 3.71 + n * 5.37 + 1.3);
            float r3 = hash11(c * 9.17 + n * 2.93 + 4.1);
            float center = (c + 0.22 + 0.56 * r1) * cell;
            float halfW = cell * (0.06 + 0.12 * r2);
            float dx = (u - center) / halfW;
            float column = exp(-dx * dx) * saturate((r3 - 0.38) / 0.62);
            float flicker = 0.72 + 0.28 * sin(t * (0.55 + 0.4 * r2) + r1 * 6.2832);
            float dappleS = 0.55 + 0.45 * waterCaustic(float2(u * 0.9, hy * 0.30 + t * 0.08), t * 0.6);
            float fade = exp(-below * 0.30) * smoothstep(0.6, 3.0, d) * exp(-d / 15.0);
            shafts += column * flicker * dappleS * fade * inWater;
        }
        col += float3(0.20, 0.66, 0.84) * shafts * 0.42;

        // 4. Ambient underwater caustic shimmer + whisper-soft stylized mouse ripples.
        // Shimmer in the water about eight units away: it slides a little as the camera pans.
        float midCaustic = waterCaustic(float2((sx + pan * 0.2) * 1.05 - wuv.y * 0.22, wuv.y * 1.85), t * 0.78);
        col += float3(0.18, 0.62, 0.84) * midCaustic * exp(-uv.y * 2.15) * 0.10;

        // 5. The seafloor: dark rippled sand with caustics, seen through a lot of water.
        if (ray.y < 0.0) {
            float s = oceanFloorDepth / -ray.y;
            float2 p = float2(ray.x * s + pan, ray.z * s - pull);
            float sand = 0.5 + 0.5 * sin(p.x * 2.1 + sin(p.y * 0.8 + p.x * 0.3) * 1.6);
            float floorCaustic = waterCaustic(p * 0.55, t * 0.9);
            float3 ground = float3(0.022, 0.090, 0.150) * (0.80 + 0.40 * sand);
            ground += float3(0.10, 0.34, 0.46) * floorCaustic * 0.40;
            col = lerp(col, ground, exp(-s / 8.0));
        }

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

        // 6. Deep abyss vignette.
        float edgeVignette = 1.0 - 0.22 * pow(length((uv - float2(0.5, 0.42)) * float2(1.15, 1.0)), 2.0);
        col *= saturate(edgeVignette);
        if (still > 0.0) col = lerp(col, oceanStill(uv, aspect), still);
        return float4(saturate(col), 1.0);
    }

    if (i.mode == 12) {
        // Faint mist and a soft edge vignette that swell while a giant passes close in front of
        // the camera.
        float2 uv = saturate(i.local / max(i.size.xy * 2.0, 1.0) + 0.5);
        float aspect = i.size.x / max(i.size.y, 1.0);
        float u = saturate(i.size.z);
        float t = i.extra.x;

        float sx = uv.x * aspect;
        float caust = waterCaustic(float2(sx * 1.15 - t * 0.25, uv.y * 1.75), t * 0.85);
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

    if (i.mode == 16) {
        // Camera-pan swipe. Everything scales with the pan's speed `k`; `dir` is the way the
        // scene moves on screen. extra: seconds since the pan set off, k, progress, pass.
        float k = saturate(i.extra.y);
        if (k < 0.004) return float4(0.0, 0.0, 0.0, 0.0);
        float2 uv = saturate(i.local / max(i.size.xy * 2.0, 1.0) + 0.5);
        float aspect = i.size.x / max(i.size.y, 1.0);
        float blurPx = i.size.z;
        float dir = blurPx < 0.0 ? -1.0 : 1.0;
        float t = i.extra.x;
        // Across the screen in view heights, mirrored so the scene always moves toward +x.
        float xs = (dir > 0.0 ? uv.x : 1.0 - uv.x) * aspect;
        // More happens toward the top and the bottom; the middle stays readable.
        float bandY = abs(uv.y - 0.5) * 2.0;
        float edgeBand = 0.30 + 0.70 * smoothstep(0.15, 0.85, bandY);
        // Signed distance, in view widths, to the blade of light that slashes across the screen
        // the way the scene moves; it crosses from one side to the other over the pan.
        float d = xs / max(aspect, 0.001) + (0.5 - uv.y) * 0.32 - lerp(-0.3, 1.3, saturate(i.extra.z));
        d += sin(uv.y * 31.0 + t * 8.0) * 0.004;

        if (i.extra.w > 0.5) {
            // Light pass, added over everything (alpha 0 adds under premultiplied blending).
            float3 light = 0.0;

            // Marine snow at three depths streaks past: near flakes fly faster, longer and brighter.
            [unroll]
            for (int layer = 0; layer < 3; layer++) {
                float fl = (float)layer;
                float rows = 34.0 + fl * 30.0;
                float y = uv.y * rows;
                float row = floor(y);
                float h = hash11(row * 1.37 + fl * 17.13);
                float on = step(0.62 + fl * 0.08, h);
                float across = frac(y) - 0.5;
                float core = exp(-across * across * (28.0 + fl * 26.0));
                float spacing = 0.9 + 1.3 * hash11(row * 3.31 + fl * 7.7);
                float flight = (2.6 - fl * 0.7) * (0.35 + 0.65 * k);
                float a = frac((xs - t * flight) / spacing + hash11(row * 5.17 + fl));
                // Head at the leading end, tail drawn out behind it by the speed.
                float len = (0.05 + 0.42 * k) * (1.35 - fl * 0.3) / spacing;
                float tail = saturate(1.0 - (len - a) / max(len, 0.001)) * step(a, len);
                float head = exp(-pow((a - len) * spacing * 90.0, 2.0));
                float twinkle = 0.65 + 0.35 * sin(t * (9.0 + 5.0 * h) + row);
                float bright = (0.26 - fl * 0.06) * twinkle;
                light += float3(0.55, 0.88, 1.0) * on * core * (tail * tail * 0.55 + head) * bright;
            }
            light *= edgeBand;

            // A few bubbles swept along, drawn out by the speed. Each stays inside its own cell.
            {
                float cell = 0.12;
                float2 bp = float2(xs - t * 3.4 * (0.4 + 0.6 * k), uv.y) / cell;
                float2 id = floor(bp);
                float2 f = frac(bp) - 0.5;
                float hb = hash11(id.x * 7.31 + id.y * 113.7);
                float rad = 0.045 + 0.045 * hash11(hb * 13.1);
                float2 c = float2(0.0, (hash11(hb * 37.9) - 0.5) * 0.5);
                float2 dv = (f - c) / float2(1.0 + 1.6 * k, 1.0);
                float bd = length(dv);
                float bubbleRim = smoothstep(rad + 0.015, rad, bd) * smoothstep(rad * 0.5, rad, bd);
                float2 g = dv + float2(0.35, 0.35) * rad;
                float bubbleGlint = exp(-dot(g, g) / (rad * rad * 0.08));
                light += (float3(0.45, 0.82, 1.0) * bubbleRim * 0.22 + float3(0.85, 0.97, 1.0) * bubbleGlint * 0.40) * step(0.92, hb) * edgeBand;
            }

            // Ribbons of caustic light stretched along the pan.
            float ribbon = waterCaustic(float2((xs - t * 1.8) * 0.35, uv.y * 3.2), t * 2.2);
            light += float3(0.20, 0.55, 0.80) * ribbon * 0.10 * edgeBand;

            // A blade of sunlight leaning like a slash crosses the screen the way the scene moves,
            // rippled by the water, with a thinner blade after it and a soft glow.
            float shimmer = 0.65 + 0.35 * waterCaustic(float2(uv.x * aspect * 2.0, uv.y * 3.0), t * 2.0);
            float core = exp(-d * d * 1400.0);
            float glow = exp(-d * d * 60.0);
            float d2 = d + 0.045;
            float second = exp(-d2 * d2 * 5000.0);
            light += (float3(0.48, 0.90, 1.0) * (core * 0.42 + glow * 0.09 + second * 0.22)) * shimmer;
            return float4(light * k, 0.0);
        }

        // Picture pass over what is drawn so far (bound as imageTexture): a shutter-length motion
        // blur along the pan, rushing water bending it in big slow swells and colour fringes
        // toward the sides.
        float2 invVp = 1.0 / max(viewport, float2(1.0, 1.0));
        float2 lo = invVp * 0.5;
        float2 hi = 1.0 - lo;
        float2 baseUv = i.position.xy * invVp;
        float swell = sin(uv.y * 9.0 + xs * 2.6 - t * 7.0) + 0.5 * sin(uv.y * 23.0 - xs * 4.1 - t * 11.0 + 1.3);
        float lift = sin(xs * 5.0 + uv.y * 3.0 - t * 9.0) + 0.4 * sin(xs * 13.0 - t * 15.0);
        // The blade is a wall of moving water: it bends the picture like a lens as it passes.
        float lensW = 0.07;
        float lens = d / lensW * exp(-(d * d) / (lensW * lensW));
        float2 bend = (float2(swell * 6.0 * dir, lift * 3.5) * edgeBand + float2(-dir * 18.0 * lens, 0.0)) * k * invVp;
        float side = saturate(abs(uv.x - 0.5) * 2.0);
        float2 fringe = float2(blurPx * 0.10 * (0.3 + 0.7 * side) * invVp.x, 0.0);

        // Ten taps along the pan, offset per pixel so the blur shows no steps.
        float jitter = hash11(i.position.x * 0.37 + i.position.y * 57.31) - 0.5;
        float2 span = float2(blurPx * invVp.x, 0.0);
        float3 acc = 0.0;
        [unroll]
        for (int s = 0; s < 10; s++) {
            float2 p = baseUv + bend + span * (((float)s + 0.5 + jitter) / 10.0 - 0.5);
            acc.r += imageTexture.Sample(imageSampler, clamp(p + fringe, lo, hi)).r;
            acc.g += imageTexture.Sample(imageSampler, clamp(p, lo, hi)).g;
            acc.b += imageTexture.Sample(imageSampler, clamp(p - fringe, lo, hi)).b;
        }
        float3 col = acc * 0.1;
        // Light gathers inside the lens.
        col += col * float3(0.10, 0.22, 0.30) * exp(-(d * d) / (lensW * lensW * 0.6)) * k;
        // Rushing water cools and deepens the picture toward the top and the bottom.
        float tunnel = smoothstep(0.35, 1.0, bandY);
        col = lerp(col, col * float3(0.72, 0.90, 1.06) + float3(0.0, 0.012, 0.03), 0.45 * k * tunnel);
        float edgeVig = pow(saturate(length((uv - 0.5) * float2(1.1, 1.0)) * 1.25), 2.2);
        col *= 1.0 - 0.22 * k * edgeVig;
        return float4(saturate(col), 1.0);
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
        // Typed-letter ripple: a drop of light lands on the new letter and one flat ring spreads
        // along the line, a fainter ring behind it, and a bubble or two rise off it.
        // local: px from the letter; size.x: reach; radii: the edges of the quad, which is cut to
        // the text box; extra: age 0..1, seed.
        float2 p = i.local;
        float reach = max(i.size.x, 1.0);
        float t = saturate(i.extra.x);
        float seed = i.extra.y;
        // Fade out near any edge the quad was cut at, so the text box never shows a straight cut.
        float edge = min(min(p.x - i.radii.x, i.radii.z - p.x), min(p.y - i.radii.y, i.radii.w - p.y));
        float mask = smoothstep(0.0, 6.0, edge) * smoothstep(reach, reach * 0.78, length(p));

        // Seen at a grazing angle, the ripple is a flat ellipse that runs along the line.
        float2 q = p * float2(1.0, 1.8);
        float d = length(q);
        float ease = 1.0 - pow(1.0 - t, 2.4);
        float fade = pow(1.0 - t, 1.7);
        float wob = sin(atan2(q.y, q.x) * 3.0 + seed * 6.2832 + t * 5.0) * 0.5 * ease;
        float r1 = lerp(0.10, 0.90, ease) * reach;
        float w1 = 0.85 + 1.2 * t;
        float ring1 = exp(-((d + wob - r1) * (d + wob - r1)) / (w1 * w1));
        float t2 = saturate((t - 0.12) / 0.88);
        float r2 = (1.0 - pow(1.0 - t2, 2.4)) * 0.55 * reach;
        float w2 = 0.75 + 0.9 * t2;
        float ring2 = exp(-((d - r2) * (d - r2)) / (w2 * w2)) * smoothstep(0.0, 0.2, t2);
        // The drop: a short glow on the letter as it lands.
        float dropR = 0.32 * reach;
        float drop = exp(-dot(q, q) / (dropR * dropR)) * pow(saturate(1.0 - t / 0.4), 2.0);
        // Light caught on the ring's crest.
        float caust = waterCaustic(p * 0.08 + float2(seed * 3.7, -t * 1.3), t * 3.2 + seed * 5.0);
        float crest = ring1 * (0.55 + 0.45 * caust);

        // Now and then a bubble or two rise off the letter and pop before they leave the line.
        float rim = 0.0;
        float glint = 0.0;
        [unroll]
        for (int b = 0; b < 2; b++) {
            float fb = (float)b;
            float h1 = hash11(seed * 7.13 + fb * 3.17);
            float h2 = hash11(seed * 3.71 + fb * 5.73);
            float shown = step(fb < 0.5 ? 0.45 : 0.80, hash11(seed * 11.9 + fb * 2.3));
            float bt = saturate((t - 0.04 - fb * 0.14) / 0.72);
            float life = smoothstep(0.0, 0.12, bt) * (1.0 - smoothstep(0.62, 1.0, bt)) * shown;
            float2 c = float2((h1 - 0.5) * 0.8 * reach + sin(bt * 7.0 + h2 * 6.2832) * 1.4,
                              -bt * (0.30 + 0.45 * h2) * reach);
            float br = 1.25 + 0.75 * h1;
            float bd = length(p - c);
            rim += smoothstep(br + 0.7, br, bd) * smoothstep(br * 0.4, br, bd) * life;
            float2 g = p - c + float2(br * 0.38, br * 0.38);
            glint += exp(-dot(g, g) / max(br * br * 0.12, 0.05)) * life;
        }

        float wave = (crest * 0.40 + ring2 * 0.15) * fade + drop * 0.28;
        float alpha = saturate((wave + rim * 0.42 + glint * 0.55) * mask);
        float3 col = float3(0.34, 0.83, 1.0) * (wave + rim * 0.42) + float3(0.86, 0.97, 1.0) * (glint * 0.55 + crest * 0.10 * fade);
        return float4(col * mask, alpha);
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

    // Fog takes the colour of the water behind the shark, surface glow included, so a far
    // shark fades into the backdrop instead of standing out as a dark shape.
    float fogBlend = saturate(meshFog.w * 1.15 + (meshWater.w > 0.5 ? 0.08 : 0.0));
    float3 waterBehind = localOcean + float3(0.040, 0.20, 0.30) * exp(-screenY * 3.4);
    float3 finalFogCol = meshWater.w > 0.5 ? waterBehind : meshFog.rgb;
    float3 finalRgb = lerp(srgbLit, finalFogCol, fogBlend);
    float alpha = saturate(meshLightAlpha.w * matBaseColor.a);
    return float4(saturate(finalRgb) * alpha, alpha);
}
