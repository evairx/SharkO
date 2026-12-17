    if (i.mode == 11) {
        float2 uv = saturate(i.local / max(i.size.xy * 2.0, 1.0) + 0.5);
        float aspect = i.size.x / max(i.size.y, 1.0);
        float t = i.extra.x;
        float hasWave = i.extra.y;
        float pull = max(i.extra.z, 0.0);
        float still = saturate(i.extra.w);
        if (still >= 1.0) return float4(saturate(oceanStill(uv, aspect)), 1.0);
        float pan = i.size.z;

        float2 slope = float2(0.0, 0.0);
        float waveH = 0.0;
        if (hasWave > 0.5) {
            float4 wTex = imageTexture.Sample(imageSampler, uv);
            slope = (wTex.rg - (128.0 / 255.0)) * 2.0;
            waveH = (wTex.b - (128.0 / 255.0)) * 2.0;
        }

        float2 wuv = saturate(uv + slope * float2(0.016, 0.022));
        float sx = wuv.x * aspect;
        float3 ray = normalize(float3(
            (wuv.x * 2.0 - 1.0) * aspect * oceanTanHalfFov,
            (1.0 - wuv.y * 2.0) * oceanTanHalfFov,
            1.0));

        float3 col = oceanDepthColor(wuv.y);
        col += float3(0.040, 0.20, 0.30) * exp(-wuv.y * 3.4);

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

        float midCaustic = waterCaustic(float2((sx + pan * 0.2) * 1.05 - wuv.y * 0.22, wuv.y * 1.85), t * 0.78);
        col += float3(0.18, 0.62, 0.84) * midCaustic * exp(-uv.y * 2.15) * 0.10;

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
                float softGlow = smoothstep(0.008, 0.14, slopeMag);
                col += float3(0.09, 0.34, 0.50) * max(litDelta, 0.0) * 0.55;
                col *= 1.0 + max(min(litDelta, 0.0), -0.35) * 0.12;
                col += float3(0.08, 0.30, 0.44) * (0.28 + 0.72 * midCaustic) * softGlow * 0.22;
                float crestFocus = pow(saturate(waveH * 1.15), 1.6);
                col += float3(0.10, 0.36, 0.52) * crestFocus * 0.18;
            }
        }

        float edgeVignette = 1.0 - 0.22 * pow(length((uv - float2(0.5, 0.42)) * float2(1.15, 1.0)), 2.0);
        col *= saturate(edgeVignette);
        if (still > 0.0) col = lerp(col, oceanStill(uv, aspect), still);
        return float4(saturate(col), 1.0);
    }

    if (i.mode == 12) {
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
