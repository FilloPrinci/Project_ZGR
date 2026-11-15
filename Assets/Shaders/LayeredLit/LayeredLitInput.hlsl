#ifndef LAYERED_LIT_INPUT_INCLUDED
#define LAYERED_LIT_INPUT_INCLUDED

// Shared by every pass of LayeredLit: material properties, per-layer sampling and the
// compositing of up to 5 PBR layers into a single surface. Lighting is evaluated once on the
// composited surface, so each extra layer only costs its own texture samples.
//
// Each layer above the base has a grayscale Mask Map: white applies the layer, black cuts it,
// grays apply it partially. The mask has its own tiling/UV set/scroll, independent of the
// layer's textures; in Relative mode it is also multiplied by the mask of the layer below.
//
// Mobile/ARM notes:
// - Layer and mask UVs (tiling, offset, scrolling) are computed per vertex and packed into as
//   few interpolators as the active keywords need, so fragment texture reads are not dependent
//   reads and disabled layers/masks cost no varyings bandwidth (it matters on tile-based GPUs).
// - Every optional map is behind a keyword: an unassigned texture is never sampled.
// - Each layer samples its PBR maps with its albedo sampler and all masks share one: 6 samplers
//   at most, under the limit of 16 once URP's shadow/lightmap/probe samplers (~8) are added.

#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Core.hlsl"
#include "Packages/com.unity.render-pipelines.core/ShaderLibrary/CommonMaterial.hlsl"

// ---------------------------------------------------------------------------------------------
// Keyword -> compile-time flags

#if defined(_LAYERS_5)
    #define LAYER_COUNT 5
#elif defined(_LAYERS_4)
    #define LAYER_COUNT 4
#elif defined(_LAYERS_3)
    #define LAYER_COUNT 3
#elif defined(_LAYERS_2)
    #define LAYER_COUNT 2
#else
    #define LAYER_COUNT 1
#endif

#if defined(_L1_NORMALMAP) || (LAYER_COUNT >= 2 && defined(_L2_NORMALMAP)) || (LAYER_COUNT >= 3 && defined(_L3_NORMALMAP)) \
    || (LAYER_COUNT >= 4 && defined(_L4_NORMALMAP)) || (LAYER_COUNT >= 5 && defined(_L5_NORMALMAP))
    #define LAYERED_HAS_NORMALMAP 1
#endif

#if defined(_L2_LAYERMASK) && LAYER_COUNT >= 2
    #define LAYERED_L2_USES_MASKMAP 1
#endif

#if defined(_L3_LAYERMASK) && LAYER_COUNT >= 3
    #define LAYERED_L3_USES_MASKMAP 1
#endif

#if defined(_L4_LAYERMASK) && LAYER_COUNT >= 4
    #define LAYERED_L4_USES_MASKMAP 1
#endif

#if defined(_L5_LAYERMASK) && LAYER_COUNT >= 5
    #define LAYERED_L5_USES_MASKMAP 1
#endif

#if defined(_VERTEXCOLOR_MASK) && LAYER_COUNT >= 2
    #define LAYERED_USES_VERTEXCOLOR 1
#endif

// ---------------------------------------------------------------------------------------------
// Material properties. The CBUFFER layout must not depend on keywords (SRP Batcher).

#define LAYER_PBR_PROPERTIES(L) \
    float4 L##_BaseMap_ST;      \
    float4 L##_ScrollSpeed;     \
    half4 L##_BaseColor;        \
    half4 L##_EmissionColor;    \
    half L##_Metallic;          \
    half L##_Smoothness;        \
    half L##_OcclusionStrength; \
    half L##_BumpScale;         \
    half L##_UVSet;

#define LAYER_BLEND_PROPERTIES(L) \
    float4 L##_MaskMap_ST;        \
    float4 L##_MaskScrollSpeed;   \
    half L##_MaskUVSet;           \
    half L##_BlendOp;             \
    half L##_NormalBlend;         \
    half L##_Opacity;             \
    half L##_MaskSource;          \
    half L##_MaskMode;            \
    half L##_MaskChannel;         \
    half L##_MaskInvert;          \
    half L##_MaskBlack;           \
    half L##_MaskWhite;           \
    half L##_AffectAlbedo;        \
    half L##_AffectSurface;       \
    half L##_AffectEmission;

CBUFFER_START(UnityPerMaterial)
    LAYER_PBR_PROPERTIES(_L1)
    LAYER_PBR_PROPERTIES(_L2)
    LAYER_PBR_PROPERTIES(_L3)
    LAYER_PBR_PROPERTIES(_L4)
    LAYER_PBR_PROPERTIES(_L5)
    LAYER_BLEND_PROPERTIES(_L2)
    LAYER_BLEND_PROPERTIES(_L3)
    LAYER_BLEND_PROPERTIES(_L4)
    LAYER_BLEND_PROPERTIES(_L5)
    half _Cutoff;
CBUFFER_END

// Masks share one inline sampler: a sampler per mask would exceed the 16 samplers allowed with
// 5 layers once URP's are added. Their import Wrap/Filter settings are therefore ignored.
SAMPLER(sampler_trilinear_repeat);

TEXTURE2D(_L1_BaseMap); SAMPLER(sampler_L1_BaseMap);
TEXTURE2D(_L1_SurfaceMap);
TEXTURE2D(_L1_BumpMap);
TEXTURE2D(_L1_EmissionMap);

TEXTURE2D(_L2_BaseMap); SAMPLER(sampler_L2_BaseMap);
TEXTURE2D(_L2_SurfaceMap);
TEXTURE2D(_L2_BumpMap);
TEXTURE2D(_L2_EmissionMap);
TEXTURE2D(_L2_MaskMap);

TEXTURE2D(_L3_BaseMap); SAMPLER(sampler_L3_BaseMap);
TEXTURE2D(_L3_SurfaceMap);
TEXTURE2D(_L3_BumpMap);
TEXTURE2D(_L3_EmissionMap);
TEXTURE2D(_L3_MaskMap);

TEXTURE2D(_L4_BaseMap); SAMPLER(sampler_L4_BaseMap);
TEXTURE2D(_L4_SurfaceMap);
TEXTURE2D(_L4_BumpMap);
TEXTURE2D(_L4_EmissionMap);
TEXTURE2D(_L4_MaskMap);

TEXTURE2D(_L5_BaseMap); SAMPLER(sampler_L5_BaseMap);
TEXTURE2D(_L5_SurfaceMap);
TEXTURE2D(_L5_BumpMap);
TEXTURE2D(_L5_EmissionMap);
TEXTURE2D(_L5_MaskMap);

// ---------------------------------------------------------------------------------------------
// UVs: computed in the vertex stage and packed as
//   uvA: layer 1 (xy), layer 2 (zw)        - zw only with 2+ layers
//   uvB: layer 3 (xy), layer 2 mask (zw)   - only with 3+ layers or a layer 2 mask
//   uvC: layer 4 (xy), layer 3 mask (zw)   - only with 4+ layers or a layer 3 mask
//   uvD: layer 5 (xy), layer 4 mask (zw)   - only with 5 layers or a layer 4 mask
//   uvE: layer 5 mask (xy)                 - only with a layer 5 mask

struct LayerUVs
{
    float2 l1;
    float2 l2;
    float2 l3;
    float2 l4;
    float2 l5;
    float2 mask2;
    float2 mask3;
    float2 mask4;
    float2 mask5;
};

float2 ComputeLayerUV(float2 uv0, float2 uv1, half uvSet, float4 st, float4 scrollSpeed)
{
    float2 uv = uvSet > 0.5 ? uv1 : uv0;
    // frac keeps the offset small so precision doesn't degrade the longer the game runs.
    return uv * st.xy + st.zw + frac(scrollSpeed.xy * _Time.y);
}

#define COMPUTE_LAYER_UV(L, uv0, uv1) ComputeLayerUV(uv0, uv1, _##L##_UVSet, _##L##_BaseMap_ST, _##L##_ScrollSpeed)
#define COMPUTE_MASK_UV(L, uv0, uv1) ComputeLayerUV(uv0, uv1, _##L##_MaskUVSet, _##L##_MaskMap_ST, _##L##_MaskScrollSpeed)

LayerUVs ComputeLayerUVs(float2 uv0, float2 uv1)
{
    LayerUVs uvs = (LayerUVs)0;
    uvs.l1 = COMPUTE_LAYER_UV(L1, uv0, uv1);
#if LAYER_COUNT >= 2
    uvs.l2 = COMPUTE_LAYER_UV(L2, uv0, uv1);
#endif
#if LAYER_COUNT >= 3
    uvs.l3 = COMPUTE_LAYER_UV(L3, uv0, uv1);
#endif
#if LAYER_COUNT >= 4
    uvs.l4 = COMPUTE_LAYER_UV(L4, uv0, uv1);
#endif
#if LAYER_COUNT >= 5
    uvs.l5 = COMPUTE_LAYER_UV(L5, uv0, uv1);
#endif
#if defined(LAYERED_L2_USES_MASKMAP)
    uvs.mask2 = COMPUTE_MASK_UV(L2, uv0, uv1);
#endif
#if defined(LAYERED_L3_USES_MASKMAP)
    uvs.mask3 = COMPUTE_MASK_UV(L3, uv0, uv1);
#endif
#if defined(LAYERED_L4_USES_MASKMAP)
    uvs.mask4 = COMPUTE_MASK_UV(L4, uv0, uv1);
#endif
#if defined(LAYERED_L5_USES_MASKMAP)
    uvs.mask5 = COMPUTE_MASK_UV(L5, uv0, uv1);
#endif
    return uvs;
}

#if LAYER_COUNT >= 2
    #define LAYER_UVA_TYPE float4
#else
    #define LAYER_UVA_TYPE float2
#endif

// Only the interpolators the active keywords need are declared on the varyings struct.
#if LAYER_COUNT >= 3 || defined(LAYERED_L2_USES_MASKMAP)
    #define DECLARE_LAYER_UVB(index) float4 uvB : TEXCOORD##index;
    #define PACK_LAYER_UVB(output, uvs) output.uvB = float4(uvs.l3, uvs.mask2);
    #define UNPACK_LAYER_UVB(input, uvs) uvs.l3 = input.uvB.xy; uvs.mask2 = input.uvB.zw;
#else
    #define DECLARE_LAYER_UVB(index)
    #define PACK_LAYER_UVB(output, uvs)
    #define UNPACK_LAYER_UVB(input, uvs)
#endif

#if LAYER_COUNT >= 4 || defined(LAYERED_L3_USES_MASKMAP)
    #define DECLARE_LAYER_UVC(index) float4 uvC : TEXCOORD##index;
    #define PACK_LAYER_UVC(output, uvs) output.uvC = float4(uvs.l4, uvs.mask3);
    #define UNPACK_LAYER_UVC(input, uvs) uvs.l4 = input.uvC.xy; uvs.mask3 = input.uvC.zw;
#else
    #define DECLARE_LAYER_UVC(index)
    #define PACK_LAYER_UVC(output, uvs)
    #define UNPACK_LAYER_UVC(input, uvs)
#endif

#if LAYER_COUNT >= 5 || defined(LAYERED_L4_USES_MASKMAP)
    #define DECLARE_LAYER_UVD(index) float4 uvD : TEXCOORD##index;
    #define PACK_LAYER_UVD(output, uvs) output.uvD = float4(uvs.l5, uvs.mask4);
    #define UNPACK_LAYER_UVD(input, uvs) uvs.l5 = input.uvD.xy; uvs.mask4 = input.uvD.zw;
#else
    #define DECLARE_LAYER_UVD(index)
    #define PACK_LAYER_UVD(output, uvs)
    #define UNPACK_LAYER_UVD(input, uvs)
#endif

#if defined(LAYERED_L5_USES_MASKMAP)
    #define DECLARE_LAYER_UVE(index) float2 uvE : TEXCOORD##index;
    #define PACK_LAYER_UVE(output, uvs) output.uvE = uvs.mask5;
    #define UNPACK_LAYER_UVE(input, uvs) uvs.mask5 = input.uvE;
#else
    #define DECLARE_LAYER_UVE(index)
    #define PACK_LAYER_UVE(output, uvs)
    #define UNPACK_LAYER_UVE(input, uvs)
#endif

#define DECLARE_LAYER_UVS(indexA, indexB, indexC, indexD, indexE) LAYER_UVA_TYPE uvA : TEXCOORD##indexA; \
    DECLARE_LAYER_UVB(indexB) DECLARE_LAYER_UVC(indexC) DECLARE_LAYER_UVD(indexD) DECLARE_LAYER_UVE(indexE)

LAYER_UVA_TYPE PackLayerUVA(LayerUVs uvs)
{
#if LAYER_COUNT >= 2
    return float4(uvs.l1, uvs.l2);
#else
    return uvs.l1;
#endif
}

#if LAYER_COUNT >= 2
    #define UNPACK_LAYER_UVA(input, uvs) uvs.l1 = input.uvA.xy; uvs.l2 = input.uvA.zw;
#else
    #define UNPACK_LAYER_UVA(input, uvs) uvs.l1 = input.uvA;
#endif

// Statement macros: PACK_LAYER_UVS(output, uvs); in the vertex stage,
// LayerUVs uvs = (LayerUVs)0; UNPACK_LAYER_UVS(input, uvs); in the fragment stage.
#define PACK_LAYER_UVS(output, uvs) output.uvA = PackLayerUVA(uvs); \
    PACK_LAYER_UVB(output, uvs) PACK_LAYER_UVC(output, uvs) PACK_LAYER_UVD(output, uvs) PACK_LAYER_UVE(output, uvs)
#define UNPACK_LAYER_UVS(input, uvs) UNPACK_LAYER_UVA(input, uvs) \
    UNPACK_LAYER_UVB(input, uvs) UNPACK_LAYER_UVC(input, uvs) UNPACK_LAYER_UVD(input, uvs) UNPACK_LAYER_UVE(input, uvs)

#if defined(LAYERED_USES_VERTEXCOLOR)
    #define DECLARE_LAYER_VERTEXCOLOR(index) half4 color : TEXCOORD##index;
    #define DECLARE_LAYER_VERTEXCOLOR_ATTRIBUTE half4 color : COLOR;
    #define TRANSFER_LAYER_VERTEXCOLOR(input, output) output.color = input.color;
    #define GET_LAYER_VERTEXCOLOR(input) input.color
#else
    #define DECLARE_LAYER_VERTEXCOLOR(index)
    #define DECLARE_LAYER_VERTEXCOLOR_ATTRIBUTE
    #define TRANSFER_LAYER_VERTEXCOLOR(input, output)
    #define GET_LAYER_VERTEXCOLOR(input) half4(1.0h, 1.0h, 1.0h, 1.0h)
#endif

// ---------------------------------------------------------------------------------------------
// Layer sampling

struct LayerSurface
{
    half4 albedoAlpha; // rgb: albedo, a: alpha
    half3 surface;     // x: metallic, y: occlusion, z: smoothness
    half3 normalTS;
    half3 emission;
};

// The has* flags are compile-time constants, so the branches on them are stripped.
LayerSurface SampleLayer(float2 uv, TEXTURE2D_PARAM(baseMap, samplerLayer),
    TEXTURE2D(surfaceMap), TEXTURE2D(bumpMap), TEXTURE2D(emissionMap),
    half4 baseColor, half metallic, half smoothness, half occlusionStrength, half bumpScale, half4 emissionColor,
    bool hasSurfaceMap, bool hasNormalMap, bool hasEmission, bool hasEmissionMap)
{
    LayerSurface layer;
    layer.albedoAlpha = SAMPLE_TEXTURE2D(baseMap, samplerLayer, uv) * baseColor;

    // Surface map, baked in the editor from separate maps: R metallic, G occlusion, A smoothness.
    // Metallic and Smoothness become multipliers of the map when one is assigned.
    // Plain ifs, not ?: - HLSL evaluates both sides of a ternary.
    half4 surfaceMapValue = half4(1.0h, 1.0h, 1.0h, 1.0h);
    if (hasSurfaceMap)
    {
        surfaceMapValue = SAMPLE_TEXTURE2D(surfaceMap, samplerLayer, uv);
    }
    layer.surface = half3(surfaceMapValue.r * metallic, LerpWhiteTo(surfaceMapValue.g, occlusionStrength), surfaceMapValue.a * smoothness);

    layer.normalTS = half3(0.0h, 0.0h, 1.0h);
    if (hasNormalMap)
    {
        layer.normalTS = UnpackNormalScale(SAMPLE_TEXTURE2D(bumpMap, samplerLayer, uv), bumpScale);
    }

    layer.emission = 0;
    if (hasEmission)
    {
        layer.emission = emissionColor.rgb;
        if (hasEmissionMap)
        {
            layer.emission *= SAMPLE_TEXTURE2D(emissionMap, samplerLayer, uv).rgb;
        }
    }
    return layer;
}

#if defined(_L1_SURFACEMAP)
    #define L1_HAS_SURFACEMAP true
#else
    #define L1_HAS_SURFACEMAP false
#endif
#if defined(_L1_NORMALMAP)
    #define L1_HAS_NORMALMAP true
#else
    #define L1_HAS_NORMALMAP false
#endif
#if defined(_L1_EMISSION)
    #define L1_HAS_EMISSION true
#else
    #define L1_HAS_EMISSION false
#endif
#if defined(_L1_EMISSIONMAP)
    #define L1_HAS_EMISSIONMAP true
#else
    #define L1_HAS_EMISSIONMAP false
#endif

#if defined(_L2_SURFACEMAP)
    #define L2_HAS_SURFACEMAP true
#else
    #define L2_HAS_SURFACEMAP false
#endif
#if defined(_L2_NORMALMAP)
    #define L2_HAS_NORMALMAP true
#else
    #define L2_HAS_NORMALMAP false
#endif
#if defined(_L2_EMISSION)
    #define L2_HAS_EMISSION true
#else
    #define L2_HAS_EMISSION false
#endif
#if defined(_L2_EMISSIONMAP)
    #define L2_HAS_EMISSIONMAP true
#else
    #define L2_HAS_EMISSIONMAP false
#endif

#if defined(_L3_SURFACEMAP)
    #define L3_HAS_SURFACEMAP true
#else
    #define L3_HAS_SURFACEMAP false
#endif
#if defined(_L3_NORMALMAP)
    #define L3_HAS_NORMALMAP true
#else
    #define L3_HAS_NORMALMAP false
#endif
#if defined(_L3_EMISSION)
    #define L3_HAS_EMISSION true
#else
    #define L3_HAS_EMISSION false
#endif
#if defined(_L3_EMISSIONMAP)
    #define L3_HAS_EMISSIONMAP true
#else
    #define L3_HAS_EMISSIONMAP false
#endif

#if defined(_L4_SURFACEMAP)
    #define L4_HAS_SURFACEMAP true
#else
    #define L4_HAS_SURFACEMAP false
#endif
#if defined(_L4_NORMALMAP)
    #define L4_HAS_NORMALMAP true
#else
    #define L4_HAS_NORMALMAP false
#endif
#if defined(_L4_EMISSION)
    #define L4_HAS_EMISSION true
#else
    #define L4_HAS_EMISSION false
#endif
#if defined(_L4_EMISSIONMAP)
    #define L4_HAS_EMISSIONMAP true
#else
    #define L4_HAS_EMISSIONMAP false
#endif

#if defined(_L5_SURFACEMAP)
    #define L5_HAS_SURFACEMAP true
#else
    #define L5_HAS_SURFACEMAP false
#endif
#if defined(_L5_NORMALMAP)
    #define L5_HAS_NORMALMAP true
#else
    #define L5_HAS_NORMALMAP false
#endif
#if defined(_L5_EMISSION)
    #define L5_HAS_EMISSION true
#else
    #define L5_HAS_EMISSION false
#endif
#if defined(_L5_EMISSIONMAP)
    #define L5_HAS_EMISSIONMAP true
#else
    #define L5_HAS_EMISSIONMAP false
#endif

#if defined(LAYERED_L2_USES_MASKMAP)
    #define L2_USES_MASKMAP true
#else
    #define L2_USES_MASKMAP false
#endif
#if defined(LAYERED_L3_USES_MASKMAP)
    #define L3_USES_MASKMAP true
#else
    #define L3_USES_MASKMAP false
#endif
#if defined(LAYERED_L4_USES_MASKMAP)
    #define L4_USES_MASKMAP true
#else
    #define L4_USES_MASKMAP false
#endif
#if defined(LAYERED_L5_USES_MASKMAP)
    #define L5_USES_MASKMAP true
#else
    #define L5_USES_MASKMAP false
#endif

#define SAMPLE_LAYER(L, uv) SampleLayer(uv, TEXTURE2D_ARGS(_##L##_BaseMap, sampler_##L##_BaseMap), \
    _##L##_SurfaceMap, _##L##_BumpMap, _##L##_EmissionMap, \
    _##L##_BaseColor, _##L##_Metallic, _##L##_Smoothness, _##L##_OcclusionStrength, _##L##_BumpScale, _##L##_EmissionColor, \
    L##_HAS_SURFACEMAP, L##_HAS_NORMALMAP, L##_HAS_EMISSION, L##_HAS_EMISSIONMAP)

// ---------------------------------------------------------------------------------------------
// Compositing

// Must match LayeredLitGUI.BlendOp.
#define BLENDOP_NORMAL     0
#define BLENDOP_ADD        1
#define BLENDOP_SUBTRACT   2
#define BLENDOP_MULTIPLY   3
#define BLENDOP_SCREEN     4
#define BLENDOP_OVERLAY    5
#define BLENDOP_MIN        6
#define BLENDOP_MAX        7
#define BLENDOP_DIFFERENCE 8

// Must match LayeredLitGUI.NormalBlend.
#define NORMALBLEND_REPLACE 0
#define NORMALBLEND_DETAIL  1
#define NORMALBLEND_IGNORE  2

// Must match LayeredLitGUI.MaskSource.
#define MASKSOURCE_NONE         0
#define MASKSOURCE_MASKMAP      1
#define MASKSOURCE_VERTEXCOLOR  2
#define MASKSOURCE_ALBEDOALPHA  3

// a: what is below, b: the layer. The op is a material constant, so the branch is uniform
// across the draw call and cheap on every GPU.
half4 ApplyBlendOp(half4 a, half4 b, int op)
{
    if (op == BLENDOP_ADD)        return a + b;
    if (op == BLENDOP_SUBTRACT)   return a - b;
    if (op == BLENDOP_MULTIPLY)   return a * b;
    if (op == BLENDOP_SCREEN)     return a + b - a * b;
    if (op == BLENDOP_OVERLAY)    return lerp(2.0h * a * b, 1.0h - 2.0h * (1.0h - a) * (1.0h - b), step(0.5h, a));
    if (op == BLENDOP_MIN)        return min(a, b);
    if (op == BLENDOP_MAX)        return max(a, b);
    if (op == BLENDOP_DIFFERENCE) return abs(a - b);
    return b;
}

// Normals can't be added or multiplied like colors: Replace lerps towards the layer's normal,
// Detail adds the layer's bumps on top of the ones below (Reoriented Normal Mapping).
half3 ApplyNormalBlend(half3 below, half3 layer, half weight, int mode)
{
    if (mode == NORMALBLEND_REPLACE)
    {
        return normalize(lerp(below, layer, weight));
    }
    if (mode == NORMALBLEND_DETAIL)
    {
        half3 detail = normalize(half3(layer.xy * weight, layer.z));
        return BlendNormalRNM(below, detail);
    }
    return below;
}

// The layer's own mask, before chaining and opacity. maskValue: its grayscale Mask Map (white =
// layer applied, black = cut), already sampled - 1 when the layer has none.
half LayerOwnMask(half maskValue, half4 vertexColor, half albedoAlpha,
    half source, half channel, half invert, half black, half white)
{
    int maskSource = (int)source;
    half mask = 1.0h;
    if (maskSource != MASKSOURCE_NONE)
    {
        if (maskSource == MASKSOURCE_MASKMAP)
        {
            mask = maskValue;
        }
        else if (maskSource == MASKSOURCE_ALBEDOALPHA)
        {
            mask = albedoAlpha;
        }
        else
        {
            int c = (int)channel;
            mask = dot(vertexColor, half4(c == 0, c == 1, c == 2, c == 3));
        }
        mask = invert > 0.5h ? 1.0h - mask : mask;
        // Levels: black/white points sharpen or soften the transition.
        mask = saturate((mask - black) / max(white - black, 0.001h));
    }
    return mask;
}

void CompositeLayer(inout LayerSurface result, LayerSurface layer, half weight,
    half blendOp, half normalBlend, half affectAlbedo, half affectSurface, half affectEmission)
{
    int op = (int)blendOp;

    half4 albedoAlpha = saturate(ApplyBlendOp(result.albedoAlpha, layer.albedoAlpha, op));
    result.albedoAlpha = lerp(result.albedoAlpha, albedoAlpha, weight * affectAlbedo);

    half3 surface = saturate(ApplyBlendOp(half4(result.surface, 0.0h), half4(layer.surface, 0.0h), op).xyz);
    result.surface = lerp(result.surface, surface, weight * affectSurface);

    // HDR: only clamped from below, Screen/Overlay assume [0,1] values and can look odd here.
    half3 emission = max(ApplyBlendOp(half4(result.emission, 0.0h), half4(layer.emission, 0.0h), op).xyz, 0.0h);
    result.emission = lerp(result.emission, emission, weight * affectEmission);

#if defined(LAYERED_HAS_NORMALMAP)
    result.normalTS = ApplyNormalBlend(result.normalTS, layer.normalTS, weight, (int)normalBlend);
#endif
}

#define LAYER_OWN_MASK(L, layer, maskValue, vertexColor) \
    LayerOwnMask(maskValue, vertexColor, layer.albedoAlpha.a, _##L##_MaskSource, _##L##_MaskChannel, \
        _##L##_MaskInvert, _##L##_MaskBlack, _##L##_MaskWhite)

// mask: the layer's chained mask. Opacity is applied here only, so it fades this layer without
// fading the layers above it.
#define COMPOSITE_LAYER(L, result, layer, mask) \
    CompositeLayer(result, layer, mask * _##L##_Opacity, \
        _##L##_BlendOp, _##L##_NormalBlend, _##L##_AffectAlbedo, _##L##_AffectSurface, _##L##_AffectEmission)

// Grayscale masks: only R is read. 1 when the layer has no Mask Map.
half SampleLayerMaskMap(TEXTURE2D_PARAM(maskMap, samplerMask), float2 uv, bool usesMaskMap)
{
    half value = 1.0h;
    if (usesMaskMap)
    {
        value = SAMPLE_TEXTURE2D(maskMap, samplerMask, uv).r;
    }
    return value;
}

// Statement macro. mask: in, the effective mask of the layer below (1 below layer 2); out, this
// layer's. Mask Mode Relative (0) multiplies the layer's own mask by the one below, so it only
// shows where the previous layer does; Absolute (1) uses its own mask only. For layer 2 the two
// modes are the same, layer 1 counting as a full white mask.
#define EVALUATE_LAYER(L, result, uvLayer, uvMask, vertexColor, mask) \
    { \
        LayerSurface layer = SAMPLE_LAYER(L, uvLayer); \
        half maskValue = SampleLayerMaskMap(TEXTURE2D_ARGS(_##L##_MaskMap, sampler_trilinear_repeat), uvMask, L##_USES_MASKMAP); \
        mask = LAYER_OWN_MASK(L, layer, maskValue, vertexColor) * lerp(mask, 1.0h, _##L##_MaskMode); \
        COMPOSITE_LAYER(L, result, layer, mask); \
    }

LayerSurface EvaluateLayers(LayerUVs uvs, half4 vertexColor)
{
    LayerSurface result = SAMPLE_LAYER(L1, uvs.l1);
    half mask = 1.0h;

#if LAYER_COUNT >= 2
    EVALUATE_LAYER(L2, result, uvs.l2, uvs.mask2, vertexColor, mask)
#endif
#if LAYER_COUNT >= 3
    EVALUATE_LAYER(L3, result, uvs.l3, uvs.mask3, vertexColor, mask)
#endif
#if LAYER_COUNT >= 4
    EVALUATE_LAYER(L4, result, uvs.l4, uvs.mask4, vertexColor, mask)
#endif
#if LAYER_COUNT >= 5
    EVALUATE_LAYER(L5, result, uvs.l5, uvs.mask5, vertexColor, mask)
#endif

    return result;
}

void LayeredAlphaClip(half alpha)
{
#if defined(_ALPHATEST_ON)
    clip(alpha - _Cutoff);
#endif
}

#endif
