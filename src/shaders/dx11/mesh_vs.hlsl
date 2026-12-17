struct MeshVertex {
    float3 pos;
    uint joints;
    float3 nrm;
    uint weights;
    float2 uv;
};

StructuredBuffer<MeshVertex> meshVerts : register(t3);

cbuffer MeshFrame : register(b1) {
    column_major float4x4 meshModel;
    column_major float4x4 meshViewProj;
    float4 meshLightAlpha;
    float4 meshFog;
    float4 meshCamPos;
    float4 meshWater;
    column_major float4x4 meshBones[32];
};

cbuffer MeshMaterial : register(b2) {
    float4 matBaseColor;
    float4 matEmissive;
    float4 matParams;
};

struct MeshVSOut {
    float4 position : SV_POSITION;
    float3 worldPos : TEXCOORD0;
    float3 worldNrm : TEXCOORD1;
    float2 uv : TEXCOORD2;
};

MeshVSOut vsMesh(uint vertexId : SV_VertexID) {
    MeshVertex v = meshVerts[vertexId];
    float3 localPos = v.pos;
    float3 localNrm = v.nrm;

    if (meshCamPos.w > 0.5) {
        uint j0 = v.joints & 255u;
        uint j1 = (v.joints >> 8u) & 255u;
        uint j2 = (v.joints >> 16u) & 255u;
        uint j3 = (v.joints >> 24u) & 255u;
        float w0 = (float)(v.weights & 255u) * (1.0 / 255.0);
        float w1 = (float)((v.weights >> 8u) & 255u) * (1.0 / 255.0);
        float w2 = (float)((v.weights >> 16u) & 255u) * (1.0 / 255.0);
        float w3 = (float)((v.weights >> 24u) & 255u) * (1.0 / 255.0);
        float wsum = w0 + w1 + w2 + w3;
        if (wsum > 0.001) {
            float invSum = 1.0 / wsum;
            w0 *= invSum;
            w1 *= invSum;
            w2 *= invSum;
            w3 *= invSum;
            float4x4 skin = meshBones[j0] * w0 + meshBones[j1] * w1 + meshBones[j2] * w2 + meshBones[j3] * w3;
            localPos = mul(skin, float4(v.pos, 1.0)).xyz;
            localNrm = mul((float3x3)skin, v.nrm);
        }
    }

    float4 worldPos = mul(meshModel, float4(localPos, 1.0));
    MeshVSOut o;
    o.position = mul(meshViewProj, worldPos);
    o.worldPos = worldPos.xyz;
    o.worldNrm = mul((float3x3)meshModel, localNrm);
    o.uv = v.uv;
    return o;
}
