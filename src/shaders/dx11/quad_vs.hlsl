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
