float4 psMain(VertexOutput i) : SV_TARGET {
    if (i.mode == 20) {
        float2 p = rotLocal(i.local, i.xform);
        float d = roundedDistance(p, i.size.xy, i.radii);
        float outer = saturate(0.5 - d);
        float inner = saturate(0.5 - (d + i.size.z));
        return i.fill * inner + i.border * (outer - inner);
    }

    if (i.mode == 17) {
        float2 pa = i.local - i.extra.xy;
        float2 ba = i.extra.zw - i.extra.xy;
        float h = saturate(dot(pa, ba) / max(dot(ba, ba), 0.000001));
        float d = length(pa - ba * h) - i.size.z;
        return i.fill * saturate(0.5 - d);
    }

    if (i.mode == 18) {
        float d = rhombusDistance(rotLocal(i.local, i.xform), i.size.xy);
        if (i.size.z > 0) d = abs(d) - i.size.z * 0.5;
        return i.fill * saturate(0.5 - d);
    }

    if (i.mode == 19) {
        float rx = max(i.size.x, 0.0001);
        float ry = max(i.size.y, 0.0001);
        float2 q = rotLocal(i.local, i.xform);
        float2 n = float2(q.x / rx, q.y / ry);
        float d = length(n);
        float2 g = float2(q.x / (rx * rx), q.y / (ry * ry));
        float distPx = d < 0.001 ? -min(rx, ry) : (d - 1.0) * d / max(length(g), 0.000001);
        float ring = abs(distPx) - i.size.z * 0.5;
        return i.fill * saturate(0.5 - ring);
    }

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
