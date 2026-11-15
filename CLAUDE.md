# Project ZGR — Unity Arcade Racing Game

## Panoramica Progetto

Gioco di corse arcade multiplayer (1-4 giocatori) con supporto gamepad e tastiera, veicoli hover magnetici, AI basata su Unity Jobs System, menu 3D custom e split-screen dinamico.

- **Engine**: Unity 6000.3.17f1 (URP 17.3), Input System 1.19, Burst, Timeline
- **Linguaggio**: C#
- **Script totali**: ~90 file, ~15.400 LOC
- **Script base**: `Assets/Scripts/`
- **Editor live**: package `com.unity.pipeline` installato → `unity status` / `unity command eval` per pilotare l'Editor aperto (preferire a edit YAML di scene/prefab)
- **Build scenes**: `TitleScreen` → `CustomUI_System` (menu 3D) → `T1C1` (NeonCity) / `T1C2` (SpaceTower) / `T1C3` (UnderDock) → `Ending` (+ legacy `MainMenu`, `SampleScene`)
- **Settings prefab** (`Assets/Prefabs/System/Settings.prefab`, DontDestroyOnLoad): contiene `RaceSettings`, `GameSettings`, `SceneReferences` (con `trackSceneDataList`, `trophyDataList`), `LoadingScreenManager`

---

## Architettura Generale

### Pattern Principali
- **Singleton**: `RaceManager`, `GameSettings`, `RaceSettings`, `SceneReferences`, `SelectionManager`, `UI_3D_Manager`, `CountdownManager`, `CPUInputHandlerManager`
- **Unity Jobs**: `CPUJob : IJobParallelFor` per AI parallela a 10Hz
- **Exponential Decay**: `Utils.ExpDecay()` usato pervasivamente per interpolazioni smooth (posizione, rotazione, FOV, scale)
- **MaterialPropertyBlock**: Glow dinamico senza istanze materiale (`VehicleVisualEffects`)
- **Coroutines**: Animazioni menu, countdown, ranking update, effetti audio/visivi

### Flusso Principale
```
Startup → GameSettings/RaceSettings (DontDestroyOnLoad)
  → Menu (UI_3D_Manager + SelectionManager)
  → LoadScene(raceScene)
  → RaceManager.Awake() → InstantiatePlayers()
  → TriggerRaceEvent(PresentationEnd) → PresentationManager
  → TriggerRaceEvent(RaceStart) → CountdownManager (3-2-1-GO)
  → Race loop: PlayerController + CPUManager + PlayersCollisionDetection
  → OnCheckpoint() → maxLaps completati → TriggerRaceEvent(RaceEnd)
  → ResultsScreen
  → (Trofeo: AdvanceTrophyToNextTrack() → prossima pista, punti cumulati)
  → Ending (grazie + crediti) se sessione completata, poi startScene

TitleScreen idle (TitleScreenIdleTimer) → RaceMode.Demo su pista random
  → tutti CPU, niente presentazione/countdown/HUD, DemoSpectatorCamera
  → timeout o input → ritorno a TitleScreen (TitleMusicPlayer continua)
```

Tutti i cambi scena passano da `LoadingScreenManager.Instance.LoadScene()` (fade + overlay), tranne il caricamento demo (async con spinner piccolo).

---

## Script per Categoria

### Camera (`Assets/Scripts/Camera/`)

| Script | Scopo |
|--------|-------|
| `CameraController.cs` | Segue `cameraDesiredPosition` con smooth esponenziale in `LateUpdate()` |
| `CameraManager.cs` | Gestisce passaggio camera intro → camere giocatori; calcola viewport split-screen per 1-4P |
| `RotateCameraPoint.cs` | Movimento orbitale camera durante presentazione |

### Input (`Assets/Scripts/`, `Assets/Scripts/Player/`, `Assets/Scripts/UI/Custom3D_UI/`)

| Script | Scopo |
|--------|-------|
| `GlobalInputManager.cs` | Singleton; crea e fa routing di tutti gli input handler per N giocatori |
| `PlayerInputHandler.cs` | Bridge Unity Input → logica gioco per singolo giocatore; espone `SteerInput`, `AccelerateInput` |
| `KeyboardOnlyInput.cs` | Permette 4 giocatori su singola tastiera |
| `UI_CustomInputManager.cs` | Input per menu 3D (navigazione selezione veicolo/tracciato) |
| `UI_CustomPlayerInput.cs` | Callback input per singolo giocatore nel menu 3D |

### Veicolo e Fisica (`Assets/Scripts/Player/`)

| Script | Scopo |
|--------|-------|
| `PlayerController.cs` ★ | Core controller (944 LOC); hover magnetico, steering, collisioni, turbo, rubber-band |
| `PlayerStructure.cs` | Container componenti giocatore; istanzia pivot, camera, canvas |
| `VehicleAnchors.cs` | Punti ancoraggio camera (normale, turbo, post-gara) |
| `VehicleEffects.cs` | Particelle motore scalate su potenza |
| `VehicleSoundEffects.cs` | Container AudioSource collisione/motore |
| `PlayersCollisionDetection.cs` | Solver collisioni iterativo (3 iter) via `Physics.ComputePenetration()` |
| `Vehicle.cs` | Wrapper dati per prefab veicolo |

**Hover System** (in `PlayerController`): raycast downward sulla `hoverRaycastMask`, mantiene `hoverHeight` dal suolo con forza magnetica simulata.

### Feedback e Effetti (`Assets/Scripts/`)

| Script | Scopo |
|--------|-------|
| `FeedBackManager.cs` | Centralizza tilt veicolo, shake camera, FOV dinamico, posizione camera turbo |
| `VehicleVisualEffects.cs` | Effetti glow (collisione, ricarica energia) via `MaterialPropertyBlock` |
| `EngineFeedback.cs` | Scala visiva modello motore in base a potenza e boost mode |
| `PlayerSoundManager.cs` | Audio motore (pitch/volume), collisioni; spatial 3D per AI, 2D per umano |
| `Speedometer.cs` | Velocità km/h calcolata ogni 0.1s con media mobile (3 campioni) |

### Dati Giocatore (`Assets/Scripts/Player/`, `Assets/Scripts/Game/`)

| Script | Scopo |
|--------|-------|
| `PlayerData.cs` | Dati immutabili: nome, prefab veicolo, `InputIndex` (HID0-3 o CPU) |
| `PlayerStats.cs` | Stats live: energia, velocità, accelerazione, item buffer, turbo, moltiplicatori difficoltà |
| `RaceData.cs` | Ranking, checkpoint, tempi giro per tutti i giocatori; `RefreshPositions()` ordina per giro/checkpoint/distanza |

### AI (`Assets/Scripts/Player/CPU/`)

| Script | Scopo |
|--------|-------|
| `CPUManager.cs` | Orchestrazione AI; raccoglie dati, schedula `CPUJob` a 10Hz |
| `CPUJob.cs` ★ | `IJobParallelFor` (424 LOC); sensor-based steering, race-line following, collision avoidance; livello CPU introduce errore |
| `CPUInputHandlerManager.cs` | Singleton; container input handler per tutte le AI |
| `SingleCPUInputHandler.cs` | Estende `PlayerInputHandler`; override stub per futura customizzazione |

**AI Decision Logic** (in `CPUJob.Execute()`):
- In curva: priorità sensori laterali (distanza confine left/right)
- In rettilineo: priorità race-line (target 20m avanti sul checkpoint path)
- Collision avoidance: devia se AI vicina entro `otherVehicleSafeDistance`

### Gara (`Assets/Scripts/Race/`, `Assets/Scripts/Coutdown/`, `Assets/Scripts/Game/`)

| Script | Scopo |
|--------|-------|
| `RaceManager.cs` ★ | Singleton core (1771 LOC); state machine gara, spawn giocatori, ranking, checkpoint, pause, risultati |
| `RaceDifficultyManager.cs` | Rubber-banding: AI avanti rallenta / AI indietro accelera se umano in difficoltà |
| `CountdownManager.cs` | Countdown 3-2-1-GO, triggera `RaceStart` |
| `FinishLineManager.cs` | Bandiera verde (start) / scacchiera (fine gara) |
| `PresentationManager.cs` | Sequenza camera pre-gara con movimenti orbit/zoom/traslazione |

**RacePhase enum**: `None → Presentation → CountDown → Race → Results`  
**RaceMode enum**: `Test, TimeTrial, RaceSingleplayer, RaceMultiplayer, SpectatorRace`

### Menu e UI (`Assets/Scripts/UI/`)

| Script | Scopo |
|--------|-------|
| `UI_3D_Manager.cs` ★ | Singleton menu 3D (703 LOC); navigazione, selezione veicolo, popup, camera menu |
| `UI_GroupComponent.cs` | Gruppo elementi menu con selezione e animazione smooth (707 LOC) |
| `UI_Component_3D.cs` | Elemento menu: grafica + logica + evento onConfirm |
| `UI_GraphicComponent.cs` | Dati visivi elemento (Panel, Icon, Text) |
| `UI_Logic_Component.cs` | Abstract base per logica menu |
| `Button.cs` | Naviga a gruppo successivo o esegue onConfirm |
| `GoToVehicleSelectionButton.cs` | Bottone specializzato per avviare selezione veicolo multiplayer |
| `LogicActions.cs` | Azioni menu: difficoltà, risoluzione, FPS cap, qualità, modalità input |
| `UI_3D_VehicleSelector.cs` | Widget selezione veicolo singolo giocatore con rotazione e feedback visivo |
| `RaceGUI.cs` | HUD gara: velocità, posizione, energia, item, pausa, risultati (834 LOC) |
| `UIListManager.cs` | Tabella risultati finali |
| `PlayerUIMarkerSystem.cs` | Marker altri giocatori con fade distanza e occlusione raycast |
| `GlobalRaceCanvasStructure.cs` | Display nome tracciato |
| `MainMenuManager.cs` | Menu principale legacy (alternativo a UI 3D) |
| `OptionsManager.cs` | Panel opzioni video/input legacy |
| `MenuSoundManager.cs` / `MenuSoundEffects.cs` | Audio menu (selezione, conferma, back) |

### Impostazioni (`Assets/Scripts/`)

| Script | Scopo |
|--------|-------|
| `GameSettings.cs` | Singleton DontDestroyOnLoad; input mode, risoluzione, FPS, qualità; persiste su PlayerPrefs |
| `RaceSettings.cs` | Singleton DontDestroyOnLoad; numero giocatori, veicoli scelti, tracciato, laps, difficoltà |
| `SceneReferences.cs` | Singleton DontDestroyOnLoad; nomi scene start e race |

### Item e Zone (`Assets/Scripts/Game/`)

| Script | Scopo |
|--------|-------|
| `CheckpointType.cs` | Tag checkpoint: `CornerStart/Mid/End, Turbo, Item, Recharge` |
| `ItemData.cs` | Tipo item: `Turbo, UpgradeSpeed, UpgradeAcceleration, UpgradeManeuverability, EnergyRecharge` |
| `ZoneData.cs` | Tipo zona trigger: `Turbo, Recharge, Damage` |
| `StaticGameData.cs` | `ReleasePlatform` corrente (Windows/WebGL/Linux) |
| `NamesLoader.cs` | Carica nomi AI da JSON |

### Selezione Veicolo (`Assets/Scripts/Game/`)

| Script | Scopo |
|--------|-------|
| `SelectionManager.cs` | Orchestrazione selezione veicolo multiplayer; camera media tra selector |
| `SingleSelector.cs` | Selector veicolo per singolo giocatore |

### Demo Mode / Title Screen

| Script | Scopo |
|--------|-------|
| `TitleScreenIdleTimer.cs` | Dopo `idleSeconds` senza input avvia `RaceMode.Demo` su pista random (mai la stessa di prima) |
| `DemoSpectatorCamera.cs` | Camera "regia TV": tagli secchi tra 4 anchor di `VehicleAnchors` ogni 6-8s |
| `TitleMusicPlayer.cs` | Musica titolo DontDestroyOnLoad che sopravvive solo in TitleScreen/Demo, poi fade out |
| `BlinkingPressStart.cs` | Testo "Press Start" lampeggiante |

`RaceManager.ActivateDemoMode()` / `DemoTimeoutRoutine()` / `ReturnToTitleScreenFromDemo()` gestiscono il lato gara.

### Sessioni e Trofei

- `SessionMode { SingleRace, Trophy }` in `RaceSettings`; un trofeo = lista `trackIndexes` (vuota = tutte le piste in ordine)
- `RaceSettings`: `OnTrophySelect()`, `AdvanceTrophyToNextTrack()`, `IsLastTrophyStage()`, `GetPointsForPosition()`, `AddPointsForPlayer(nameId)` — punti azzerati in `ResetSettings()`
- `DynamicTrackGroupPopulator` / `DynamicTrophyGroupPopulator`: generano a runtime i gruppi menu 3D da `SceneReferences`
- `TrackSelectionButton` / `TrophySelectionButton` / `DifficultyContinueButton` (dopo difficoltà ramifica tra single race e trofeo)

### Ending, Audio, Loading, UI varie

| Script | Scopo |
|--------|-------|
| `EndingSequenceManager.cs` | Schermata grazie + crediti scorrevoli; `EndingSequenceContext` (static) cattura la sessione finita, `RequestCreditsOnly()` dal menu |
| `CreditsConfig.cs` | Dati crediti (sezioni/entry) compilati in Inspector |
| `AudioSettingsPanel.cs` | Volumi master/music/effects; input inoltrato da `UI_3D_Manager`. `GameSettings.MasterVolumeFactor/MusicVolumeFactor/EffectsVolumeFactor` su PlayerPrefs |
| `LoadingScreenManager.cs` | Overlay di caricamento persistente con fade |
| `DelayedActionButton.cs` | Sostituto globale di `UnityEngine.UI.Button` (stile + delay click) |
| `RectTransformHaloFollower.cs` | Halo direzionale della barra energia (shader `EnergyBarUI`) |
| `SpeedLinesEffect.cs` | Speed lines su `VehiclePivot` guidate da energia e velocità |
| `DynamicMenuManager.cs` | Legacy: definisce `MenuStep`/`MenuStepName` |

### Editor tools (`Assets/Scripts/Editor/`)

| Script | Scopo |
|--------|-------|
| `TrackSceneValidator.cs` | `Tools/ZGR/Validate Active Track Scene`: controlla riferimenti RaceManager, checkpoint, collider CPU, presentazione, soundtrack, hover layer, lighting, registrazione in Build Settings / `trackSceneDataList` (template `/_Template/` escluso). Invocabile via `TrackSceneValidator.Validate(scene, errors, warnings)` |
| `CameraMovementDrawer.cs` | PropertyDrawer per `CameraMovement` |
| `LayeredLitGUI.cs` | Inspector di `ZGR/Layered Lit`: add/remove/move livelli, slot metallic/smoothness/occlusion (rebake automatico via `LayeredLitSurfaceMapBaker.cs`); `ValidateMaterial` → `SetupMaterial()` deriva TUTTE le keyword dalle proprietà (non impostarle a mano) |

### Shader `ZGR/Layered Lit` (`Assets/Shaders/LayeredLit/`)

HLSL scritto a mano (non Shader Graph), URP 17.3 Forward+: fino a 5 livelli PBR (albedo, metallic/smoothness/occlusion map separate che `LayeredLitSurfaceMapBaker` impacchetta in `<Material>_L<n>_SurfaceMap.png` (R metal, G AO, A smooth) — i sorgenti stanno nello `userData` del .meta del materiale, non come proprietà, così non finiscono in build —, normal, emission, UV set, scroll) composti con blend op per livello (Normal/Add/Subtract/Multiply/Screen/Overlay/Min/Max/Difference), normal blend (Replace/Detail RNM/Ignore) e maschera per livello: `_Lx_MaskMap` in scala di grigi (bianco = livello applicato, nero = tagliato; tiling/UV set/scroll propri; Mask Mode Relative = moltiplicata per la maschera effettiva del livello sotto, Absolute = solo la propria; opacity sempre esclusa dalla catena; le maschere condividono un sampler inline trilinear/repeat per restare sotto i 16 sampler, quindi Wrap/Filter della texture maschera sono ignorati), oppure vertex color o albedo alpha, con levels/invert/opacity. Illuminazione calcolata una volta sulla superficie composta. Pass: ForwardLit, ShadowCaster, DepthOnly, DepthNormals, Meta (no GBuffer: renderer Forward+). Ottimizzato per ARM: UV nel vertex, interpolatori/texture compilati solo se usati, `half`. I pass ricalcano i file URP `Lit*Pass.hlsl` → ricontrollare dopo upgrade URP. Esempio: `Assets/Materials/LayeredLit_Example.mat`.

### Utility (`Assets/Scripts/Utils/`, `Assets/Scripts/Game/`)

| Script | Scopo |
|--------|-------|
| `Utils.cs` | `IsValid(Vector3)`, `ExpDecay(float/Vector3/Quaternion)` — usare ovunque per smooth |
| `CameraPhysicalMotion.cs` | Bob/sway camera con Perlin noise |
| `MagneticOnStart.cs` | Editor tool: snap oggetto a superficie con `[ContextMenu]` |
| `MagneticSpawner.cs` | Placement procedurale su curva/superficie (checkpoint, decorazioni) |
| `FPSCounter.cs` | Debug overlay FPS/DeltaTime/FixedUpdate |
| `FloatInTrack.cs` | Hover test per oggetti non-veicolo |
| `SimpleMove.cs` / `SimpleRotate.cs` | Movimento/rotazione test |
| `FakeMoveLoop.cs` | Movimento ciclico test |
| `RandomPrefabSpawner.cs` | Spawner prefab casuale test |
| `LoadSceneOnAnyKey.cs` | Skip scene su qualsiasi tasto |

---

## Tipi Dati Serializzabili

| Tipo | Campi Principali |
|------|-----------------|
| `CustomAudioEffect` | `AudioSource`, `basePitch`, `baseVolume`, `volumeFactor` |
| `GlowEffectSettings` | `intensity`, `fresnelPower`, `glowColor` (HDR) |
| `CameraMovement` | `CameraMovementType`, `originTransform`, `factor`, `duration` |
| `DifficultySettings` | `globalDifficulty`, `goFasterLevel [0-3]`, `goSlowerLevel [0-3]` |
| `PlayerCollisionInfo` | `otherCollider`, `collisionPoint`, `collisionNormal`, `penetrationDepth` |
| `PlayerRaceData` | posizione, checkpoint, giro, tempo giro, lap times |
| `MenuStep` | `MenuStepName`, `StepUI`, `StepCameraPosition` |

---

## Enum Importanti

```csharp
// RaceManager
enum RaceMode    { Test, TimeTrial, RaceSingleplayer, RaceMultiplayer, SpectatorRace, Demo }

// RaceSettings
enum SessionMode { SingleRace, Trophy }
enum RacePhase   { None, Presentation, CountDown, Race, Results }
enum RacePhaseEvent { Start, PresentationEnd, RaceStart, RaceEnd }

// GameSettings
enum InputMode   { GamepadOnly, KeyboardOnly }
enum FPS_Settings { VSync, free, Hz120, Hz60, Hz30 }
enum QualityLevel { Low, Medium, High }

// PlayerData
enum InputIndex  { HID0, HID1, HID2, HID3, CPU }

// Item/Zone
enum ItemType    { Undefined, Turbo, UpgradeSpeed, UpgradeAcceleration, UpgradeManeuverability, EnergyRecharge }
enum ZoneType    { Undefined, Turbo, Recharge, Damage }
enum CheckpointTypeEnum { CornerStart, CornerMid, CornerEnd, Turbo, Item, Recharge }

// RaceDifficultyManager
enum GlobalDifficulty { easy, normal, hard }

// CameraManager / FeedBackManager
enum CameraPositionMode { Normal, Turbo }
```

---

## Note Tecniche Importanti

- **Naming veicolo**: gli identifier usano `Vehicle` (in precedenza era presente il typo `Veichle`, corretto in tutto il codebase il 2026-08-31 — mantenere `Vehicle` per coerenza)
- **Split-screen**: `CameraManager.GetViewportRect()` calcola `Rect` viewport per 1P (full), 2P (left/right), 3P (top-left, top-right, bottom-full), 4P (quadranti)
- **Rubber-banding**: `RaceDifficultyManager` usa `goFasterLevel`/`goSlowerLevel` per adattare moltiplicatori AI ogni secondo
- **Energia**: in `PlayerStats`, mode `itemStats` usa item buffer (`Queue<ItemType>`, size 3); mode `energyOnlyStats` usa solo energia senza item
- **Checkpoint generation**: `RaceManager.GenerateCheckpointsFromCurve()` è un metodo Editor (~1000 LOC) che genera checkpoint da CSV Blender
- **Spatial audio**: AI usa 3D spatial blend, umani usano 2D; volume scalato su `playerAmount`
- **Glow**: `VehicleVisualEffects` usa `MaterialPropertyBlock` — non crea istanze materiale, sicuro per performance
- **`Button` globale**: esiste una classe `Button` nel namespace globale (menu 3D) che oscura `UnityEngine.UI.Button` — qualificare per esteso i tipi UI
- **Typo storici mantenuti**: campo `RaceManager.sountrackAudioSource`, cartella `Coutdown/`
- **CPUJob** è Burst-compiled; `CPUManager` evita allocazioni per frame (GC)
