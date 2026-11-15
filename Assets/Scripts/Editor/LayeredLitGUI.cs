using System;
using UnityEditor;
using UnityEngine;
using UnityEngine.Rendering;

// Inspector for "ZGR/Layered Lit": shows only the active layers (1-5) with Add / Remove /
// Move buttons, and derives every shader keyword from the material properties in
// ValidateMaterial, so unassigned maps and unused layers are always compiled out.
public class LayeredLitGUI : ShaderGUI
{
    public const int MaxLayers = 5;

    // Values must match the defines in LayeredLitInput.hlsl.
    public enum BlendOp { Normal, Add, Subtract, Multiply, Screen, Overlay, Min, Max, Difference }
    public enum NormalBlend { Replace, Detail, Ignore }
    public enum MaskSource { None, MaskMap, VertexColor, AlbedoAlpha }
    public enum MaskMode { Relative, Absolute }
    public enum MaskChannel { R, G, B, A }
    public enum UVSet { UV0, UV1 }

    // Above this many layer textures GLES3 devices with 16 texture units (common on Mali) can run
    // out once URP adds shadow maps, lightmaps, reflection probes and SSAO. Vulkan/Metal are fine.
    private const int Gles3TextureBudget = 10;

    private static readonly string[] PbrProperties =
    {
        "BaseMap", "BaseColor", "SurfaceMap", "Metallic", "Smoothness", "OcclusionStrength", "BumpMap", "BumpScale",
        "Emission", "EmissionColor", "EmissionMap", "UVSet", "ScrollSpeed",
    };

    private static readonly string[] BlendProperties =
    {
        "BlendOp", "NormalBlend", "Opacity", "MaskSource", "MaskMode", "MaskMap", "MaskUVSet", "MaskScrollSpeed", "MaskChannel",
        "MaskInvert", "MaskBlack", "MaskWhite", "AffectAlbedo", "AffectSurface", "AffectEmission",
    };

    private static readonly GUIContent AlbedoLabel = new GUIContent("Albedo", "Albedo (RGB) and alpha (A).");
    private static readonly GUIContent MetallicMapLabel = new GUIContent("Metallic Map", "Grayscale (R is read). The Metallic slider multiplies it.");
    private static readonly GUIContent SmoothnessMapLabel = new GUIContent("Smoothness Map", "Grayscale (R is read). The Smoothness slider multiplies it.");
    private static readonly GUIContent OcclusionMapLabel = new GUIContent("Occlusion Map", "Grayscale (R is read).");
    private static readonly GUIContent BakedSurfaceMapLabel = new GUIContent("Packed (generated)", "Baked from the maps above: R Metallic, G Occlusion, A Smoothness. The only one sampled at runtime and included in the build.");
    private static readonly GUIContent NormalLabel = new GUIContent("Normal Map");
    private static readonly GUIContent EmissionMapLabel = new GUIContent("Emission Map");
    private static readonly GUIContent MaskMapLabel = new GUIContent("Mask Map", "Grayscale (R is read): white applies the layer, black cuts it, grays apply it partially. Without a map the layer covers everything. It is multiplied by the mask of the layer below.");

    private MaterialEditor materialEditor;
    private MaterialProperty[] properties;

    private string P(int layer, string name) => $"_L{layer}_{name}";

    private MaterialProperty Prop(string name) => FindProperty(name, properties);

    public override void OnGUI(MaterialEditor editor, MaterialProperty[] props)
    {
        materialEditor = editor;
        properties = props;

        MaterialProperty layerCountProp = Prop("_LayerCount");
        int layerCount = Mathf.Clamp((int)layerCountProp.floatValue, 1, MaxLayers);

        DrawLayersHeader(layerCountProp, layerCount);

        for (int layer = 1; layer <= layerCount; layer++)
        {
            if (DrawLayer(layer, layerCount))
            {
                // The layer list changed under us: stop drawing this (now stale) frame.
                GUIUtility.ExitGUI();
            }
        }

        DrawSurfaceOptions();
        DrawTextureBudget(layerCount);
        DrawAdvancedOptions(layerCount);
    }

    public override void ValidateMaterial(Material material)
    {
        SetupMaterial(material);
    }

    public override void AssignNewShaderToMaterial(Material material, Shader oldShader, Shader newShader)
    {
        // Read the old values before the base call resets properties the new shader doesn't have.
        Texture baseMap = material.HasProperty("_BaseMap") ? material.GetTexture("_BaseMap") : null;
        Color baseColor = material.HasProperty("_BaseColor") ? material.GetColor("_BaseColor") : Color.white;
        Texture bumpMap = material.HasProperty("_BumpMap") ? material.GetTexture("_BumpMap") : null;
        Texture emissionMap = material.HasProperty("_EmissionMap") ? material.GetTexture("_EmissionMap") : null;
        Color emissionColor = material.HasProperty("_EmissionColor") ? material.GetColor("_EmissionColor") : Color.black;
        float metallic = material.HasProperty("_Metallic") ? material.GetFloat("_Metallic") : 0f;
        float smoothness = material.HasProperty("_Smoothness") ? material.GetFloat("_Smoothness") : 0.5f;

        base.AssignNewShaderToMaterial(material, oldShader, newShader);

        // Coming from URP Lit (or anything using its names): carry the base PBR over to layer 1.
        if (oldShader != null && oldShader != newShader)
        {
            material.SetTexture("_L1_BaseMap", baseMap);
            material.SetColor("_L1_BaseColor", baseColor);
            material.SetTexture("_L1_BumpMap", bumpMap);
            material.SetTexture("_L1_EmissionMap", emissionMap);
            material.SetColor("_L1_EmissionColor", emissionColor);
            material.SetFloat("_L1_Emission", emissionColor.maxColorComponent > 0f || emissionMap != null ? 1f : 0f);
            material.SetFloat("_L1_Metallic", metallic);
            material.SetFloat("_L1_Smoothness", smoothness);
        }

        SetupMaterial(material);
    }

    // ------------------------------------------------------------------------------------------
    // Keywords and render state

    public static void SetupMaterial(Material material)
    {
        int layerCount = Mathf.Clamp((int)material.GetFloat("_LayerCount"), 1, MaxLayers);
        for (int count = 2; count <= MaxLayers; count++)
        {
            CoreUtils.SetKeyword(material, $"_LAYERS_{count}", layerCount == count);
        }

        bool usesVertexColor = false;
        bool hasEmission = false;

        for (int layer = 1; layer <= MaxLayers; layer++)
        {
            bool active = layer <= layerCount;
            string prefix = $"_L{layer}_";

            CoreUtils.SetKeyword(material, $"_L{layer}_SURFACEMAP", active && material.GetTexture(prefix + "SurfaceMap") != null);
            CoreUtils.SetKeyword(material, $"_L{layer}_NORMALMAP", active && material.GetTexture(prefix + "BumpMap") != null);

            bool emission = active && material.GetFloat(prefix + "Emission") > 0.5f;
            CoreUtils.SetKeyword(material, $"_L{layer}_EMISSION", emission);
            CoreUtils.SetKeyword(material, $"_L{layer}_EMISSIONMAP", emission && material.GetTexture(prefix + "EmissionMap") != null);
            hasEmission |= emission && material.GetColor(prefix + "EmissionColor").maxColorComponent > 0f;

            if (layer >= 2)
            {
                MaskSource source = (MaskSource)(int)material.GetFloat(prefix + "MaskSource");
                // Without a texture the mask reads as white (full coverage): no need to sample it.
                CoreUtils.SetKeyword(material, $"_L{layer}_LAYERMASK",
                    active && source == MaskSource.MaskMap && material.GetTexture(prefix + "MaskMap") != null);
                usesVertexColor |= active && source == MaskSource.VertexColor;
            }
        }

        CoreUtils.SetKeyword(material, "_VERTEXCOLOR_MASK", usesVertexColor);

        // Keywords from earlier versions of this shader (shared layer mask, "Mask Map" as the
        // packed metallic/occlusion/smoothness map).
        foreach (string legacyKeyword in new[] { "_LAYERMASK_MAP", "_L1_MASKMAP", "_L2_MASKMAP", "_L3_MASKMAP" })
        {
            material.DisableKeyword(legacyKeyword);
        }

        bool alphaClip = material.GetFloat("_AlphaClip") > 0.5f;
        CoreUtils.SetKeyword(material, "_ALPHATEST_ON", alphaClip);
        material.SetOverrideTag("RenderType", alphaClip ? "TransparentCutout" : "Opaque");
        // Only move the queue if it's still one of the defaults, so a manual override survives.
        int queue = material.renderQueue;
        if (queue == -1 || queue == (int)RenderQueue.Geometry || queue == (int)RenderQueue.AlphaTest)
        {
            material.renderQueue = alphaClip ? (int)RenderQueue.AlphaTest : (int)RenderQueue.Geometry;
        }

        CoreUtils.SetKeyword(material, "_RECEIVE_SHADOWS_OFF", material.GetFloat("_ReceiveShadows") < 0.5f);
        CoreUtils.SetKeyword(material, "_SPECULARHIGHLIGHTS_OFF", material.GetFloat("_SpecularHighlights") < 0.5f);
        CoreUtils.SetKeyword(material, "_ENVIRONMENTREFLECTIONS_OFF", material.GetFloat("_EnvironmentReflections") < 0.5f);

        // Tells the lightmapper whether there is any emission to bake.
        MaterialGlobalIlluminationFlags flags = material.globalIlluminationFlags;
        if (hasEmission)
        {
            flags &= ~MaterialGlobalIlluminationFlags.EmissiveIsBlack;
        }
        else
        {
            flags |= MaterialGlobalIlluminationFlags.EmissiveIsBlack;
        }
        material.globalIlluminationFlags = flags;
    }

    // ------------------------------------------------------------------------------------------
    // Layers

    private void DrawLayersHeader(MaterialProperty layerCountProp, int layerCount)
    {
        EditorGUILayout.Space();
        using (new EditorGUILayout.HorizontalScope())
        {
            EditorGUILayout.LabelField($"Layers ({layerCount}/{MaxLayers})", EditorStyles.boldLabel);
            using (new EditorGUI.DisabledScope(layerCount >= MaxLayers || layerCountProp.hasMixedValue))
            {
                if (GUILayout.Button("+ Add Layer", GUILayout.Width(100)))
                {
                    SetLayerCount(layerCount + 1);
                    SessionState.SetBool(FoldoutKey(layerCount + 1), true);
                }
            }
        }
        EditorGUILayout.HelpBox("Layer 1 is the base. Each layer is composited over the result of the ones before it.", MessageType.None);
    }

    // Returns true when the layer list was changed (moved/removed).
    private bool DrawLayer(int layer, int layerCount)
    {
        EditorGUILayout.Space();
        bool expanded;
        using (new EditorGUILayout.HorizontalScope())
        {
            string title = layer == 1 ? "Layer 1 (Base)" : $"Layer {layer}  ·  {(BlendOp)(int)Prop(P(layer, "BlendOp")).floatValue}";
            expanded = EditorGUILayout.Foldout(SessionState.GetBool(FoldoutKey(layer), true), title, true, EditorStyles.foldoutHeader);
            SessionState.SetBool(FoldoutKey(layer), expanded);

            using (new EditorGUI.DisabledScope(layer <= 1))
            {
                if (GUILayout.Button(new GUIContent("▲", "Move down the stack (composited earlier)"), EditorStyles.miniButtonLeft, GUILayout.Width(24)))
                {
                    SwapLayers(layer, layer - 1);
                    return true;
                }
            }
            using (new EditorGUI.DisabledScope(layer >= layerCount))
            {
                if (GUILayout.Button(new GUIContent("▼", "Move up the stack (composited later)"), EditorStyles.miniButtonMid, GUILayout.Width(24)))
                {
                    SwapLayers(layer, layer + 1);
                    return true;
                }
            }
            using (new EditorGUI.DisabledScope(layer <= 1))
            {
                if (GUILayout.Button(new GUIContent("✕", "Remove layer"), EditorStyles.miniButtonRight, GUILayout.Width(24)))
                {
                    RemoveLayer(layer, layerCount);
                    return true;
                }
            }
        }

        if (!expanded)
        {
            return false;
        }

        using (new EditorGUI.IndentLevelScope())
        {
            if (layer >= 2)
            {
                DrawLayerBlending(layer);
            }
            DrawLayerSurface(layer);
        }
        return false;
    }

    private void DrawLayerBlending(int layer)
    {
        EditorGUILayout.LabelField("Blending", EditorStyles.miniBoldLabel);
        EnumPopup<BlendOp>(Prop(P(layer, "BlendOp")), "Blend Op");
        EnumPopup<NormalBlend>(Prop(P(layer, "NormalBlend")), "Normal Blend");
        materialEditor.ShaderProperty(Prop(P(layer, "Opacity")), "Opacity");
        materialEditor.ShaderProperty(Prop(P(layer, "AffectAlbedo")), "Affect Albedo");
        materialEditor.ShaderProperty(Prop(P(layer, "AffectSurface")), "Affect Metallic/Smooth/AO");
        materialEditor.ShaderProperty(Prop(P(layer, "AffectEmission")), "Affect Emission");

        EditorGUILayout.LabelField("Mask", EditorStyles.miniBoldLabel);
        // Layer 1 counts as a full mask, so on layer 2 Relative and Absolute are the same.
        if (layer >= 3)
        {
            MaterialProperty modeProp = Prop(P(layer, "MaskMode"));
            EnumPopup<MaskMode>(modeProp, "Mask Mode");
            string help = (MaskMode)(int)modeProp.floatValue == MaskMode.Relative
                ? $"Relative: multiplied by Layer {layer - 1}'s mask, so this layer only shows where Layer {layer - 1} does."
                : $"Absolute: only this layer's own mask counts, Layer {layer - 1}'s is ignored.";
            EditorGUILayout.HelpBox(help, MessageType.None);
        }
        MaterialProperty sourceProp = Prop(P(layer, "MaskSource"));
        EnumPopup<MaskSource>(sourceProp, "Mask Source");
        MaskSource source = (MaskSource)(int)sourceProp.floatValue;
        if (source == MaskSource.MaskMap)
        {
            MaterialProperty maskMap = Prop(P(layer, "MaskMap"));
            materialEditor.TexturePropertySingleLine(MaskMapLabel, maskMap);
            if (maskMap.textureValue == null)
            {
                EditorGUILayout.HelpBox("No Mask Map assigned: the layer covers the whole surface.", MessageType.None);
            }
            else
            {
                // Independent of the layer's tiling, so e.g. a 1x mask can drive a 6x pattern.
                EnumPopup<UVSet>(Prop(P(layer, "MaskUVSet")), "Mask UV Set");
                materialEditor.TextureScaleOffsetProperty(maskMap);
                Vector2Property(Prop(P(layer, "MaskScrollSpeed")), "Mask Scroll Speed");
            }
        }
        if (source == MaskSource.VertexColor)
        {
            EnumPopup<MaskChannel>(Prop(P(layer, "MaskChannel")), "Channel");
        }
        if (source != MaskSource.None)
        {
            materialEditor.ShaderProperty(Prop(P(layer, "MaskInvert")), "Invert");
            MinMaxProperty(Prop(P(layer, "MaskBlack")), Prop(P(layer, "MaskWhite")), "Levels");
        }
        if (source == MaskSource.VertexColor)
        {
            EditorGUILayout.HelpBox("Uses the mesh vertex colors (e.g. painted with Polybrush).", MessageType.None);
        }

        EditorGUILayout.LabelField("Surface", EditorStyles.miniBoldLabel);
    }

    // Metallic / Smoothness / Occlusion are authored as separate grayscale maps (kept out of the
    // material, see LayeredLitSurfaceMapBaker) and baked into the layer's packed Surface Map.
    private void DrawSurfaceSources(int layer)
    {
        Material material = (Material)materialEditor.target;
        bool canEditSources = materialEditor.targets.Length == 1 && LayeredLitSurfaceMapBaker.CanStoreSources(material);
        MaterialProperty surfaceMap = Prop(P(layer, "SurfaceMap"));

        if (canEditSources)
        {
            SurfaceSourceField(material, layer, LayeredLitSurfaceMapBaker.Channel.Metallic, MetallicMapLabel, Prop(P(layer, "Metallic")));
            SurfaceSourceField(material, layer, LayeredLitSurfaceMapBaker.Channel.Smoothness, SmoothnessMapLabel, Prop(P(layer, "Smoothness")));
            SurfaceSourceField(material, layer, LayeredLitSurfaceMapBaker.Channel.Occlusion, OcclusionMapLabel,
                LayeredLitSurfaceMapBaker.GetSource(material, layer, LayeredLitSurfaceMapBaker.Channel.Occlusion) != null ? Prop(P(layer, "OcclusionStrength")) : null);
        }
        else
        {
            materialEditor.ShaderProperty(Prop(P(layer, "Metallic")), "Metallic");
            materialEditor.ShaderProperty(Prop(P(layer, "Smoothness")), "Smoothness");
            EditorGUILayout.HelpBox("Select a single saved material to edit the Metallic / Smoothness / Occlusion maps.", MessageType.None);
        }

        if (surfaceMap.textureValue != null)
        {
            using (new EditorGUILayout.HorizontalScope())
            {
                using (new EditorGUI.DisabledScope(true))
                {
                    EditorGUILayout.ObjectField(BakedSurfaceMapLabel, surfaceMap.textureValue, typeof(Texture), false);
                }
                using (new EditorGUI.DisabledScope(!canEditSources))
                {
                    if (GUILayout.Button(new GUIContent("Rebake", "Re-pack after editing one of the source maps."), EditorStyles.miniButton, GUILayout.Width(60)))
                    {
                        Undo.RecordObject(material, "Rebake Surface Map");
                        LayeredLitSurfaceMapBaker.Bake(material, layer);
                        SetupMaterial(material);
                    }
                }
            }
        }
    }

    private void SurfaceSourceField(Material material, int layer, LayeredLitSurfaceMapBaker.Channel channel, GUIContent label, MaterialProperty value)
    {
        using (new EditorGUILayout.HorizontalScope())
        {
            EditorGUI.BeginChangeCheck();
            Texture2D source = (Texture2D)EditorGUILayout.ObjectField(label, LayeredLitSurfaceMapBaker.GetSource(material, layer, channel),
                typeof(Texture2D), false, GUILayout.Height(EditorGUIUtility.singleLineHeight));
            if (EditorGUI.EndChangeCheck())
            {
                Undo.RecordObject(material, "Change Surface Map Source");
                LayeredLitSurfaceMapBaker.SetSource(material, layer, channel, source);
                LayeredLitSurfaceMapBaker.Bake(material, layer);
                SetupMaterial(material);
            }
        }
        if (value != null)
        {
            using (new EditorGUI.IndentLevelScope(2))
            {
                materialEditor.ShaderProperty(value, value.displayName);
            }
        }
    }

    private void DrawLayerSurface(int layer)
    {
        MaterialProperty baseMap = Prop(P(layer, "BaseMap"));
        materialEditor.TexturePropertySingleLine(AlbedoLabel, baseMap, Prop(P(layer, "BaseColor")));

        DrawSurfaceSources(layer);

        MaterialProperty bumpMap = Prop(P(layer, "BumpMap"));
        materialEditor.TexturePropertySingleLine(NormalLabel, bumpMap, bumpMap.textureValue != null ? Prop(P(layer, "BumpScale")) : null);

        MaterialProperty emission = Prop(P(layer, "Emission"));
        materialEditor.ShaderProperty(emission, "Emission");
        if (emission.floatValue > 0.5f)
        {
            using (new EditorGUI.IndentLevelScope(2))
            {
                materialEditor.TexturePropertyWithHDRColor(EmissionMapLabel, Prop(P(layer, "EmissionMap")), Prop(P(layer, "EmissionColor")), false);
            }
        }

        EnumPopup<UVSet>(Prop(P(layer, "UVSet")), "UV Set");
        materialEditor.TextureScaleOffsetProperty(baseMap);
        Vector2Property(Prop(P(layer, "ScrollSpeed")), "Scroll Speed");

        if (layer >= 2 && (int)Prop(P(layer, "UVSet")).floatValue == (int)UVSet.UV1 && bumpMap.textureValue != null)
        {
            EditorGUILayout.HelpBox("Normal map on UV1: tangents follow UV0, so the bump direction is only right if both UV sets share the same orientation.", MessageType.Info);
        }
    }

    // ------------------------------------------------------------------------------------------
    // Surface / advanced

    private void DrawSurfaceOptions()
    {
        EditorGUILayout.Space();
        EditorGUILayout.LabelField("Surface Options", EditorStyles.boldLabel);
        using (new EditorGUI.IndentLevelScope())
        {
            materialEditor.ShaderProperty(Prop("_Cull"), "Render Face");
            MaterialProperty alphaClip = Prop("_AlphaClip");
            materialEditor.ShaderProperty(alphaClip, "Alpha Clipping");
            if (alphaClip.floatValue > 0.5f)
            {
                using (new EditorGUI.IndentLevelScope())
                {
                    materialEditor.ShaderProperty(Prop("_Cutoff"), "Threshold");
                }
                EditorGUILayout.HelpBox("Alpha clipping disables early depth rejection on tile-based (ARM) GPUs: enable it only where needed.", MessageType.None);
            }
            materialEditor.ShaderProperty(Prop("_ReceiveShadows"), "Receive Shadows");
            materialEditor.ShaderProperty(Prop("_SpecularHighlights"), "Specular Highlights");
            materialEditor.ShaderProperty(Prop("_EnvironmentReflections"), "Environment Reflections");
        }
    }

    private void DrawTextureBudget(int layerCount)
    {
        int textures = 0;
        for (int layer = 1; layer <= layerCount; layer++)
        {
            textures++; // albedo is always sampled
            if (Prop(P(layer, "SurfaceMap")).textureValue != null) textures++;
            if (Prop(P(layer, "BumpMap")).textureValue != null) textures++;
            if (Prop(P(layer, "Emission")).floatValue > 0.5f && Prop(P(layer, "EmissionMap")).textureValue != null) textures++;
            if (layer >= 2 && (MaskSource)(int)Prop(P(layer, "MaskSource")).floatValue == MaskSource.MaskMap
                && Prop(P(layer, "MaskMap")).textureValue != null) textures++;
        }

        EditorGUILayout.Space();
        string message = $"Textures sampled per pixel: {textures} (plus URP's shadow maps, lightmaps, probes, SSAO).";
        if (textures > Gles3TextureBudget)
        {
            EditorGUILayout.HelpBox(message + "\nOn GLES3 devices limited to 16 texture units this can exceed the limit: fine on Vulkan/Metal.", MessageType.Warning);
        }
        else
        {
            EditorGUILayout.HelpBox(message, MessageType.None);
        }
    }

    private void DrawAdvancedOptions(int layerCount)
    {
        EditorGUILayout.Space();
        EditorGUILayout.LabelField("Advanced Options", EditorStyles.boldLabel);
        bool anyEmission = false;
        for (int layer = 1; layer <= layerCount; layer++)
        {
            anyEmission |= Prop(P(layer, "Emission")).floatValue > 0.5f;
        }
        if (anyEmission)
        {
            // ignoreEmissionColor: the default overload reads "_EmissionColor", which this shader
            // doesn't have (emission is per layer).
            materialEditor.LightmapEmissionFlagsProperty(MaterialEditor.kMiniTextureFieldLabelIndentLevel, true, true);
        }
        materialEditor.RenderQueueField();
        materialEditor.EnableInstancingField();
        materialEditor.DoubleSidedGIField();
    }

    // ------------------------------------------------------------------------------------------
    // Layer list operations (applied to every selected material)

    private void SetLayerCount(int layerCount)
    {
        foreach (Material material in Targets("Change Layer Count"))
        {
            material.SetFloat("_LayerCount", Mathf.Clamp(layerCount, 1, MaxLayers));
            SetupMaterial(material);
        }
    }

    // The removed layer is bubbled to the top of the stack and then hidden, so its values stay
    // there (and come back) if a layer is added again.
    private void RemoveLayer(int layer, int layerCount)
    {
        for (int i = layer; i < layerCount; i++)
        {
            SwapLayers(i, i + 1);
        }
        SetLayerCount(layerCount - 1);
    }

    // Layer 1 has no blending/mask settings: those stay with the stack position (layer >= 2).
    private void SwapLayers(int a, int b)
    {
        foreach (Material material in Targets("Move Layer"))
        {
            foreach (string name in PbrProperties)
            {
                SwapProperty(material, P(a, name), P(b, name));
            }
            if (a >= 2 && b >= 2)
            {
                foreach (string name in BlendProperties)
                {
                    SwapProperty(material, P(a, name), P(b, name));
                }
            }
            if (LayeredLitSurfaceMapBaker.CanStoreSources(material))
            {
                // Rebake so each layer points at its own <Material>_L<n>_SurfaceMap file again
                // (a layer left without sources gets its stale file removed).
                LayeredLitSurfaceMapBaker.SwapSources(material, a, b);
                LayeredLitSurfaceMapBaker.Bake(material, a);
                LayeredLitSurfaceMapBaker.Bake(material, b);
            }
            SessionState.SetBool(FoldoutKey(a), true);
            SessionState.SetBool(FoldoutKey(b), true);
            SetupMaterial(material);
        }
    }

    private static void SwapProperty(Material material, string a, string b)
    {
        int index = material.shader.FindPropertyIndex(a);
        switch (material.shader.GetPropertyType(index))
        {
            case ShaderPropertyType.Texture:
                Texture texture = material.GetTexture(a);
                Vector2 scale = material.GetTextureScale(a);
                Vector2 offset = material.GetTextureOffset(a);
                material.SetTexture(a, material.GetTexture(b));
                material.SetTextureScale(a, material.GetTextureScale(b));
                material.SetTextureOffset(a, material.GetTextureOffset(b));
                material.SetTexture(b, texture);
                material.SetTextureScale(b, scale);
                material.SetTextureOffset(b, offset);
                break;
            case ShaderPropertyType.Color:
                Color color = material.GetColor(a);
                material.SetColor(a, material.GetColor(b));
                material.SetColor(b, color);
                break;
            case ShaderPropertyType.Vector:
                Vector4 vector = material.GetVector(a);
                material.SetVector(a, material.GetVector(b));
                material.SetVector(b, vector);
                break;
            default:
                float value = material.GetFloat(a);
                material.SetFloat(a, material.GetFloat(b));
                material.SetFloat(b, value);
                break;
        }
    }

    private Material[] Targets(string undoName)
    {
        Material[] materials = Array.ConvertAll(materialEditor.targets, target => (Material)target);
        Undo.RecordObjects(materials, undoName);
        return materials;
    }

    private static string FoldoutKey(int layer) => $"LayeredLitGUI.Layer{layer}";

    // ------------------------------------------------------------------------------------------
    // Widgets

    private void EnumPopup<T>(MaterialProperty property, string label) where T : Enum
    {
        EditorGUI.showMixedValue = property.hasMixedValue;
        EditorGUI.BeginChangeCheck();
        int value = EditorGUILayout.Popup(label, (int)property.floatValue, Enum.GetNames(typeof(T)));
        if (EditorGUI.EndChangeCheck())
        {
            materialEditor.RegisterPropertyChangeUndo(label);
            property.floatValue = value;
        }
        EditorGUI.showMixedValue = false;
    }

    private void Vector2Property(MaterialProperty property, string label)
    {
        EditorGUI.showMixedValue = property.hasMixedValue;
        EditorGUI.BeginChangeCheck();
        Vector2 value = EditorGUILayout.Vector2Field(label, property.vectorValue);
        if (EditorGUI.EndChangeCheck())
        {
            materialEditor.RegisterPropertyChangeUndo(label);
            property.vectorValue = new Vector4(value.x, value.y, 0f, 0f);
        }
        EditorGUI.showMixedValue = false;
    }

    private void MinMaxProperty(MaterialProperty min, MaterialProperty max, string label)
    {
        EditorGUI.showMixedValue = min.hasMixedValue || max.hasMixedValue;
        float minValue = min.floatValue;
        float maxValue = max.floatValue;
        EditorGUI.BeginChangeCheck();
        EditorGUILayout.MinMaxSlider(label, ref minValue, ref maxValue, 0f, 1f);
        if (EditorGUI.EndChangeCheck())
        {
            materialEditor.RegisterPropertyChangeUndo(label);
            min.floatValue = minValue;
            max.floatValue = maxValue;
        }
        EditorGUI.showMixedValue = false;
    }
}
