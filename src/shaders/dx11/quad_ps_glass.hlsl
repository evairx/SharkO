    if (i.mode == 13) {
        float dist = roundedDistance(i.local, i.size.xy, i.radii);
        float outerCov = saturate(0.5 - dist);
        // The element's opacity: the whole pane fades, blur included. The
        // fill came in already multiplied by it.
        float fade = saturate(i.xform.x);
        if (outerCov <= 0.0 || fade <= 0.0) return float4(0, 0, 0, 0);
        float innerCov = saturate(0.5 - (dist + i.size.z));

        float2 halfSz = max(i.size.xy, float2(1.0, 1.0));
        float2 uv01 = saturate(i.local / (halfSz * 2.0) + 0.5);
        float2 invVp = 1.0 / max(viewport, float2(1.0, 1.0));
        float2 baseUv = i.position.xy * invVp;

        // Frosted (extra.z): a smooth gaussian of what is behind, like CSS
        // backdrop-filter: blur(). 5x5 taps at the mip where one texel is a
        // third of the radius, so even a large radius stays soft and never
        // grainy. The tint lies over it; the border is drawn as usual.
        if (i.extra.z > 0.5) {
            float rF = max(i.extra.x, 1.0);
            float lod = max(log2(rF / 3.0), 0.0);
            float stepPx = exp2(lod);
            float sigma = rF * 0.5;
            float3 acc = float3(0, 0, 0);
            float wsum = 0.0;
            [unroll]
            for (int fy = -2; fy <= 2; fy++) {
                [unroll]
                for (int fx = -2; fx <= 2; fx++) {
                    float2 o = float2(fx, fy) * stepPx;
                    float wgt = exp(-dot(o, o) / (2.0 * sigma * sigma));
                    float2 suv = clamp(baseUv + o * invVp, invVp * 0.5, 1.0 - invVp * 0.5);
                    acc += imageTexture.SampleLevel(imageSampler, suv, lod).rgb * wgt;
                    wsum += wgt;
                }
            }
            float3 frosted = acc / max(wsum, 0.0001);
            float fA = saturate(i.fill.a / fade);
            float3 fTint = i.fill.a > 0.001 ? (i.fill.rgb / i.fill.a) : float3(0.03, 0.12, 0.22);
            float3 fBody = lerp(frosted, fTint, fA);
            float fBordA = saturate(i.border.a);
            float3 fBord = fBordA > 0.001 ? (i.border.rgb / fBordA) : fBody;
            float fMask = saturate(outerCov - innerCov);
            float3 fRgb = lerp(fBody, lerp(fBody, fBord, fBordA), fMask / max(outerCov, 0.0001));
            // extra.w: the sides fade out over that many px, tint and blur
            // together, so the clear scene shows through at the very edge.
            float fCov = outerCov * fade;
            if (i.extra.w > 0.5) {
                float side = i.size.x - abs(i.local.x);
                float f = saturate(side / i.extra.w);
                fCov *= f * f * (3.0 - 2.0 * f);
            }
            return float4(fRgb * fCov, fCov);
        }

        float edgeBend = smoothstep(-16.0, 0.0, dist);
        float2 dirN = i.local * rsqrt(max(dot(i.local, i.local), 1.0));
        float2 shift = dirN * (edgeBend * 2.6);

        // Thick clear glass (extra.w): the rounded edge is a lens that pulls
        // in what lies further inside, more and more toward the rim.
        float bend = i.extra.w;
        float2 edgeN = float2(0, 0);
        if (bend > 0.5) {
            edgeN = float2(
                roundedDistance(i.local + float2(1, 0), i.size.xy, i.radii) - roundedDistance(i.local - float2(1, 0), i.size.xy, i.radii),
                roundedDistance(i.local + float2(0, 1), i.size.xy, i.radii) - roundedDistance(i.local - float2(0, 1), i.size.xy, i.radii));
            edgeN *= rsqrt(max(dot(edgeN, edgeN), 0.0001));
            float t = saturate(1.0 + dist / (bend * 1.2));
            shift = -edgeN * (bend * (1.0 - sqrt(saturate(1.0 - t * t))));
        }
        float2 refrUv = clamp(baseUv + shift * invVp, invVp * 0.5, 1.0 - invVp * 0.5);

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

        if (bend > 0.5) {
            float lum = dot(bgBlur, float3(0.299, 0.587, 0.114));
            bgBlur = saturate(lerp(lum.xxx, bgBlur, 1.25) * 1.08);
        }

        float fillA = saturate(i.fill.a / fade);
        float3 fillTint = i.fill.a > 0.001 ? (i.fill.rgb / i.fill.a) : float3(0.03, 0.12, 0.22);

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

        // Light caught by the thick edge: strongest where it faces the light
        // (top left) and where it leaves the glass (bottom right).
        if (bend > 0.5) {
            float facing = dot(edgeN, float2(-0.514, -0.857));
            float caught = pow(saturate(facing), 3.0) + 0.55 * pow(saturate(-facing), 3.0);
            glassBody += float3(0.62, 0.84, 1.00) * (caught * exp(-innerDist / 1.6) * 0.38 * specAmt);
            glassBody += float3(0.40, 0.70, 1.00) * (caught * exp(-innerDist / 9.0) * 0.07 * specAmt);
        }

        float bordA = saturate(i.border.a);
        float3 bordRgb = bordA > 0.001 ? (i.border.rgb / bordA) : float3(0.32, 0.62, 0.86);
        float topRim = pow(saturate(1.0 - uv01.y * 1.85), 1.35) * (0.68 + 0.32 * exp(-pow((uv01.x - 0.38) * 2.0, 2.0)));
        float botRim = pow(saturate(uv01.y * 1.85 - 0.85), 1.55);
        float3 rimColor = lerp(bordRgb, float3(0.62, 0.88, 1.00), saturate(topRim * 0.85 * specAmt));
        rimColor = lerp(rimColor, float3(0.34, 0.68, 0.94), saturate(botRim * 0.45 * specAmt));
        float rimAlpha = saturate(bordA * (0.72 + 0.52 * topRim * specAmt + 0.24 * botRim * specAmt));

        float borderMask = saturate(outerCov - innerCov);
        float3 finalRgb = lerp(glassBody, lerp(glassBody, rimColor, rimAlpha), borderMask / max(outerCov, 0.0001));
        return float4(finalRgb * outerCov * fade, outerCov * fade);
    }
