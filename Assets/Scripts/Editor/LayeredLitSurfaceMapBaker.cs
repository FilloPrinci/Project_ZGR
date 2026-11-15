using System;
using System.IO;
using UnityEditor;
using UnityEngine;

// Editor-only half of the LayeredLit "Surface Map": each layer is authored with separate grayscale
// Metallic / Smoothness / Occlusion maps, baked here into one packed texture per layer
// (R metallic, G occlusion, A smoothness) that is the only one the shader samples. One RGBA
// texture instead of three saves memory and two texture reads per layer.
//
// The source maps are deliberately NOT material properties - a texture referenced by a material
// property ends up in the build even if the shader never samples it. Their GUIDs live in the
// material's .meta (AssetImporter.userData) instead, which is editor-only.
public static class LayeredLitSurfaceMapBaker
{
    public enum Channel { Metallic, Smoothness, Occlusion }

    private const int MaxLayers = LayeredLitGUI.MaxLayers;
    private const string UserDataPrefix = "LayeredLitSurfaceSources:";

    [Serializable]
    private class Sources
    {
        public string[] metallic = new string[MaxLayers];
        public string[] smoothness = new string[MaxLayers];
        public string[] occlusion = new string[MaxLayers];

        public string[] Get(Channel channel)
        {
            switch (channel)
            {
                case Channel.Metallic: return metallic;
                case Channel.Smoothness: return smoothness;
                default: return occlusion;
            }
        }
    }

    // Only a material saved as an asset has a .meta to keep the sources in.
    public static bool CanStoreSources(Material material)
    {
        return !string.IsNullOrEmpty(AssetDatabase.GetAssetPath(material));
    }

    public static Texture2D GetSource(Material material, int layer, Channel channel)
    {
        string guid = ReadSources(material).Get(channel)[layer - 1];
        if (string.IsNullOrEmpty(guid))
        {
            return null;
        }
        return AssetDatabase.LoadAssetAtPath<Texture2D>(AssetDatabase.GUIDToAssetPath(guid));
    }

    public static void SetSource(Material material, int layer, Channel channel, Texture2D texture)
    {
        Sources sources = ReadSources(material);
        sources.Get(channel)[layer - 1] = texture != null ? AssetDatabase.AssetPathToGUID(AssetDatabase.GetAssetPath(texture)) : null;
        WriteSources(material, sources);
    }

    public static void SwapSources(Material material, int a, int b)
    {
        Sources sources = ReadSources(material);
        foreach (Channel channel in Enum.GetValues(typeof(Channel)))
        {
            string[] guids = sources.Get(channel);
            (guids[a - 1], guids[b - 1]) = (guids[b - 1], guids[a - 1]);
        }
        WriteSources(material, sources);
    }

    // Packs the layer's sources into <Material>_L<layer>_SurfaceMap.png next to the material and
    // assigns it to _L<layer>_SurfaceMap. Missing sources are white, so the Metallic/Smoothness
    // sliders (which multiply the map) and Occlusion behave as if there were no map for them.
    public static void Bake(Material material, int layer)
    {
        string bakedPath = BakedPath(material, layer);
        string property = $"_L{layer}_SurfaceMap";

        Texture2D metallic = GetSource(material, layer, Channel.Metallic);
        Texture2D smoothness = GetSource(material, layer, Channel.Smoothness);
        Texture2D occlusion = GetSource(material, layer, Channel.Occlusion);

        if (metallic == null && smoothness == null && occlusion == null)
        {
            material.SetTexture(property, null);
            if (AssetDatabase.LoadAssetAtPath<Texture2D>(bakedPath) != null)
            {
                AssetDatabase.DeleteAsset(bakedPath);
            }
            return;
        }

        int width = 0;
        int height = 0;
        foreach (Texture2D source in new[] { metallic, smoothness, occlusion })
        {
            if (source != null)
            {
                width = Mathf.Max(width, source.width);
                height = Mathf.Max(height, source.height);
            }
        }

        Color32[] metallicPixels = ReadPixels(metallic, width, height);
        Color32[] smoothnessPixels = ReadPixels(smoothness, width, height);
        Color32[] occlusionPixels = ReadPixels(occlusion, width, height);

        Color32[] packed = new Color32[width * height];
        for (int i = 0; i < packed.Length; i++)
        {
            packed[i] = new Color32(
                metallicPixels != null ? metallicPixels[i].r : byte.MaxValue,
                occlusionPixels != null ? occlusionPixels[i].r : byte.MaxValue,
                0,
                smoothnessPixels != null ? smoothnessPixels[i].r : byte.MaxValue);
        }

        Texture2D result = new Texture2D(width, height, TextureFormat.RGBA32, false, true);
        result.SetPixels32(packed);
        result.Apply();
        File.WriteAllBytes(bakedPath, result.EncodeToPNG());
        UnityEngine.Object.DestroyImmediate(result);

        AssetDatabase.ImportAsset(bakedPath);
        TextureImporter importer = (TextureImporter)AssetImporter.GetAtPath(bakedPath);
        importer.sRGBTexture = false; // data, not color
        importer.alphaSource = TextureImporterAlphaSource.FromInput;
        importer.alphaIsTransparency = false;
        importer.mipmapEnabled = true;
        importer.maxTextureSize = Mathf.Clamp(Mathf.NextPowerOfTwo(Mathf.Max(width, height)), 32, 8192);
        importer.SaveAndReimport();

        material.SetTexture(property, AssetDatabase.LoadAssetAtPath<Texture2D>(bakedPath));
    }

    private static string BakedPath(Material material, int layer)
    {
        string materialPath = AssetDatabase.GetAssetPath(material);
        string directory = Path.GetDirectoryName(materialPath);
        return $"{directory}/{Path.GetFileNameWithoutExtension(materialPath)}_L{layer}_SurfaceMap.png";
    }

    // Raw grayscale values as stored in the file: PNG/JPG are decoded straight from disk, so the
    // source's import settings (sRGB, compression, size, Read/Write) don't alter them. Anything
    // else goes through its imported texture. Resized to width x height on the GPU.
    private static Color32[] ReadPixels(Texture2D source, int width, int height)
    {
        if (source == null)
        {
            return null;
        }

        Texture2D decoded = null;
        string path = AssetDatabase.GetAssetPath(source);
        string extension = Path.GetExtension(path).ToLowerInvariant();
        if (extension == ".png" || extension == ".jpg" || extension == ".jpeg")
        {
            decoded = new Texture2D(2, 2, TextureFormat.RGBA32, false, true);
            if (!decoded.LoadImage(File.ReadAllBytes(path)))
            {
                UnityEngine.Object.DestroyImmediate(decoded);
                decoded = null;
            }
        }

        RenderTexture previous = RenderTexture.active;
        RenderTexture target = RenderTexture.GetTemporary(width, height, 0, RenderTextureFormat.ARGB32, RenderTextureReadWrite.Linear);
        Graphics.Blit(decoded != null ? decoded : source, target);
        RenderTexture.active = target;
        Texture2D readback = new Texture2D(width, height, TextureFormat.RGBA32, false, true);
        readback.ReadPixels(new Rect(0, 0, width, height), 0, 0);
        readback.Apply();
        RenderTexture.active = previous;
        RenderTexture.ReleaseTemporary(target);

        Color32[] pixels = readback.GetPixels32();
        UnityEngine.Object.DestroyImmediate(readback);
        if (decoded != null)
        {
            UnityEngine.Object.DestroyImmediate(decoded);
        }
        return pixels;
    }

    private static Sources ReadSources(Material material)
    {
        AssetImporter importer = AssetImporter.GetAtPath(AssetDatabase.GetAssetPath(material));
        if (importer != null && importer.userData.StartsWith(UserDataPrefix))
        {
            Sources sources = JsonUtility.FromJson<Sources>(importer.userData.Substring(UserDataPrefix.Length));
            if (sources != null)
            {
                // Saved when the shader had fewer layers.
                Array.Resize(ref sources.metallic, MaxLayers);
                Array.Resize(ref sources.smoothness, MaxLayers);
                Array.Resize(ref sources.occlusion, MaxLayers);
                return sources;
            }
        }
        return new Sources();
    }

    private static void WriteSources(Material material, Sources sources)
    {
        string path = AssetDatabase.GetAssetPath(material);
        AssetImporter importer = AssetImporter.GetAtPath(path);
        if (importer == null)
        {
            return;
        }
        importer.userData = UserDataPrefix + JsonUtility.ToJson(sources);
        AssetDatabase.WriteImportSettingsIfDirty(path);
    }
}
