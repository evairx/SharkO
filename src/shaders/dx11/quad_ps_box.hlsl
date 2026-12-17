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
