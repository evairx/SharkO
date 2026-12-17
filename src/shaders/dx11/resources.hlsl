struct Quad {
    float4 rect;
    float4 prect;
    float4 size;
    float4 radii;
    float4 fill;
    float4 border;
    float4 xform;
    float4 extra;
};

StructuredBuffer<Quad> quads : register(t0);
Texture2D<float> glyphAtlas : register(t1);
Texture2D<float4> imageTexture : register(t2);
SamplerState imageSampler : register(s0);

cbuffer Frame : register(b0) {
    float2 viewport;
    uint baseQuad;
    uint padding;
};

struct VertexOutput {
    float4 position : SV_POSITION;
    float2 local : TEXCOORD0;
    nointerpolation float4 size : TEXCOORD1;
    nointerpolation float4 radii : TEXCOORD2;
    nointerpolation float4 fill : TEXCOORD3;
    nointerpolation float4 border : TEXCOORD4;
    nointerpolation uint mode : TEXCOORD5;
    nointerpolation float4 xform : TEXCOORD6;
    nointerpolation float4 extra : TEXCOORD7;
};
