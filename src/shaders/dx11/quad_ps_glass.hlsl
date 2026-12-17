    if (i.mode == 13) {
        float dist = roundedDistance(i.local, i.size.xy, i.radii);
        float outerCov = saturate(0.5 - dist);
        if (outerCov <= 0.0) return float4(0, 0, 0, 0);
        float innerCov = saturate(0.5 - (dist + i.size.z));

        float2 halfSz = max(i.size.xy, float2(1.0, 1.0));
        float2 uv01 = saturate(i.local / (halfSz * 2.0) + 0.5);
        float2 invVp = 1.0 / max(viewport, float2(1.0, 1.0));
        float2 baseUv = i.position.xy * invVp;

        float edgeBend = smoothstep(-16.0, 0.0, dist);
        float2 dirN = i.local * rsqrt(max(dot(i.local, i.local), 1.0));
        float2 refrUv = clamp(baseUv + dirN * (edgeBend * 2.6) * invVp, invVp * 0.5, 1.0 - invVp * 0.5);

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

        float fillA = saturate(i.fill.a);
        float3 fillTint = fillA > 0.001 ? (i.fill.rgb / fillA) : float3(0.03, 0.12, 0.22);

        float topSheen = pow(saturate(1.0 - uv01.y * 1.45), 1.55);
        float diagSweep = exp(-pow((uv01.x * 0.68 + uv01.y * 0.92 - 0.34) * 2.6, 2.0));
        float botDepth = smoothstep(0.45, 1.0, uv01.y);
        float3 glassBody = lerp(bgBlur, fillTint, fillA);
        glassBody += float3(0.055, 0.145, 0.235) * (topSheen * 0.42 * specAmt);
        glassBody += float3(0.045, 0.125, 0.205) * (diagSweep * 0.34 * specAmt);
        glassBody *= (1.0 - botDepth * 0.14);

        float innerDist = max(0.0, -dist);
        float topInnerBevel = exp(-innerDist / 8.0) * smoothstep(0.42, 0.0, uv01.y) * (0.70 + 0.30 * exp(-pow((uv01.x - 0.35) * 2.1, 2.0)));
        float botInnerBevel = exp(-innerDist / 5.5) * smoothstep(0.66, 1.0, uv01.y);
        glassBody += float3(0.24, 0.56, 0.84) * (topInnerBevel * 0.22 * specAmt);
        glassBody += float3(0.14, 0.42, 0.70) * (botInnerBevel * 0.14 * specAmt);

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
