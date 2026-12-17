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

float rhombusDistance(float2 p, float2 b) {
    p = abs(p);
    b = max(b, 0.0001);
    float h = clamp((b.x * (b.x - 2.0 * p.x) - b.y * (b.y - 2.0 * p.y)) / dot(b, b), -1.0, 1.0);
    float d = length(p - 0.5 * b * float2(1.0 - h, 1.0 + h));
    return d * sign(p.x * b.y + p.y * b.x - b.x * b.y);
}

float2 rotLocal(float2 p, float4 xform) {
    return float2(xform.x * p.x + xform.y * p.y, -xform.y * p.x + xform.x * p.y);
}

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
