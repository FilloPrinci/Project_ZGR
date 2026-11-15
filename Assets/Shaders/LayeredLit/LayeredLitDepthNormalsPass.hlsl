#ifndef LAYERED_LIT_DEPTH_NORMALS_PASS_INCLUDED
#define LAYERED_LIT_DEPTH_NORMALS_PASS_INCLUDED

// URP 17.3 LitDepthNormalsPass.hlsl with the composited normal, so SSAO and decals see the same
// bumps as the forward pass.

#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Lighting.hlsl"

#if defined(LOD_FADE_CROSSFADE)
    #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/LODCrossFade.hlsl"
#endif

// UVs are needed for normal maps, and for the alpha when clipping.
#if defined(_ALPHATEST_ON) || defined(LAYERED_HAS_NORMALMAP)
    #define LAYERED_DEPTH_NORMALS_REQUIRES_UV 1
#endif

struct LayeredDepthNormalsAttributes
{
    float4 positionOS : POSITION;
    float4 tangentOS  : TANGENT;
    float2 texcoord   : TEXCOORD0;
    float2 texcoord1  : TEXCOORD1;
    float3 normal     : NORMAL;
    DECLARE_LAYER_VERTEXCOLOR_ATTRIBUTE
    UNITY_VERTEX_INPUT_INSTANCE_ID
};

struct LayeredDepthNormalsVaryings
{
    float4 positionCS : SV_POSITION;
#if defined(LAYERED_DEPTH_NORMALS_REQUIRES_UV)
    DECLARE_LAYER_UVS(0, 1, 5, 6, 7)
    DECLARE_LAYER_VERTEXCOLOR(3)
#endif
    half3 normalWS : TEXCOORD2;
#if defined(LAYERED_HAS_NORMALMAP)
    half4 tangentWS : TEXCOORD4; // xyz: tangent, w: sign
#endif
    UNITY_VERTEX_INPUT_INSTANCE_ID
    UNITY_VERTEX_OUTPUT_STEREO
};

LayeredDepthNormalsVaryings LayeredDepthNormalsVertex(LayeredDepthNormalsAttributes input)
{
    LayeredDepthNormalsVaryings output = (LayeredDepthNormalsVaryings)0;
    UNITY_SETUP_INSTANCE_ID(input);
    UNITY_TRANSFER_INSTANCE_ID(input, output);
    UNITY_INITIALIZE_VERTEX_OUTPUT_STEREO(output);

#if defined(LAYERED_DEPTH_NORMALS_REQUIRES_UV)
    LayerUVs uvs = ComputeLayerUVs(input.texcoord, input.texcoord1);
    PACK_LAYER_UVS(output, uvs);
    TRANSFER_LAYER_VERTEXCOLOR(input, output);
#endif

    output.positionCS = TransformObjectToHClip(input.positionOS.xyz);

    VertexNormalInputs normalInput = GetVertexNormalInputs(input.normal, input.tangentOS);
    output.normalWS = half3(normalInput.normalWS);
#if defined(LAYERED_HAS_NORMALMAP)
    float sign = input.tangentOS.w * float(GetOddNegativeScale());
    output.tangentWS = half4(normalInput.tangentWS.xyz, sign);
#endif

    return output;
}

void LayeredDepthNormalsFragment(
    LayeredDepthNormalsVaryings input
    , out half4 outNormalWS : SV_Target0
#ifdef _WRITE_RENDERING_LAYERS
    , out uint outRenderingLayers : SV_Target1
#endif
)
{
    UNITY_SETUP_INSTANCE_ID(input);
    UNITY_SETUP_STEREO_EYE_INDEX_POST_VERTEX(input);

#if defined(LAYERED_DEPTH_NORMALS_REQUIRES_UV)
    LayerUVs uvs = (LayerUVs)0;
    UNPACK_LAYER_UVS(input, uvs)
    LayerSurface layers = EvaluateLayers(uvs, GET_LAYER_VERTEXCOLOR(input));
    LayeredAlphaClip(layers.albedoAlpha.a);
#endif

#if defined(LOD_FADE_CROSSFADE)
    LODFadeCrossFade(input.positionCS);
#endif

#if defined(LAYERED_HAS_NORMALMAP)
    float sgn = input.tangentWS.w;
    float3 bitangent = sgn * cross(input.normalWS.xyz, input.tangentWS.xyz);
    float3 normalWS = TransformTangentToWorld(layers.normalTS, half3x3(input.tangentWS.xyz, bitangent.xyz, input.normalWS.xyz));
#else
    float3 normalWS = input.normalWS;
#endif

#if defined(_GBUFFER_NORMALS_OCT)
    float2 octNormalWS = PackNormalOctQuadEncode(normalize(normalWS));
    float2 remappedOctNormalWS = saturate(octNormalWS * 0.5 + 0.5);
    outNormalWS = half4(PackFloat2To888(remappedOctNormalWS), 0.0);
#else
    outNormalWS = half4(NormalizeNormalPerPixel(normalWS), 0.0);
#endif

#ifdef _WRITE_RENDERING_LAYERS
    outRenderingLayers = EncodeMeshRenderingLayer();
#endif
}

#endif
