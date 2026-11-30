# ExpAnimator Studio — Cross-Module Contract (INTERFACES.md)

> **READ THIS FILE FULLY BEFORE WRITING ANY MODULE.**
> Every module in `src/` must honor this contract exactly. Function names, argument
> orders, field names and signal payloads are **frozen** — other modules and UI panels
> call them blindly. If you need something not listed here, implement it locally inside
> your own module; do NOT invent cross-module APIs.

---

## 0. Product identity & coding standards

- Product: **ExpAnimator Studio** — open-source Roblox Studio animation & cutscene suite.
- Language: **Luau**, zero third-party dependencies (no Fusion, no Roact, no external libs).
- Indentation: **4 spaces**. Line width target ≤ 110 chars.
- Files: `*.luau`. Entry points end in `.server.luau` (Script) or `.client.luau` (LocalScript);
  everything else is a ModuleScript.
- Every file starts with the standard banner:

```lua
--[[
    ExpAnimator Studio — <Module Name>
    ------------------------------------------------------------------
    <2-6 lines: what this module owns and which Section-1 safety rules it enforces>
    License: MIT (see repository root)
]]
```

- **HARD RULE — plugin global isolation (Section 1, Rule 1):** the global `plugin`
  exists ONLY in `src/MainPlugin.server.luau`. Every other module receives the plugin
  reference through its `:Init(pluginRef, services)` call and stores it as
  `local pluginRef` (or reads `services.Plugin`). NEVER reference the global `plugin`
  outside the entry script. Static check greps for `plugin[:.]` outside MainPlugin.
- No deprecated APIs: never `wait()`, `spawn()`, `delay()` — use `task.wait()`,
  `task.spawn()`, `task.defer()`, `task.delay()`.
- All async Studio calls that may fail are wrapped in `pcall` with warn-on-failure.
- Never mutate the DataModel outside `services.History.Record(...)` (Section 1, Rule 6).
- English comments, production style: short section banners, and a `-- [Rule N]` citation
  wherever a Section-1 constraint shaped the code. No TODO/placeholder/stub — complete
  implementations only.
- Every ModuleScript ends with `return M`.
- Use `--!strict` ONLY if the file genuinely type-checks; otherwise omit (do not half-type).

---

## 1. Init protocol (Rule 1)

`MainPlugin.server.luau` constructs each module table, collects them into one
`services` table, then calls `Init` on every module and finally `Start` on every module
that defines it. Teardown runs in reverse construction order via each module's
`Destroy()` (all modules define `Destroy`, even if it only disconnects a Maid).

```lua
local M = {}
M.Name = "RigController"
function M.Init(pluginRef, services) ... end   -- store refs, create Maids/Signals (no side effects)
function M.Start() ... end                      -- optional: connect signals, build listeners
function M.Destroy() ... end                    -- disconnect + restore + cleanup
return M
```

`services` contains every module keyed by short name:

```
Plugin, Config, Signal, Maid, Util, Theme, Icons, L, Undo, Easing,
KeyframeModel, TrackModel, Engine, Rigs, IK, Posing, PoseLib,
Camera, Frustum, MotionPath, Audio, Environment,
Gizmos, Selections, History, Projects, Importer, Cutscenes, Exporter,
Widget, UiLib, Toolbar, Timeline, Graph, Inspector, RigPanel, CameraPanel,
AudioPanel, ExportDialog, IsEditMode (function -> boolean)
```

`services.IsEditMode()` = `RunService:IsEditMode()` — use it everywhere Edit-vs-Play
behavior branches (Section 1, Rule 3).

---

## 2. Core utilities

### Core/Signal.luau
`Signal.new()` → signal object: `:Connect(fn) -> {Connected=true, Disconnect=fn, Connection=RBXScriptConnection-like}`,
`:Once(fn)`, `:Fire(...)`, `:Wait() -> ...`, `:DisconnectAll()`, `.HandlerCount`.

### Core/Maid.luau
`Maid.new()` → `maid:GiveTask(x)` (connection / Instance / function / table-with-Destroy / maid),
`maid:GivePromise?` no — keep sync. `maid:Clean()`, `maid:Destroy()` (alias), `maid.Items` (internal).

### Core/Config.luau
Pure constants table. Notable fields (frozen names):

```lua
Config.WIDGET_ID            = "ExpAnimatorStudioDock"
Config.WIDGET_MIN           = Vector2.new(700, 460)
Config.WIDGET_DEFAULT       = Vector2.new(980, 620)
Config.COREGUI_FOLDER       = "ExpAnimatorStudio_Gizmos"
Config.PROXY_NAMES          = { JointPivot = "...", IKEndEffector = "...", BoneProxy = "..." }
Config.SOUND_LAYER_NAME     = "__ExpPreviewSoundLayer"
Config.SOUND_PREFIX         = "__ExpPreview_"
Config.PROJECT_FILE_TYPES   = { "json", "txt" }
Config.AUTOSAVE_SECONDS     = 120
Config.DEFAULT_LENGTH       = 10      -- seconds
Config.DEFAULT_FPS          = 30
Config.MIN_PX_PER_SEC       = 4
Config.MAX_PX_PER_SEC       = 900
Config.DEFAULT_PX_PER_SEC   = 120
Config.TRACK_PANEL_WIDTH    = 214
Config.RULER_HEIGHT         = 26
Config.ROW_HEIGHT           = 22
Config.GRAPH_HEIGHT_DEFAULT = 240
Config.EASING_STYLES        = { "Linear", "Sine", "Quad", "Cubic", "Quart", "Quint", "Expo",
                                "Circ", "Back", "Elastic", "Bounce", "Stepped", "Smooth" }
Config.EASING_DIRECTIONS    = { "In", "Out", "InOut" }
Config.ANIMATION_PRIORITIES = { "Core", "Idle", "Movement", "Action" }  -- -> Enum.AnimationPriority
Config.PLUGIN_ACTIONS = {
  Toggle   = { Id = "ExpAnimatorToggle",    Text = "ExpAnimator: Toggle Window",  Status = "..." },
  PlayPause= { Id = "ExpAnimatorPlayPause", Text = "ExpAnimator: Play / Pause",   Status = "..." },
  Stop     = { Id = "ExpAnimatorStop",      Text = "ExpAnimator: Stop",           Status = "..." },
  AddKey   = { Id = "ExpAnimatorAddKey",    Text = "ExpAnimator: Add Key To All Tracks", Status = "..." },
  Save     = { Id = "ExpAnimatorSave",      Text = "ExpAnimator: Save Project",   Status = "..." },
}
Config.TRACK_KINDS = {  -- kind -> { Icon = glyph, ColorToken = theme token, Label }
  Motor = ..., Bone = ..., Part = ..., Camera = ..., Number = ...,
  Color = ..., Audio = ..., Event = ..., Environment = ...,
}
Config.ENVIRONMENT_PROPERTIES = {  -- ordered property descriptors for Environment tracks
  { Path = "game.Lighting", Property = "ClockTime", Type = "Number", Min = 0, Max = 24 },
  ... (Brightness, Ambient(Color), OutdoorAmbient(Color), FogColor(Color), FogStart, FogEnd,
       GeographicLatitude, ExposureCompensation, Atmosphere Density/Haze/Glare/Color/Decay
       entries flagged `Optional = true` when Atmosphere may not exist)
}
```

### Core/Icons.luau
`Icons.Get(name) -> string` glyph (BMP-safe geometric shapes only). Names:
`Play, Pause, Stop, Loop, Add, Remove, Key, KeyHollow, Undo, Redo, Eye, EyeOff, Camera, Audio, Event, Rig, Bone, Gear, Save, Open, Export, Import, Trash, Copy, Paste, Move, Rotate, IK, FK, Path, Frustum, Chevron, Check, Close, Warning, Info`.

### Core/Theme.luau
Studio ThemeService-aware (supports dark & light).

```lua
Theme.ThemeChanged: Signal            -- fired after Studio theme switches
Theme:Get(token: string) -> Color3    -- token list below (never nil)
Theme:IsDark() -> boolean
Theme:Bind(inst: Instance, prop: string, token: string)  -- auto restyle on theme change; tracked internally
Theme:Destroy()                        -- disconnect all binds
```

Tokens: `MainBackground, SecondBackground, ThirdBackground, Titlebar, Border, Text, SubText, Accent, AccentText, Playhead, Keyframe, KeyframeSelected, TrackRow, TrackRowAlt, GroupHeader, Grid, GridStrong, Marker, Error, Warning, Success, InputBackground, InputText, Hover, Pressed, SelectionSoft, DisabledText`.

`Accent` is `#17A2E8` on dark, `#0B71C0` on light. All other tokens map onto
`Enum.StudioStyleGuideColor` via `settings().Studio.Theme:GetColor(...)`.

### Core/Util.luau (frozen helpers)

```lua
Util.NewId() -> string
Util.DeepCopy(t) / Util.ShallowCopy(t) / Util.DeepEquals(a, b)
Util.CFrameToTable(cf) -> {px,py,pz,rx,ry,rz}      -- position + FromEulerAnglesYXZ radians
Util.TableToCFrame(t) -> CFrame
Util.ColorToTable(c) -> {r,g,b} / Util.ColorFromTable(t) -> Color3
Util.FormatTime(seconds) -> "0:07.35"
Util.Snap(t, fps) -> number                        -- nearest frame boundary
Util.Clamp(v, min, max) / Util.Lerp(a, b, t) / Util.Round(n, inc)
Util.GetInstance(path: string) -> Instance?        -- "game.Lighting.Atmosphere" safe resolve, never errors
Util.PathOf(inst) -> string                        -- absolute "game.X.Y"
Util.IsRigModel(model) -> boolean                  -- Humanoid or AnimationController inside
Util.GetLeafMotors(model) -> {Motor6D}             -- motors whose Part1 has no further motor child
Util.GetMotorWorldPivot(motor) -> CFrame           -- Edit: Part0.CFrame * motor.C0; Play: Part0.CFrame * motor.Transform
Util.GetBoneWorld(bone) -> CFrame                  -- bone.TransformedWorldCFrame (pcall fallback bone.WorldCFrame)
Util.IsValidSoundId(s) -> boolean                  -- ^rbxasset(id)?://
Util.SafeRaycast(origin, direction, exclude: {Instance}?) -> RaycastResult?
Util.TableCount(t) -> number / Util.IndexOf(t, v) -> number?
```

### Core/UndoStack.luau — **unlimited** internal timeline undo (Rule 6)

```lua
local Undo = UndoStack.new("ExpAnimatorTimeline")
Undo.Changed: Signal            -- (canUndo: boolean, canRedo: boolean)
Undo:Push(cmd)                  -- cmd = { Name = string, Undo = fn, Redo = fn,
                                --        Tag = string?,          -- coalescing key
                                --        CoalesceWindow = number? }  -- seconds, default 0.6
Undo:Undo() / Undo:Redo()       -- sets Undo.Busy = true while running; fires Changed
Undo:Clear() / Undo:CanUndo() / Undo:CanRedo() / Undo:Peek() -> cmd?
Undo.Busy: boolean              -- true while Undo()/Redo() executes; engine ops MUST no-op push when busy
Undo:GetStackDepth() -> number  -- unlimited depth (grows for the session; memory note in README)
```

Coalescing: a Push whose `Tag` equals the top entry's Tag within the window REPLACES the
top entry (keeps the original Undo fn, takes the new Redo fn) — used for slider drags,
playhead-attached key drags and numeric steppers.

---

## 3. Animation model

### Animation/EasingLibrary.luau

```lua
Easing.Sample(interpolation, style, direction, bezierIn: Vector2?, bezierOut: Vector2?, t) -> number
-- interpolation ∈ "Linear" | "Easing" | "Bezier" | "Constant"  (unknown -> Linear)
Easing.List() -> {string}                       -- every registered style name
Easing.Get(name) -> (fn(t) -> number)?          -- normalized In function
Easing.Register(name, fn)                       -- normalized fn: f(0)=0, f(1)=1
Easing.Ease(style, direction, t) -> number      -- convenience (direction wrapper)
Easing.Bezier(p1x, p1y, p2x, p2y, t) -> number  -- cubic bezier solve, clamped y to [0,1]
Easing.Categories() -> { {Name=, Styles={...}} } -- for Inspector dropdown grouping
```

Must implement (normalized In forms): Linear, Stepped, Smooth, Sine, Quad, Cubic, Quart,
Quint, Expo, Circ, Back, Elastic, Bounce — each available via direction wrapper In/Out/InOut.

### Animation/KeyframeModel.luau

```lua
local key = KeyframeModel.new{
  Time = number, Value = any,                 -- CFrame | number | Color3 | string (Audio/Event payload id)
  Interpolation = "Easing",                   -- "Linear" | "Easing" | "Bezier" | "Constant"
  EasingStyle = "Cubic", EasingDirection = "Out",
  BezierIn = Vector2.new(0.4, 0), BezierOut = Vector2.new(0.6, 1),
  Data = table?,                              -- Audio: {SoundId, Volume, Speed, Loop, Offset, Length}
                                              -- Event: {Name = string}
}
key.Id / key.Time / key.Value / key.Interpolation / key.EasingStyle / key.EasingDirection
key.BezierIn / key.BezierOut / key.Data
key.Changed: Signal                            -- fired on any property change
key:SetTime(t) / key:SetValue(v) / key:SetEasing(style, dir) / key:SetInterpolation(mode)
key:SetBezier(inV2, outV2) / key:SetData(tbl)
key:Clone() -> key / key:Serialize() -> table
KeyframeModel.Deserialize(tbl) -> key
```

### Animation/TrackModel.luau

```lua
local track = TrackModel.new{
  Name = string, Kind = Kind,                 -- "Motor"|"Bone"|"Part"|"Camera"|"Number"|"Color"|"Audio"|"Event"|"Environment"
  TargetPath = string,                        -- absolute instance path ("game.Workspace.Dummy")
  Property = string,                          -- Motor: display joint name | Bone: bone name | Part: "CFrame"
                                              -- Camera: "CFrame" | Number/Color/Environment: property name | Audio/Event: ""
  RigId = string?, RigTarget = string?,       -- rig link for Motor/Bone (RigTarget = motor display name / bone name)
  Enabled = true, Color = Color3?,
}
track.Id / track.Name / track.Kind / track.TargetPath / track.Property / track.RigId
track.RigTarget / track.Enabled / track.Color
track.Keys                                     -- internal sorted array; UI uses track:GetKeys()
track.KeyAdded: Signal(key) / track.KeyRemoved: Signal(key) / track.KeyChanged: Signal(key)
track.Changed: Signal()                        -- structural change (rename, enabled toggle...)
track:AddKey(time, value, overrides?) -> key   -- replaces existing key at same snapped time
track:RemoveKey(key) / track:GetKeys() -> {key}  -- sorted by Time, do not mutate
track:KeyAt(time) -> key?                      -- exact hit (epsilon 1e-3)
track:PrevKey(time) -> key? / track:NextKey(time) -> key?
track:KeysInWindow(t0, t1) -> {key}
track:MoveKey(key, newTime)                    -- re-sorts; keeps order invariant
track:Sample(time) -> value?                   -- nil only when zero keys; single key -> its value
                                               -- eased blend via Easing.Sample of LEFT key
track:HasKeyNear(time, tol) -> boolean
track:KeyCount() -> number
track:SetEnabled(b) (fires Changed)
track:Clone() -> track / track:Serialize() -> table
TrackModel.Deserialize(tbl) -> track
TrackModel.KINDS -> same table as Config.TRACK_KINDS (icon/color/label metadata)
```

### Animation/TimelineEngine.luau — central state machine

Fields:

```lua
Engine.Playhead: number        Engine.Length: number      Engine.Fps: number
Engine.Loop: boolean           Engine.Speed: number       Engine.Snap: boolean
Engine.Playing: boolean        Engine.Markers: { {Time=, Name=} }
Engine.Selected: { {TrackId=string, KeyId=string} }
```

Signals (payloads frozen):

```lua
Engine.PlayheadChanged: Signal(time: number)
Engine.PlayingChanged: Signal(playing: boolean)
Engine.ProjectChanged: Signal()                 -- new/loaded project
Engine.TrackAdded: Signal(track) / Engine.TrackRemoved: Signal(track)
Engine.TrackReordered: Signal()
Engine.KeysChanged: Signal(track)               -- any key add/remove/edit on that track
Engine.SelectionChanged: Signal()
Engine.MarkersChanged: Signal()
Engine.StateChanged: Signal()                   -- length/fps/snap/loop/speed/track toggles
Engine.RigsInvalidated: Signal()                -- rig bind/unbind (RigPanel refreshes)
```

Methods:

```lua
Engine:NewProject(name?) / Engine:LoadProject(tbl) / Engine:SerializeProject() -> table
Engine:AddTrack(track) / Engine:RemoveTrack(track) / Engine:GetTracks() -> {track}
Engine:GetTracksOfKind(kind) / Engine:TrackById(id) -> track? / Engine:FindTrack(pred) -> track?
Engine:EnsureTrack(props) -> track              -- match by Kind+TargetPath+Property(+RigTarget) else create
Engine:ClearTracksForRig(rigId) / Engine:ClearTracksForTarget(path)
Engine:LinkTracksForRig(rigId, model)           -- Rigs calls after BindRig: re-link stale RigIds by model path
Engine:GetGroupedTracks() -> { {Name=string, Kind=string, Tracks={track}, Collapsible=true} }
Engine:SetPlayhead(t)                           -- snaps (Snap), clamps [0, Length], appliers("Scrub"), PlayheadChanged
Engine:Play() / Engine:Pause() / Engine:Stop() / Engine:TogglePlay() / Engine:StepFrames(n)
Engine:SetLength(t) / Engine:SetFps(n) / Engine:SetLoop(b) / Engine:SetSpeed(n) / Engine:SetSnap(b)
Engine:RegisterApplier(name, fn)                -- fn(time: number, mode: "Scrub"|"Play")
Engine:AddMarker(t, name) / Engine:RemoveMarker(index) / Engine:GetMarkers()
-- selection
Engine:SelectKey(trackId, keyId, additive?) / Engine:ClearSelection() / Engine:IsSelected(trackId, keyId)
Engine:GetSelectedKeys() -> { {Track=track, Key=key} }
-- undo-aware key operations (skip pushing while Undo.Busy)
Engine:AddKeyWithUndo(track, time, value, overrides?) -> key
Engine:AddKeyAllWithUndo()                      -- "K": stamp every enabled animatable track at playhead
Engine:DeleteSelectedWithUndo() / Engine:DuplicateSelectedWithUndo(offset?)
Engine:MoveSelectedKeysWithUndo(deltaTime)      -- clamps to [0, Length], coalesced Tag "move-selected"
Engine:SetKeyValueWithUndo(key, value)
Engine:SetKeyEasingWithUndo(key, style, dir)
Engine:SetKeyInterpolationWithUndo(key, mode)
Engine:SetKeyBezierWithUndo(key, inV2, outV2)
Engine:SetKeyTimeWithUndo(key, newTime)
```

Playback loop: `RunService.Heartbeat` while `Playing` (works in Edit mode); advances
`Playhead += dt * Speed`, loops at Length or auto-stops; calls appliers with "Play" each
frame and fires PlayheadChanged. `Stop()` → Pause + Playhead=0 + appliers("Scrub") +
`Rigs:ResetAllBindPoses()` + `Camera:DisablePreview()` + `Audio:StopAll()` are wired in
`Engine.Stop` directly (Engine owns the stop sequence).

---

## 4. Rigs, posing, IK

### Animation/RigController.luau — Section 1 Rule 3 owner

```lua
Rigs:BindRig(model: Model?) -> rigId: string?, errorMessage: string?   -- nil model = current filtered Selection
Rigs:UnbindRig(rigId)            -- restores bind pose, drops rig record (tracks stay)
Rigs:UnbindAll()                 -- restore everything (Stop/Close/Unload path)
Rigs:ResetBindPose(rigId) / Rigs:ResetAllBindPoses()
Rigs:GetRigs() -> { {Id=, Model=, Name=, JointCount=, BoneCount=, Parts={part...}} }
Rigs:FindRigByInstance(inst) -> rigId?           -- model or any descendant
Rigs:GetMotor(rigId, displayJointName) -> Motor6D?
Rigs:GetBone(rigId, boneName) -> Bone?
Rigs:GetMotors(rigId) -> {Motor6D} / Rigs:GetBones(rigId) -> {Bone}
Rigs:GetJointNames(rigId) -> {string}            -- unique display names (dup motor names get " (2)" suffixes)
Rigs:GetBoneNames(rigId) -> {string}
Rigs:GetRestC0(rigId, displayJointName) -> CFrame
Rigs:GetPartRest(rigId, part) -> CFrame?         -- snapshot for Part-animation support
Rigs:RegisterPart(rigId, part)                   -- snapshot part.CFrame for restore
Rigs:ApplyPose(rigId, poseMap)                   -- keys: "M:"..jointName / "B:"..boneName / "P:"..partPathName
                                                 -- Edit mode: motor.C0 = restC0 * t   (snapshot NEVER overwritten)
                                                 -- Play mode: motor.Transform = t
                                                 -- Bones (both modes): bone.Transform = t
Rigs:GetCurrentPose(rigId) -> poseMap            -- inverse sample (Edit: restC0:Inverse()*C0; Play: Transform)
Rigs:SamplePoseAt(rigId, time) -> poseMap        -- from this rig's Motor/Bone tracks
Rigs.GetMode() -> "Edit"|"Play"                  -- thin wrapper over services.IsEditMode()
```

Enforced invariants (quote them in comments): restC0 snapshot is captured once at
BindRig and NEVER rewritten; `C0 = restC0 * animTransform` only; `Reset/Stop/Close/
Unloading` restore `C0 = restC0`, `bone.Transform = CFrame.identity`, animated part
CFrames to snapshot.

### Animation/IKController.luau

```lua
IK:GetChains(rigId) -> { {Name=string, Joints={string,...},     -- joint display names root->leaf
                          Segments={number,...}, Effector=string, Pole=Vector3?} }
IK:SetActiveChain(rigId, index) / IK:GetActiveChain(rigId) -> index?
IK:BeginDrag(rigId, chainIndex)                                  -- proxy part + Handles via Gizmos (Rule 5)
IK:EndDrag()                                                     -- releases handles, commits one Undo command
IK:SetPoleHint(rigId, chainIndex, worldPos: Vector3?)            -- nil = auto (elbow/knee outward)
```

Solver: analytic two-bone for 2-segment chains (law of cosines + pole hint), FABRIK for
longer chains; positions → per-joint world CFrame via `CFrame.lookAt(cur, next, up)` →
`anim = (Part0.CFrame * restC0):Inverse() * jointWorld`. Drag commit = single coalesced
undo command capturing pose before/after (Rule 6 internal stack).

### Views/PosingController.luau

```lua
Posing:SetActiveRig(rigId) / Posing:GetActiveRig() -> rigId?
Posing:SetActiveJoint(target: string)            -- "M:Right Shoulder" | "B:BoneName"
Posing:GetActiveJoint() -> string?
Posing:SetMode("FK" | "IK")
Posing:GetMode() -> string
Posing:BeginJointDrag()                          -- FK: proxy at joint pivot, ArcHandles rotate (Handles for Bones/Parts move)
Posing:EndJointDrag()                            -- releases gizmos, commits undo
Posing:GetCurrentAnim(rigId, target) -> CFrame   -- current animTransform ("M:"/"B:"/"P:" aware)
Posing.JointActivated: Signal(rigId, target)     -- UI hint signal
```

Drag math: world delta `D` from handle; rotation-only for motors (FK): `newAnim = D * anim`;
bones/parts translate too. Every drag frame calls `Rigs:ApplyPose` (Edit-mode C0 path — Rule 3).

### Animation/PoseLibrary.luau

```lua
PoseLib:SavePose(rigId, name) -> ok, err?        -- persists via injected pluginRef:GetSetting (zero-dep storage)
PoseLib:ListPoses() -> { {Name=, RigName=, JointCount=, Created=} }
PoseLib:DeletePose(name) -> ok
PoseLib:ApplyToRig(rigId, name)                  -- viewport only (no keys)
PoseLib:StampToTimeline(rigId, name)             -- writes/updates keys at playhead on Motor/Bone tracks (undo-aware)
PoseLib:CopyPose(rigId) / PoseLib:PastePose(rigId, stampToTimeline?)
```

---

## 5. Camera, audio, environment

### Cameras/CameraController.luau

```lua
Camera:EnsureTracks()                            -- lazily creates Camera CFrame track (Kind "Camera",
                                                 -- TargetPath "game.Workspace.CurrentCamera", Property "CFrame")
                                                 -- + FieldOfView Number track; returns (cframeTrack, fovTrack)
Camera:KeyFromView(time?)                        -- keys both tracks from workspace.CurrentCamera (undo-aware)
Camera:EnablePreview(bool) / Camera:IsPreviewEnabled() -> boolean
Camera:DisablePreview()                          -- restore snapshot: CameraType/CFrame/FieldOfView (Rule 6)
Camera:ApplyAt(time, mode)                       -- registered as Engine applier "Camera"
Camera:FocusKey(key)                             -- Engine:SetPlayhead(key.Time)
Camera:GetCFrameTrack() -> track? / Camera:GetFovTrack() -> track?
```

### Cameras/FrustumGizmo.luau

```lua
Frustum:SetVisible(bool) / Frustum:IsVisible() -> boolean
Frustum:Update()    -- WireframeHandleAdornment (via Gizmos) adorned to workspace.Terrain drawing the
                    -- frustum of the camera key nearest the playhead; AlwaysOnTop = true AND ZIndex = -1 (Rule 5)
Frustum:Destroy()
```

### Views/MotionPathRenderer.luau

```lua
MotionPath:SetVisible(bool) / MotionPath:IsVisible() -> boolean
MotionPath:SetShowParts(bool)                    -- include Part tracks
MotionPath:Update()                              -- camera path polyline (AddPath) + key markers (AddBox),
                                                 -- throttled redraw on KeysChanged/PlayheadChanged
MotionPath:Destroy()
```

### Audio/AudioController.luau — Section 1 Rule 4 owner

```lua
Audio:EnsureAudioTrack(name?) -> track           -- Kind "Audio" (one track per sound role)
Audio:PlaceSoundKey(track, time, soundId, data?) -> key   -- Data {Volume, Speed, Loop, Offset, Length}
Audio:PlayKey(track, key)                        -- clone Sound into services.Widget.SoundLayer (Rule 4:
                                                 -- PluginGui descendants can Play/Pause/Stop/Volume/Speed/TimePosition
                                                 -- in Edit Mode); TimePosition = Playhead - key.Time (+Offset)
Audio:PauseAll() / Audio:StopAll()               -- StopAll destroys every preview clone (Stop/Unload path)
Audio:SyncToPlayhead()                           -- scrub sync: seek/pause/stop clones per window math
Audio:GetSoundLength(soundId) -> number          -- cached; ContentProvider preload + sound.Loaded (8s timeout)
Audio:SetMasterVolume(v) / Audio:GetMasterVolume() -> number
Audio.ActiveClones -> internal map               -- never parent preview sounds outside Widget.SoundLayer
```

### Environment/EnvironmentController.luau

```lua
Environment:Snapshot()                           -- once at Start: Lighting (+Atmosphere) current values (Rule 6)
Environment:Restore()                            -- restore snapshot (Stop/Unload)
Environment:CreatePropertyTrack(descriptorIndex) -> track   -- from Config.ENVIRONMENT_PROPERTIES
Environment:ApplyAt(time, mode)                  -- registered as Engine applier "Environment"
```

---

## 6. Viewport gizmos & selection — Section 1 Rule 5 owner

### Views/GizmoManager.luau

```lua
Gizmos:AcquireProxy(name) -> Part                -- "JointPivot" | "IKEndEffector" | "BoneProxy"
                                                 -- single reusable invisible Part per name parented to
                                                 -- workspace.CurrentCamera; props: Archivable=false, Anchored=true,
                                                 -- CanCollide/CanQuery/CanTouch=false, Transparency=1, Size=Vector3.one
                                                 -- (PVInstance adornee workaround: Bones cannot be adorned directly)
Gizmos:ReleaseProxy(name)                        -- destroy that proxy (deselect path)
Gizmos:GetHandles(props) -> Handles              -- props {Adornee=, Mode=?}; parent CoreGui folder
Gizmos:GetArcHandles(props) -> ArcHandles
Gizmos:SphereAdornment(props) -> SphereHandleAdornment
Gizmos:CreateWireframe(props) -> WireframeHandleAdornment   -- adorned to workspace.Terrain by default,
                                                 -- AlwaysOnTop=true with ZIndex=-1 (Rule 5 dimming bug note)
Gizmos:ReleaseHandles()                          -- destroy Handles/ArcHandles/Sphere adornments
Gizmos:CleanupAll()                              -- destroy folder + everything (unload path)
Gizmos.ProxySynced: Signal(name)                 -- informational
```

### Views/SelectionController.luau

```lua
Selections:GetFiltered() -> {Instance}           -- Rule 5: skips nil/Terrain/locked/unsupported/ProxyAttachments
Selections:GetRigModel() -> Model?               -- first filtered rig model (or ancestor of selection)
Selections.Changed: Signal(filtered)
Selections:Select(insts)                         -- safe Selection:Set wrapper (pcall)
```

Clicking empty sky/background must never error — all filtering is nil-tolerant.

---

## 7. Data, history, project IO

### Data/HistoryBridge.luau — Section 1 Rule 6 owner

```lua
History.Record(name, fn, ...) -> ok: boolean, result...  
-- ChangeHistoryService:TryBeginRecording(name, name) -> recordingId?
--   id → pcall(fn) → FinishRecording(id, Enum.FinishRecordingOperation.Commit | .Cancel)
--   nil (playtest / busy) → still pcall(fn), warn once
History.Waypoint(name)                            -- SetWaypoint pcall fallback
History.HasRecording -> internal guard            -- never nest recordings
```

### Data/ProjectSerializer.luau

```lua
Projects.Save() -> ok, msg                       -- Engine:SerializeProject -> JSON
                                                 -- try StudioService:PromptExportFileAsync / :PromptExportFile (pcall, existence-checked)
                                                 -- fallback: StringValue "<name>.expscene.json" into ServerStorage via
                                                 -- History.Record + select it + dialog note (Rule 6)
Projects.Load() -> ok, msg                       -- StudioService:PromptImportFileAsync(Config.PROJECT_FILE_TYPES)
                                                 -- File:GetBinaryContents -> JSONDecode -> Engine:LoadProject (undoable-free)
Projects.PasteLoad(json: string) -> ok, msg      -- dialog-paste fallback
Projects.Autosave()                              -- pluginRef:SetSetting("AutoSave", json) every Config.AUTOSAVE_SECONDS
Projects.RestoreAutosave() -> ok, msg?
Projects.LastSaveSummary() -> string
```

### Data/Importer.luau

```lua
Importer.ImportKeyframeSequence(ks: KeyframeSequence?) -> ok, summary|err
-- nil ks = filter Selection (safe); walk Keyframes → Pose tree; match Poses to bound rig by Part1 name
-- (Rigs:GetMotors / Part1.Name); build/update Motor tracks with easing from Pose.EasingStyle/Direction
Importer.ImportExpProject(json: string) -> ok, msg   -- delegates to Projects.PasteLoad
```

### Data/CutsceneSerializer.luau

```lua
Cutscenes.BuildConfig() -> table                 -- {Name, Version=1, Length, Loop, Fps,
                                                 --  Rigs={{Id, Path}},
                                                 --  Shots={{Time, Duration, CFrame, EndCFrame?, Fov?, EndFov?,
                                                 --    EasingStyle, EasingDirection}} (folded from Camera tracks; Player reads Shots only),
                                                 --  Tracks compact (Motor/Bone only): {Kind, Path, Property, RigTarget?,
                                                 --  Keys={{t, v (CFrame->{px,py,pz,rx,ry,rz} | number), e={style,dir}}}},
                                                 --  Environment={{Path, Property, Type, Keys={{t,v}}}},
                                                 --  Audio={{Track, SoundId, Volume, Speed, Loop, Offset, Time}},
                                                 --  Events={{t, name}}, Markers?}
                                                 --  Audio={{Track, SoundId, Volume, Speed, Loop, Offset, Time}},
                                                 --  Events={{t, name}}}
Cutscenes.EncodeCFrame(cf) -> table / Cutscenes.DecodeCFrame(t) -> CFrame
Cutscenes.ConfigToJson(tbl) -> string / Cutscenes.ConfigFromJson(s) -> table?
```

### Export/Exporter.luau

```lua
Exporter.ExportKeyframeSequence(rigId, name, priority: string, loop: boolean) -> KeyframeSequence?, err?
-- History.Record wrapped (Rule 6). Keyframes at union of Motor-track times; root Pose = root part,
-- child Poses per motor (Pose.CFrame = animTransform, EasingStyle/Direction, Weight 1).
-- Bone tracks: skipped with warn list (KeyframeSequence cannot represent Bones).
Exporter.BuildRuntimeBundle(name, parentFolder: Instance?) -> Folder?, err?
-- History.Record wrapped. Folder: StringValue "Config" (JSON), ModuleScript "CutscenePlayerModule",
-- Script "CutsceneRunner", LocalScript "CutsceneClient" — sources injected by MainPlugin at Init.
Exporter.GetRuntimeSources() -> {Module=string, Runner=string, Client=string}
```

---

## 8. UI layer

### UI/WidgetManager.luau — Section 1 Rules 2 + 4 owner

```lua
Widget.Widget: DockWidgetPluginGui      -- created in Start(): async-with-fallback:
                                        -- local widget = if pluginRef.CreateDockWidgetPluginGuiAsync
                                        --   then pluginRef:CreateDockWidgetPluginGuiAsync(Config.WIDGET_ID, info)
                                        --   else pluginRef:CreateDockWidgetPluginGui(Config.WIDGET_ID, info)
                                        -- wrapped in pcall; Title "ExpAnimator Studio"
Widget.Root: Frame                      -- fullsize container; children: TitleBar area owned by panels,
                                        -- plus hidden Widget.SoundLayer Frame (Rule 4 preview-sound container)
Widget.SoundLayer: Frame                -- Visible=false, Name=Config.SOUND_LAYER_NAME
Widget.IsVisible() -> boolean
Widget:Toggle() / Widget:Open() / Widget:Close()
Widget:BindInput(handlers) -> cleanupFn -- handlers {OnInputBegan?, OnInputChanged?, OnInputEnded?,
                                        -- OnWheelForward?, OnWheelBackward?} — dispatch in registration order
                                        -- until a handler returns true (claims). Rule 2: ALL widget-surface
                                        -- input goes through widget.InputBegan/InputChanged/InputEnded/
                                        -- MouseWheelForward/MouseWheelBackward, NOT UserInputService.
Widget:BindToCloseCleanup(fn)
Widget:CreatePluginMenu(id, title, icon?) -> PluginMenu   -- pluginRef:CreatePluginMenu
Widget.ThemeChanged: Signal
Widget.VisibilityChanged: Signal(visible)
Widget:Destroy()
```

### UI/UiLib.luau — zero-dependency widget factory

```lua
UiLib.make(className, props, children?) -> Instance     -- props applied in order; special keys:
        -- CornerRadius=UDim, Stroke={Color=token,...}, List={...UIListLayout props}, Padding=table
        -- automatic Theme:Bind for BackgroundColor3/TextColor3/etc when value is a token STRING
UiLib.Frame(props) / UiLib.Label(text, props) / UiLib.Button(text, props{OnClick, Primary?, Danger?})
UiLib.IconButton(iconName, props) / UiLib.TextBox(props{Placeholder, OnChanged, Numeric?, MaxLength?})
UiLib.NumberBox(props{Value, Min?, Max?, Step?, OnCommit(value), Precision?})   -- coalesced undo if props.UndoTag
UiLib.Slider(props{Value, Min, Max, OnChanged(value), OnCommit?, UndoTag?})     -- drag pushes coalesced undo
UiLib.Checkbox(props{Checked, OnChanged, Label?}) / UiLib.Dropdown(props{Options={{Value,Text}}, Value, OnChanged})
UiLib.Row(parent, props) -> Frame          -- horizontal UIListLayout row
UiLib.Section(parent, title) -> Frame      -- collapsible section w/ header
UiLib.ScrollList(parent, direction?) -> {Frame=, Layout=}   -- auto canvas sizing
UiLib.Separator(parent) / UiLib.Spacer(parent, size)
UiLib.Popup(parent, pos, items{{Text=, OnClick=, Divider?}})    -- transient context popup (auto-dismiss)
UiLib.Destroy()                            -- Maid teardown (theme binds) on unload
```

### UI/ToolbarUI.luau
`Toolbar:Build(parent)` renders the top bar: New / Open / Save / Undo / Redo | Play /
Pause / Stop / Loop | speed Dropdown | time Label (Util.FormatTime) | Length / FPS
NumberBoxes | Snap checkbox | zoom controls delegated to panels | IK mode toggle
(views Posing) | Camera preview toggle | Frustum + Path toggles | Export button (opens
ExportDialog). Subscribes Engine.PlayingChanged / Undo.Changed internally to restyle.

### UI/TimelineUI.luau (dope sheet)

```lua
Timeline:Build(parent)      -- left track panel (Config.TRACK_PANEL_WIDTH) + ruler + canvas
Timeline:RefreshTracks()    -- full rebuild from Engine:GetGroupedTracks()
Timeline:TimeToPixel(t) -> number / Timeline:PixelToTime(x) -> number
Timeline:GetView() -> {Start=, Span=}       -- visible window in seconds
Timeline:SetZoom(pxPerSec, anchorTime?)     -- Rule 2: zoom anchored at cursor when wheel-driven
Timeline:GetCanvas() -> GuiObject           -- the interactive canvas frame (input target)
```

Mandatory behaviors (Rule 2): vertical line grid adaptive to zoom; ruler numbers;
drag playhead (scrub via Engine:SetPlayhead); marquee box-select with InputBegan→
InputChanged→InputEnded on the canvas; middle-mouse pan; MouseWheelForward/Backward
zoom **around cursor**; key diamonds draggable with snap; multi-select via ctrl;
right-click → Widget:CreatePluginMenu (Set Time, Delete, Duplicate, Easing submenu,
Copy/Paste keys); track rows: visibility eye, kind icon chip, name, lock? (enabled
toggle only); group headers collapsible. All key ops go through Engine undo-aware calls.

### UI/GraphEditorUI.luau (curve editor)

```lua
Graph:Build(parent)     -- bottom-left panel, Visibility toggled by Toolbar button
Graph:SetVisible(bool) / Graph:IsVisible() -> boolean
Graph:Refresh()         -- rebuild curves for selected tracks (CFrame -> X/Y/Z + Euler channels,
                        -- Number/Color channels, Camera FOV)
```

Curve polylines sampled 80×/screen; y-range auto-fit per visible channel set (shared
channels row above canvas: X Y Z RX RY RZ | R G B | Value). Selected keys show tangent
handles (BezierIn/Out); dragging a handle converts Interpolation to "Bezier" and calls
Engine:SetKeyBezierWithUndo (coalesced per drag session); clicking curve adds key;
marquee select; right-click → menu (Auto / Linear / Constant / Custom tangents).
All input on the graph canvas GuiObject per Rule 2 (wheel zoom around cursor, middle pan).

### UI/InspectorUI.luau

```lua
Inspector:Build(parent) / Inspector:Refresh() / Inspector:SetVisible(bool)
```

Sections: Time NumberBox (Engine:SetKeyTimeWithUndo); value editors per kind —
CFrame (pos XYZ + euler deg NumberBoxes + "Capture from viewport" button →
Rigs:GetCurrentPose/CurrentCamera), Number (value), Color (RGB sliders), Audio
(SoundId TextBox + Volume/Speed/Offset NumberBoxes + Loop checkbox), Event (Name);
Easing style Dropdown (grouped), direction Dropdown, interpolation Dropdown;
easing preview canvas (draws curve + animated dot via Heartbeat — works in Edit mode);
"Apply easing to track" button. Multi-selection edits apply to all selected keys.

### UI/RigPanelUI.luau

```lua
RigPanel:Build(parent) / RigPanel:Refresh() / RigPanel:SelectJoint(target: string)
```

Sections: [Add Rig From Selection] button; rig list (name, joint/bone counts, [Reset
Bind Pose], [Remove]); per-rig joint tree (motors then bones) → click selects for
Posing (`RigPanel:SelectJoint`); FK/IK mode row; IK chain Dropdown + Pole hint note;
Pose Library (name TextBox + [Save Pose], list rows [Apply] [Stamp], [Copy]/[Paste],
[Delete]).

### UI/CameraPanelUI.luau

```lua
CameraPanel:Build(parent) / CameraPanel:Refresh()
```

Controls: [Key From View], Preview toggle, Frustum toggle, Path toggle, [Focus Nearest
Key], FOV display, key count, [Clear Camera Keys] (undo-aware).

### UI/AudioPanelUI.luau

```lua
AudioPanel:Build(parent) / AudioPanel:Refresh()
```

Controls: SoundId TextBox (+validation via Util.IsValidSoundId), Volume / Speed /
Offset NumberBoxes, Loop checkbox, [Place Sound Key At Playhead], audio track list
rows with [▶ from playhead] [⏸] [■] per Rule 4 (calls Audio:PlayKey / PauseAll /
StopAll), master volume slider, duration label (Audio:GetSoundLength), [Trim Audio To
Timeline Length] (sets key offsets).

### UI/ExportDialogUI.luau

```lua
ExportDialog:Build(parent) / ExportDialog:Open(tabName?) / ExportDialog:Close()
```

Overlay Frame (ZIndex above everything inside Widget.Root, blocks input). Tabs:
**Animation** (rig Dropdown, name TextBox, priority Dropdown, Loop checkbox, [Create
KeyframeSequence] → Exporter.ExportKeyframeSequence → select result + toast), **Runtime
Cutscene** (name, parent Dropdown [ServerStorage/ReplicatedStorage], [Build Bundle] →
Exporter.BuildRuntimeBundle → toast with placement instructions), **Project** (Save /
Open / Autosave status / Restore autosave), **Import** ([From Selected
KeyframeSequence], paste-JSON box). Toast helper: `ExportDialog:Toast(text, kind?)`.

---

## 9. Runtime (zero plugin dependencies, Rule 3 runtime side)

### Runtime/CutscenePlayerModule.luau (ModuleScript)

```lua
local CutscenePlayer = require(moduleScript)
local player = CutscenePlayer.new(configTable, options?)
-- options: { RigRoot = Instance?, SkipAudio = bool?, SkipCamera = bool? }
player:Play() / player:Pause() / player:Resume() / player:Stop() / player:Seek(t)
player:GetTime() / player:GetLength() / player:IsPlaying() / player:Destroy()
player.Progress: Signal(0..1) / player.TimeChanged: Signal(t) / player.Ended: Signal()
player.MarkerHit: Signal(name, t)
```

Runtime invariants (quote in comments): Motor6D **Transform** only (never C0 at
runtime — Rule 3), Bone.Transform = animTransform, restore `Transform = CFrame.identity`
on Stop/Destroy, camera restore (CameraType/CFrame/FOV snapshot), self-contained easing
(duplicated subset — intentional, zero-dependency), config decode mirrors
Cutscenes.EncodeCFrame layout `{px,py,pz,rx,ry,rz}`.

### Runtime/CutsceneRunnerTemplate.luau (ModuleScript — inert source template; BuildRuntimeBundle copies its Source into a fresh Script "CutsceneRunner" dropped into ServerScriptService)
Discovers sibling StringValue "Config" (or attribute `ConfigJson`), clones
CutscenePlayerModule into ReplicatedStorage, creates RemoteEvent
`ExpAnimator_CutsceneRemote`, exposes child BindableEvent "PlayCutscene" +
ProximityPrompt support + attributes (`Repeat`, `Cooldown`, `CameraOnly`), fires
`("start", config)` to all clients, handles cooldown/repeat/stop. All file-tree
mutations wrapped in pcall (runtime script — no ChangeHistoryService).

### Runtime/CutsceneClientTemplate.luau (ModuleScript — inert source template; BuildRuntimeBundle copies its Source into a fresh LocalScript "CutsceneClient" dropped into StarterPlayerScripts)
Listens on the RemoteEvent; requires ReplicatedStorage.CutscenePlayerModule; builds a
player per config (per-player rig path resolution under workspace), plays, cleans up on
death/respawn/stop signal.

---

## 10. Entry script responsibilities (src/MainPlugin.server.luau)

1. Capture `local plugin = plugin` (ONLY place the global appears).
2. Build modules in dependency order → `services` table; `Init` all; `Start` all.
3. Build Widget + panels (Toolbar → Timeline → Graph → Inspector → right panels).
4. Register PluginActions via `plugin:CreatePluginAction(id, text, statusTip, "", true)`
   (Rule 2 — global shortcuts live here, widget shortcuts live in WidgetManager).
5. `plugin.Deactivation` → Engine:Pause + Audio:PauseAll.
6. `plugin.Unloading` → reverse-order Destroy: Engine:Stop → Audio:StopAll →
   Camera:DisablePreview → Environment:Restore → Rigs:UnbindAll → Gizmos:CleanupAll →
   panels Destroy → Widget:Destroy → Theme/UiLib Destroy. (Rule 6 restore guarantees.)
7. Whole boot wrapped in pcall; on failure `warn` a formatted banner.
8. Autosave loop + `plugin:SetSetting` persistence live here (calls Projects).

---

## 11. Static-check guarantees (CI lint after build)

- `rg "plugin[:.]"` matches ONLY inside `MainPlugin.server.luau` (+ `pluginRef` params).
- `rg "TODO|FIXME|XXX|待补充|placeholder"` → zero hits.
- `rg "\bwait\(|\bspawn\(|\bdelay\("` (Roblox deprecated) → zero hits.
- Every file ends with `return M` (ModuleScripts) and balances `function/end` nesting
  (linter script `scripts/lint_luau.py`).
- No file references an API absent from this contract or the core files.
