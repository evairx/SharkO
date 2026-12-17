    if (i.mode == 16) {
        float k = saturate(i.extra.y);
        if (k < 0.004) return float4(0.0, 0.0, 0.0, 0.0);
        float2 uv = saturate(i.local / max(i.size.xy * 2.0, 1.0) + 0.5);
        float aspect = i.size.x / max(i.size.y, 1.0);
        float blurPx = i.size.z;
        float dir = blurPx < 0.0 ? -1.0 : 1.0;
        float t = i.extra.x;
        float xs = (dir > 0.0 ? uv.x : 1.0 - uv.x) * aspect;
        float bandY = abs(uv.y - 0.5) * 2.0;
        float edgeBand = 0.30 + 0.70 * smoothstep(0.15, 0.85, bandY);
        float d = xs / max(aspect, 0.001) + (0.5 - uv.y) * 0.32 - lerp(-0.3, 1.3, saturate(i.extra.z));
        d += sin(uv.y * 31.0 + t * 8.0) * 0.004;

        if (i.extra.w > 0.5) {
            float3 light = 0.0;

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
                float len = (0.05 + 0.42 * k) * (1.35 - fl * 0.3) / spacing;
                float tail = saturate(1.0 - (len - a) / max(len, 0.001)) * step(a, len);
                float head = exp(-pow((a - len) * spacing * 90.0, 2.0));
                float twinkle = 0.65 + 0.35 * sin(t * (9.0 + 5.0 * h) + row);
                float bright = (0.26 - fl * 0.06) * twinkle;
                light += float3(0.55, 0.88, 1.0) * on * core * (tail * tail * 0.55 + head) * bright;
            }
            light *= edgeBand;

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

            float ribbon = waterCaustic(float2((xs - t * 1.8) * 0.35, uv.y * 3.2), t * 2.2);
            light += float3(0.20, 0.55, 0.80) * ribbon * 0.10 * edgeBand;

            float shimmer = 0.65 + 0.35 * waterCaustic(float2(uv.x * aspect * 2.0, uv.y * 3.0), t * 2.0);
            float core = exp(-d * d * 1400.0);
            float glow = exp(-d * d * 60.0);
            float d2 = d + 0.045;
            float second = exp(-d2 * d2 * 5000.0);
            light += (float3(0.48, 0.90, 1.0) * (core * 0.42 + glow * 0.09 + second * 0.22)) * shimmer;
            return float4(light * k, 0.0);
        }

        float2 invVp = 1.0 / max(viewport, float2(1.0, 1.0));
        float2 lo = invVp * 0.5;
        float2 hi = 1.0 - lo;
        float2 baseUv = i.position.xy * invVp;
        float swell = sin(uv.y * 9.0 + xs * 2.6 - t * 7.0) + 0.5 * sin(uv.y * 23.0 - xs * 4.1 - t * 11.0 + 1.3);
        float lift = sin(xs * 5.0 + uv.y * 3.0 - t * 9.0) + 0.4 * sin(xs * 13.0 - t * 15.0);
        float lensW = 0.07;
        float lens = d / lensW * exp(-(d * d) / (lensW * lensW));
        float2 bend = (float2(swell * 6.0 * dir, lift * 3.5) * edgeBand + float2(-dir * 18.0 * lens, 0.0)) * k * invVp;
        float side = saturate(abs(uv.x - 0.5) * 2.0);
        float2 fringe = float2(blurPx * 0.10 * (0.3 + 0.7 * side) * invVp.x, 0.0);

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
        col += col * float3(0.10, 0.22, 0.30) * exp(-(d * d) / (lensW * lensW * 0.6)) * k;
        float tunnel = smoothstep(0.35, 1.0, bandY);
        col = lerp(col, col * float3(0.72, 0.90, 1.06) + float3(0.0, 0.012, 0.03), 0.45 * k * tunnel);
        float edgeVig = pow(saturate(length((uv - 0.5) * float2(1.1, 1.0)) * 1.25), 2.2);
        col *= 1.0 - 0.22 * k * edgeVig;
        return float4(saturate(col), 1.0);
    }
