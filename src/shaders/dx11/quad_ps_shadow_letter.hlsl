    if (i.mode == 14) {
        float sigma = max(i.extra.x, 0.5);
        float corner = i.local.y < 0
            ? (i.local.x < 0 ? i.radii.x : i.radii.y)
            : (i.local.x < 0 ? i.radii.w : i.radii.z);
        float cov = roundedBoxShadow(i.local, i.size.xy, sigma, corner);
        return i.fill * cov;
    }

    if (i.mode == 15) {
        float2 p = i.local;
        float reach = max(i.size.x, 1.0);
        float t = saturate(i.extra.x);
        float seed = i.extra.y;
        float edge = min(min(p.x - i.radii.x, i.radii.z - p.x), min(p.y - i.radii.y, i.radii.w - p.y));
        float mask = smoothstep(0.0, 6.0, edge) * smoothstep(reach, reach * 0.78, length(p));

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
        float dropR = 0.32 * reach;
        float drop = exp(-dot(q, q) / (dropR * dropR)) * pow(saturate(1.0 - t / 0.4), 2.0);
        float caust = waterCaustic(p * 0.08 + float2(seed * 3.7, -t * 1.3), t * 3.2 + seed * 5.0);
        float crest = ring1 * (0.55 + 0.45 * caust);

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
