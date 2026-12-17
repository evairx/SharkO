float3 acesFilmic(float3 x) {
    return saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
}

float4 psMesh(MeshVSOut i, bool isFrontFace : SV_IsFrontFace) : SV_TARGET {
    float3 N = normalize(i.worldNrm);
    if (!isFrontFace) N = -N;
    float3 V = normalize(meshCamPos.xyz - i.worldPos);
    float3 L = normalize(meshLightAlpha.xyz);

    float screenY = meshWater.z > 1.0 ? saturate((i.position.y - meshWater.y) / meshWater.z) : 0.45;
    float3 localOcean = oceanDepthColor(screenY);
    float depthSun = lerp(1.16, 0.74, screenY);

    float3 albedo = matBaseColor.rgb;
    if (matEmissive.w > 0.5) {
        float3 texSrgb = imageTexture.Sample(imageSampler, i.uv).rgb;
        albedo *= pow(max(texSrgb, 0.0001), 2.2);
    }

    float hemi = N.y * 0.5 + 0.5;
    float3 ambient = lerp(float3(0.045, 0.16, 0.31), float3(0.22, 0.54, 0.78) * depthSun, hemi);

    float ndotl = saturate(dot(N, L) * 0.82 + 0.18);
    float3 sunKey = float3(0.80, 0.95, 1.0) * (ndotl * 1.08 * depthSun);

    float3 Lrim = normalize(float3(-0.62, 0.52, -0.58));
    float ndotRim = saturate(dot(N, Lrim));
    float3 rimLight = float3(0.30, 0.84, 1.0) * (ndotRim * 0.40 * depthSun);

    float3 Lbounce = normalize(float3(0.22, -0.92, 0.32));
    float ndotBounce = saturate(dot(N, Lbounce));
    float3 bounceLight = float3(0.22, 0.62, 0.88) * (ndotBounce * 0.44);

    float3 causticLight = float3(0.0, 0.0, 0.0);
    if (meshWater.w > 0.5 && matParams.z > 0.05) {
        float topMask = smoothstep(0.05, 0.78, N.y);
        float caust = waterCaustic(i.worldPos.xz * 0.52 + float2(i.worldPos.y * 0.16, 0.0), meshWater.x * 1.05);
        float caustDepth = lerp(0.55, 0.14, screenY) * (1.0 - meshFog.w * 0.55);
        causticLight = float3(0.34, 0.88, 1.0) * (caust * topMask * caustDepth);
    }

    float3 diffuse = albedo * (ambient + sunKey + rimLight + bounceLight) + causticLight * (0.35 + 0.65 * albedo);

    float3 H = normalize(L + V);
    float ndoth = saturate(dot(N, H));
    float ndotv = saturate(dot(N, V));
    float fresnel = 0.04 + 0.96 * pow(1.0 - ndotv, 4.0);
    float satinSpec = pow(ndoth, max(matParams.y * 0.28, 8.0)) * (matParams.x * 0.34 * depthSun);
    float coatSpec = pow(ndoth, matParams.y) * (matParams.x * (0.62 + 0.80 * fresnel) * depthSun);
    float3 specColor = float3(0.84, 0.96, 1.0) * (satinSpec + coatSpec);

    float3 absorb = exp(-meshFog.w * float3(0.55, 0.16, 0.04));
    float3 linearLit = (diffuse + specColor) * absorb + matEmissive.rgb * 1.4;
    float3 srgbLit = pow(acesFilmic(linearLit * 1.04), 1.0 / 2.2);

    float rimWrap = pow(1.0 - ndotv, 3.4) * matParams.z;
    float3 waterRimColor = saturate(localOcean * 1.85 + float3(0.06, 0.24, 0.36));
    srgbLit = lerp(srgbLit, waterRimColor, saturate(rimWrap * 0.85));

    float fogBlend = saturate(meshFog.w * 1.15 + (meshWater.w > 0.5 ? 0.08 : 0.0));
    float3 waterBehind = localOcean + float3(0.040, 0.20, 0.30) * exp(-screenY * 3.4);
    float3 finalFogCol = meshWater.w > 0.5 ? waterBehind : meshFog.rgb;
    float3 finalRgb = lerp(srgbLit, finalFogCol, fogBlend);
    float alpha = saturate(meshLightAlpha.w * matBaseColor.a);
    return float4(saturate(finalRgb) * alpha, alpha);
}
