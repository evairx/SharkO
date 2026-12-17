float3 oceanDepthColor(float y) {
    float3 topCol = float3(0.056, 0.335, 0.525);
    float3 midCol = float3(0.022, 0.155, 0.285);
    float3 botCol = float3(0.008, 0.054, 0.120);
    return y < 0.44
        ? lerp(topCol, midCol, smoothstep(0.0, 0.44, y))
        : lerp(midCol, botCol, smoothstep(0.44, 1.0, y));
}

static const float oceanTanHalfFov = 0.30934;
static const float oceanSurfaceHeight = 2.4;
static const float oceanFloorDepth = 4.0;

float hash11(float n) {
    return frac(sin(n * 12.9898) * 43758.5453);
}

float fastSin(float x) {
    float a = x - round(x * (1.0 / 6.2831853)) * 6.2831853;
    float y = a * (4.0 / 3.14159265) - a * abs(a) * (4.0 / (3.14159265 * 3.14159265));
    return (y * abs(y) - y) * 0.225 + y;
}

static const float4 oceanStillShafts[7] = {
    float4(6.5, -2.6, 0.30, 0.9),
    float4(8.0, -0.6, 0.22, 0.7),
    float4(7.0, 1.9, 0.34, 1.0),
    float4(11.0, -4.4, 0.20, 0.6),
    float4(12.5, 0.9, 0.25, 0.75),
    float4(10.0, 4.2, 0.28, 0.8),
    float4(15.0, -1.8, 0.22, 0.55),
};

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
