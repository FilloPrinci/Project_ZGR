#ifndef LAYERED_LIT_DEPTH_PASSES_INCLUDED
#define LAYERED_LIT_DEPTH_PASSES_INCLUDED

// ShadowCaster and DepthOnly (URP 17.3 ShadowCasterPass.hlsl / DepthOnlyPass.hlsl). Without
// alpha clipping they only transform positions; with it, they composite the layers' alpha so
// the cut-out matches the forward pass.

#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Shadows.hlsl"

#if defined(LOD_FADE_CROSSFADE)
    #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/LODCrossFade.hlsl"
#endif

// Set by URP while rendering shadow maps.
float3 _LightDirection;
float3 _LightPosition;

struct LayeredDepthAttributes
{
    float4 positionOS : POSITION;
    float3 normalOS   : NORMAL;
    float2 texcoord   : TEXCOORD0;
    float2 texcoord1  : TEXCOORD1;
    DECLARE_LAYER_VERTEXCOLOR_ATTRIBUTE
    UNITY_VERTEX_INPUT_INSTANCE_ID
};

struct LayeredDepthVaryings
{
#if defined(_ALPHATEST_ON)
    DECLARE_LAYER_UVS(0, 1, 3, 4, 5)
    DECLARE_LAYER_VERTEXCOLOR(2)
#endif
    float4 positionCS : SV_POSITION;
    UNITY_VERTEX_INPUT_INSTANCE_ID
    UNITY_VERTEX_OUTPUT_STEREO
};

void TransferLayeredDepthData(LayeredDepthAttributes input, inout LayeredDepthVaryings output)
{
#if defined(_ALPHATEST_ON)
    LayerUVs uvs = ComputeLayerUVs(input.texcoord, input.texcoord1);
    PACK_LAYER_UVS(output, uvs);
    TRANSFER_LAYER_VERTEXCOLOR(input, output);
#endif
}

void LayeredDepthClip(LayeredDepthVaryings input)
{
#if defined(_ALPHATEST_ON)
    LayerUVs uvs = (LayerUVs)0;
    UNPACK_LAYER_UVS(input, uvs)
    LayerSurface layers = EvaluateLayers(uvs, GET_LAYER_VERTEXCOLOR(input));
    LayeredAlphaClip(layers.albedoAlpha.a);
#endif

#if defined(LOD_FADE_CROSSFADE)
    LODFadeCrossFade(input.positionCS);
#endif
}

float4 GetLayeredShadowPositionHClip(LayeredDepthAttributes input)
{
    float3 positionWS = TransformObjectToWorld(input.positionOS.xyz);
    float3 normalWS = TransformObjectToWorldNormal(input.normalOS);

#if _CASTING_PUNCTUAL_LIGHT_SHADOW
    float3 lightDirectionWS = normalize(_LightPosition - positionWS);
#else
    float3 lightDirectionWS = _LightDirection;
#endif

    float4 positionCS = TransformWorldToHClip(ApplyShadowBias(positionWS, normalWS, lightDirectionWS));
    return ApplyShadowClamping(positionCS);
}

LayeredDepthVaryings LayeredShadowPassVertex(LayeredDepthAttributes input)
{
    LayeredDepthVaryings output = (LayeredDepthVaryings)0;
    UNITY_SETUP_INSTANCE_ID(input);
    UNITY_TRANSFER_INSTANCE_ID(input, output);
    TransferLayeredDepthData(input, output);
    output.positionCS = GetLayeredShadowPositionHClip(input);
    return output;
}

half4 LayeredShadowPassFragment(LayeredDepthVaryings input) : SV_TARGET
{
    UNITY_SETUP_INSTANCE_ID(input);
    LayeredDepthClip(input);
    return 0;
}

LayeredDepthVaryings LayeredDepthOnlyVertex(LayeredDepthAttributes input)
{
    LayeredDepthVaryings output = (LayeredDepthVaryings)0;
    UNITY_SETUP_INSTANCE_ID(input);
    UNITY_TRANSFER_INSTANCE_ID(input, output);
    UNITY_INITIALIZE_VERTEX_OUTPUT_STEREO(output);
    TransferLayeredDepthData(input, output);
    output.positionCS = TransformObjectToHClip(input.positionOS.xyz);
    return output;
}

half LayeredDepthOnlyFragment(LayeredDepthVaryings input) : SV_TARGET
{
    UNITY_SETUP_INSTANCE_ID(input);
    UNITY_SETUP_STEREO_EYE_INDEX_POST_VERTEX(input);
    LayeredDepthClip(input);
    return input.positionCS.z;
}

#endif
