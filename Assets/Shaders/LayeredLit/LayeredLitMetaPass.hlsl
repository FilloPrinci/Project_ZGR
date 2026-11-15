#ifndef LAYERED_LIT_META_PASS_INCLUDED
#define LAYERED_LIT_META_PASS_INCLUDED

// Lightmap baking only (URP 17.3 UniversalMetaPass.hlsl + LitMetaPass.hlsl): gives the
// lightmapper the composited albedo and emission, so baked bounce light and emissive surfaces
// match what the layers look like at runtime.

#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/MetaInput.hlsl"
#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/BRDF.hlsl"

struct LayeredMetaAttributes
{
    float4 positionOS : POSITION;
    float3 normalOS   : NORMAL;
    float2 uv0        : TEXCOORD0;
    float2 uv1        : TEXCOORD1;
    float2 uv2        : TEXCOORD2;
    DECLARE_LAYER_VERTEXCOLOR_ATTRIBUTE
};

struct LayeredMetaVaryings
{
    float4 positionCS : SV_POSITION;
    DECLARE_LAYER_UVS(0, 1, 5, 6, 7)
    DECLARE_LAYER_VERTEXCOLOR(2)
#ifdef EDITOR_VISUALIZATION
    float2 VizUV      : TEXCOORD3;
    float4 LightCoord : TEXCOORD4;
#endif
};

LayeredMetaVaryings LayeredVertexMeta(LayeredMetaAttributes input)
{
    LayeredMetaVaryings output = (LayeredMetaVaryings)0;
    output.positionCS = UnityMetaVertexPosition(input.positionOS.xyz, input.uv1, input.uv2);
    LayerUVs uvs = ComputeLayerUVs(input.uv0, input.uv1);
    PACK_LAYER_UVS(output, uvs);
    TRANSFER_LAYER_VERTEXCOLOR(input, output);
#ifdef EDITOR_VISUALIZATION
    UnityEditorVizData(input.positionOS.xyz, input.uv0, input.uv1, input.uv2, output.VizUV, output.LightCoord);
#endif
    return output;
}

half4 LayeredFragmentMeta(LayeredMetaVaryings input) : SV_Target
{
    LayerUVs uvs = (LayerUVs)0;
    UNPACK_LAYER_UVS(input, uvs)
    LayerSurface layers = EvaluateLayers(uvs, GET_LAYER_VERTEXCOLOR(input));
    LayeredAlphaClip(layers.albedoAlpha.a);

    half alpha = 1.0h;
    BRDFData brdfData;
    InitializeBRDFData(layers.albedoAlpha.rgb, layers.surface.x, half3(0.0h, 0.0h, 0.0h), layers.surface.z, alpha, brdfData);

    MetaInput metaInput = (MetaInput)0;
    metaInput.Albedo = brdfData.diffuse + brdfData.specular * brdfData.roughness * 0.5;
    metaInput.Emission = layers.emission;
#ifdef EDITOR_VISUALIZATION
    metaInput.VizUV = input.VizUV;
    metaInput.LightCoord = input.LightCoord;
#endif
    return UnityMetaFragment(metaInput);
}

#endif
