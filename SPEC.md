# ExpAnimator Studio — SHARED CONTRACT (ALL MODULES MUST FOLLOW EXACTLY)

Target: Roblox Studio plugin. Pure Luau. Zero external dependencies.
Files live flat as siblings: `ExpAnimatorStudio/Modules/<Name>.luau` (+ `MainPlugin.server.lua` one level up).

## 1. HARD RULES (breaking any of these = rejected file)

1. **NEVER reference a global `plugin`** in any ModuleScript. Only `MainPlugin.server.lua` touches the `plugin` global. Every module that needs it receives it via `Module:Init(pluginRef, ctx)` and stores `self.Plugin = pluginRef`.
2. **Never use**: `loadstring`, `wait/spawn/delay` (use `task.wait/task.spawn/task.defer`), deprecated `BodyMover`s, HTTP requests. `HttpService` is allowed ONLY for `JSONEncode/JSONDecode/GenerateGUID`.
3. **Studio Edit Mode rig posing**: `Motor6D.Transform` does NOT visually move parts in Edit Mode. `Motor6D.C0` DOES, and `Bone.Transform` DOES. Therefore:
   - Edit Mode: `motor.C0 = jointEntry.Rest0 * animTransform` (rest C0 snapshot NEVER overwritten); `bone.Transform = animTransform` directly.
   - Live game runtime / exported animations: `motor.Transform = animTransform`; `bone.Transform = animTransform`. NEVER touch C0 at runtime.
   - Restore exact rest pose (`motor.C0 = Rest0`, `bone.Transform = CFrame.identity`) on Stop / Reset Bind Pose / Widget Close / plugin.Unloading.
4. **Edit-Mode audio**: `Sound:Play()` in Workspace/SoundService is SILENT in Edit Mode. Preview sounds must be CLONES parented inside the plugin's DockWidgetPluginGui (PluginGui descendants CAN :Play/:Pause/:Stop, set Volume/PlaybackSpeed/TimePosition in Edit Mode). Clean all preview clones on Stop/Unload.
5. **Gizmos**: parent `Handles`, `ArcHandles`, `SphereHandleAdornment`, `WireframeHandleAdornment` ONLY to `game:GetService("CoreGui")`. `PVAdornment.Adornee` cannot be a `Bone` (Bone inherits Attachment) — use ONE invisible proxy `Part` (Archivable=false, Anchored=true, CanCollide=false, CanQuery=false, CanTouch=false, Transparency=1, Size=Vector3.one) parented in `workspace.CurrentCamera`, synced to `bone.TransformedWorldCFrame` or joint world pivot; destroy on deselect/unload. WireframeHandleAdornment adornee = `workspace.Terrain`; if `AlwaysOnTop = true` set `ZIndex = -1` (Studio dims ZIndex>=0 lines). ALWAYS filter `Selection:Get()` and raycast results (skip nil/Terrain/locked) — never index nil.
6. **DataModel mutations** (welding, inserting characters, saving projects, exporting) must be wrapped: `local id = ChangeHistoryService:TryBeginRecording(name, displayName)` (pcall-guard; may be nil) -> do work in pcall -> `ChangeHistoryService:FinishRecording(id, Enum.FinishRecordingOperation.Commit)` or `.Cancel`. Fallback: `ChangeHistoryService:SetWaypoint("label")` if TryBeginRecording fails/absent.
7. **UI is 100% programmatic** via UIBuilder (Frame/ScrollingFrame/CanvasGroup/UICorner/UIStroke/UIGradient/UIListLayout/rotated 1-2px Frames for lines/curves). No rbxm templates, no image asset IDs (use text/gradient styling only).
8. **Widget input routing**: UserInputService does NOT reliably capture input inside a DockWidgetPluginGui. ALL timeline interactions (zoom via MouseWheelForward/Backward, middle-click pan, scrub drag, marquee select, tangent drag, widget shortcuts) connect to GuiObject events (`InputBegan`, `InputChanged`, `InputEnded`, `MouseWheelForward`, `MouseWheelBackward`) on the widget/root frame. Global Studio shortcuts use `plugin:CreatePluginAction(actionId, text, statusTip, "", true)`. 3D viewport uses `plugin:GetMouse()`.
9. Modern Luau only: prefer `local function`, `table.create` where useful, no globals, each file ends with `return Module`. Valid Luau syntax required (test mentally; balanced blocks; no typos).
10. **Require pattern**: sibling modules via `require(script.Parent.<Name>)`. MainPlugin: `require(script.Parent.Modules.<Name>)`.

## 2. THEME + COLOR TOKENS (Constants.Theme)

Base=#14161B, Panel=#1C2028, Card=#252A34, Border=#2E3542, Accent=#38BDF8, Text=#E6EAF2, TextDim=#8A93A6,
Danger=#F43F5E, OK=#10B981, Warn=#F59E0B. Category colors: Rig=#3B82F6 (electric blue), Camera=#A855F7 (royal purple), Part=#F59E0B (amber), VFX=#10B981 (emerald), Audio=#F43F5E (rose).
Fonts: Enum.Font.GothamMedium / GothamBold; values in Enum.Font.Code. Base row height 24px; keyframe icon 10px.

## 3. DATA MODEL (canonical field names — used by EVERY module)

```lua
Project = {
  Name: string, FPS: number, TotalFrames: number,
  LoopEnabled: boolean, LoopIn: number, LoopOut: number,
  PlaybackFrame: number, Playing: boolean, Speed: number, -- default 1
  Priority: Enum.AnimationPriority, -- for export
  Tracks: {TrackData}, -- ordered; sub-channels listed in Track.Children (flat storage too)
}
TrackData = {
  Id: string, Name: string, Kind: string, Category: string,
  TargetPath: {string}|nil,  -- array of names from game root (workspace/ServerStorage...): {"workspace","Rig","Torso"} style: first element is service name
  Target: Instance|nil,      -- live ref (NOT serialized)
  Children: {TrackData},     -- sub-channels
  ParentId: string|nil,
  Expanded: boolean, Solo: boolean, Muted: boolean, Locked: boolean,
  Color: Color3,
  Channels: {[string]: ChannelData},
  ParentBindings: {{TargetPath={string}, Target=Instance|nil, FrameA=number, FrameB=number}}|nil,
}
ChannelData = { Name: string, Keys: {KeyframeData} } -- Keys sorted ascending by Frame
KeyframeData = {
  Id: string, Frame: number,
  Value: any, -- CFrame|Vector3|number|Color3|boolean|string
  Easing: string, -- one of Constants.EASING_STYLES + "Bezier" (custom curve)
  Direction: string, -- "In"|"Out"|"InOut"|"OutIn"
  Bezier: {number,number,number,number}|nil, -- x1,y1,x2,y2 cubic-bezier controls, x in 0..1, y free
  Data: table|nil, -- extra payload per kind (sound actions, subtitle text, marker name/value, particle emit, camera AttachTo/LookAt)
}
```
Selection is a set of strings `"trackId|channelName|keyId"`. RIG tracks: channel name = joint name, Value = CFrame animTransform. Facial channels: name = `"Face/"..controlName`, number 0..1.

## 4. VALUE SERIALIZATION (ProjectManager — used by undo snapshots, save, export)

SerializeValue(v) -> tagged table: CFrame -> {t="CF", p={x,y,z}, r={m11..m34 12 numbers via GetComponents}}; Vector3 -> {t="V3", v={x,y,z}}; Color3 -> {t="C3", v={r,g,b}}; number/boolean/string -> {t="N"/"B"/"S", v=value}. DeserializeValue reverses. Track/Key snapshots use SerializeValue for every Value and plain tables for the rest.

## 5. ctx TABLE (built once by MainPlugin, passed to every Init)

```lua
ctx = {
  Widget = DockWidgetPluginGui,
  Theme = Constants.Theme,
  AudioHost = Frame (hidden, inside Widget; preview Sound clones go here),
  Notify = function(message: string, kind: string?) end, -- status/toast
  Core = { Changed = BindableEvent, FrameChanged = BindableEvent, RigChanged = BindableEvent },
}
```
Modules fire `ctx.Core.Changed:Fire()` after any data mutation; UI listens + re-renders. `FrameChanged:Fire(frame)` on playhead move.

## 6. PUBLIC API CONTRACT (exact names/signatures)

### Interpolation
- `Interpolation.Evaluate(kfA, kfB, frameTime)` -> interpolated value (type-dispatched: number, Vector3, CFrame (lerp pos + slerp rot via CFrame:Lerp), Color3, boolean (kfA only), string (kfA only)). t=(frameTime-kfA.Frame)/(kfB.Frame-kfA.Frame) clamped 0..1; alpha = easing(kfA.Easing, kfA.Direction, t) or Bezier transform; LerpValue(a,b,alpha).
- `Interpolation.Ease(style: string, dir: string, t: number)` -> number. Styles: "Linear","Sine","Cubic","Quart","Quint","Exponential","Circular","Back","Elastic","Bounce","Constant","Bezier". Directions: "In","Out","InOut","OutIn" (OutIn = 1-outEasing(inEasing(t)) style swap: ease like "In" then "Out" mirrored — implement as: t<0.5 -> 0.5*easeOut(2t) else 1-0.5*easeIn(2-2t) inverted appropriately; exact formula: OutIn(t) = t<0.5 and 0.5*OutStyle(2*t) or 0.5+0.5*InStyle(2*t-1) using the same style).
- `Interpolation.BezierTransform(x1,y1,x2,y2,t)` -> eased alpha 0..1 (cubic-bezier timing function via binary-search of x then y(t)).
- `Interpolation.SampleWiggle(baseVal, timeSec, seed, config)` -> value. config={Wave="Sine"|"Triangle"|"Perlin", Frequency=hz, Amplitude, Angular=bool, Axis={X=true,Y=true,Z=true}, FalloffIn=frames, FalloffOut=frames, FalloffRange={A,B} frames}. Deterministic from seed: seedHash(i)=fract(sin(seed*127.1+i*311.7)*43758.5453). Perlin = smoothstepped value noise. Angular: offsets rotation angles in radians; positional: offsets Vector3 components per Axis mask; scalar: offsets number. Envelope = smooth 0->1 across FalloffIn, 1 across middle, 1->0 across FalloffOut.
- `Interpolation.LerpValue(a, b, alpha)` type-dispatched.
- `Interpolation.Perlin1D(x, seed)` -> -1..1.

### RigController (all require Init)
- `:Init(pluginRef, ctx)`
- `:DiscoverRig(model)` -> rigData or nil: `{Model=model, RigType="R6"|"R15"|"Custom"|"Skinned", Joints={[jointName]={Name, Motor, Part0, Part1, Rest0=C0 snapshot, Rest1=C1 snapshot}}, Bones={[boneName]={Name, Bone}}, FaceControls=Instance|nil, Order={jointNames root->leaf}, Mirror={[name]=counterpartName}, Humanoid=Humanoid|nil}`. Mirror detection: name gsub Left<->Right (also "Left Arm"<->"Right Arm", R15 "LeftUpperArm"<->"RightUpperArm").
- `:ApplyPose(rigData, poseMap, editMode)` poseMap[jointName]=CFrame animTransform; editMode -> `Motor.C0 = Rest0 * t` / `Bone.Transform = t`; else `Motor.Transform = t`.
- `:ResetPose(rigData)` restores Rest0 + CFrame.identity.
- `:GetJointWorldPivot(jointEntry)` -> CFrame = Motor.Part0.CFrame * Motor.C0 (Edit mode current) — used for gizmo proxy placement.
- `:ComputeJointTransformFromWorld(jointEntry, desiredWorldCFrame)` -> CFrame animTransform: Transform = (Part0.CFrame * Rest0):Inverse() * desiredWorld * Rest1 ... NOTE Motor6D relation Part1.CFrame = Part0.CFrame*C0*Transform*C1:Inverse() => Transform = (Part0.CFrame*C0):Inverse() * Part1.CFrame * C1. For moving/rotating part1: compute desired Part1 world CFrame first (rotate/translate current), then this formula.
- `:GetBoneWorldCF(boneEntry)` -> bone.TransformedWorldCFrame (pcall fallback bone.WorldCFrame).
- `:SolveTwoBoneIK(upperOrigin: Vector3, upperLen, lowerLen, targetPos, polePos)` -> (upperRotCFrame, lowerRotCFrame)|nil — analytical cosine-law, rotations only (positions = joint pivots); clamp distance to [|u-l|+eps, u+l-eps]; bend axis from (target-upperOrigin) x (poleProjected).
- `:ApplyTwoBoneIK(rigData, upperName, lowerName, targetWorld: Vector3, poleWorld: Vector3)` -> poseMap {upper=CF, lower=CF} using joint pivots+lengths, converted via ComputeJointTransformFromWorld per joint (upper first, then recompute lower pivot after applying upper).
- `:MirrorCFrame(cf)` -> CFrame.new(-x,y,z) * CFrame.fromEulerAnglesXYZ(rx,-ry,-rz) (reflection across root X axis).
- `:GetRigLayout(rigType)` -> array {Name=string, Pos=Vector2, Size=Vector2} boxes (normalized 0..1 coords) for the 2D Rig Map (R6 and R15 silhouettes).
- `:Cleanup()`.

### ProjectManager
- `:Init(pluginRef, ctx, timelineEngine)`
- `:GetSavesRoot()` -> Folder ServerStorage.ExpAnimatorSaves (create if missing, ChangeHistory-wrapped)
- `:SaveProject(project, name)`, `:ListProjects()` -> {string}, `:LoadProject(name)` -> serialized-table|nil, `:DeleteProject(name)`
- `:AutoSave(project)` (writes to "AutoSave"), `:RecoverAutoSave()` -> table|nil
- `:SerializeProject(project)` -> JSON string (Targets -> TargetPath arrays; live refs dropped), `:DeserializeProject(json)` -> project table (re-resolve TargetPath to Target; missing -> Target=nil, keep track)
- `:SerializeValue(v)`, `:DeserializeValue(v)`, `:ExportJson(project)`, `:ImportJson(str)`
- Undo/Redo snapshot stack: `:PushUndo(label, snapshotTable)`, `:CanUndo()`, `:CanRedo()`, `:Undo(currentSnapshot)` -> previous snapshot|nil, `:Redo(currentSnapshot)` -> next|nil, `:ClearHistory()`. Max 200 entries. UI labels via ctx.Notify.

### TimelineEngine (state hub; all other modules read/write through it)
- `:Init(pluginRef, ctx)`
- Project: `:NewProject(name?)`, `:GetProject()`, `:LoadProjectTable(tbl)` (deserialized), `:SetFps(f)`, `:SetTotalFrames(n)`, `:SetLoop(inF,outF,enabled)`, `:SetPriority(p)`
- Tracks: `:AddTrack(target: Instance, kindOverride: string?) -> TrackData` (auto-detect Kind: Model w/ Humanoid or Motor6Ds->"Rig"; Bone->"Rig"(skinned); FaceControls->"Rig" facial; Camera->"Camera"; BasePart/Model->"Part"; Lighting->"Lighting"; ColorCorrectionEffect/BloomEffect/BlurEffect/DepthOfFieldEffect->their names; Atmosphere->"Atmosphere"; Terrain->"Terrain"; PointLight/SpotLight/SurfaceLight->"Light"; ParticleEmitter->"Particle"; Sound->"Sound"; Highlight/Beam/Trail->"Highlight"/"Beam"; GuiObject->"GuiObject"). `.RemoveTrack(id)`, `.GetTracks()`, `.GetTrack(id)`, `.AddSubChannel(parentId, name)`, `.SetTrackProps(id, props)`
- Keys: `:AddKeyframe(trackId, channelName, frame, value, opts?) -> KeyframeData` (replaces existing key at same frame within 0.01; fires Changed), `.KeyAllJoints(frame)` (keys every joint of every Rig track at its current applied pose), `.DeleteSelected()`, `.DeleteKey(trackId, channel, keyId)`, `.MoveSelected(deltaFrames)`, `.SetKeyEasing(key, style, dir, bezier?)`, `.CopySelection()`, `.CutSelection()`, `.Paste(atFrame)`, `.PasteIntoTrack(trackId, atFrame)`, `.SelectAll()`, `.GetSelection()`, `.SetSelection(set)`, `.KeyAt(trackId, channel, frame, tolerance)` -> key|nil
- AutoKey: `:SetAutoKey(bool)`, `:IsAutoKey()`, `:NotifyTransform(trackId, channel, value, commit: boolean)` — live preview (apply, no key) when commit=false; when commit=true and AutoKey on -> AddKeyframe at current snapped frame.
- Evaluate: `:SampleChannel(track, channelName, frame)` -> value (uses Interpolation.Evaluate between neighbors; before first/after last -> boundary value); `:EvaluateAtFrame(frame)` -> applies ALL tracks (skip Muted; Solo => only Solo tracks; respect Locked -> skip gizmo drag but still evaluate? Locked = no editing, still evaluates) to the scene via internal appliers; dynamic parenting per section 8; fires FrameChanged.
- Playback: `:Play()`, `:Pause()`, `:Stop()`, `:SetFrame(f)` (snaps to int), `:SetSpeed(mult)`, `:IsPlaying()`, `:GetFrame()`. Loop: frame > LoopOut -> wrap to LoopIn (if LoopEnabled) else Pause at end. Uses RunService.RenderStepped connection (disconnect on Stop).
- Scene snapshot: `:SnapshotScene()` (lazily captured at first Play or first EvaluateAtFrame: rig Rest0 poses untouched (RigController keeps snapshots), animated BasePart props, Lighting/Atmosphere/PostFX props, camera CFrame/FOV/CameraType) and `:RestoreScene()` on Stop/Unload (also RigController:ResetPose all rigs, gizmo HUD cleared, audio stopped).
- Ops (all wrap PushUndo before mutating): `:Group()`, `:Ungroup()`, `:Split(atFrame)` (duplicates selected keys symmetric around frame / subdivides), `:Fill(startF, endF)` (bake selected channel keys every frame at FPS), `:Looper()` (copy LoopIn..LoopOut range and append so motion loops seamlessly: append keys offset by range length, easing preserved, last frame matches first), `:MirrorPose()` (selected rig keys: swap Left<->Right joint names, MirrorCFrame each value), `:TimeStretch(factor, anchorFrame)` (frame' = anchor + (frame-anchor)*factor), `:Offset(deltaFrames)`, `:Reverse(rangeA, rangeB)`, `:ApplyWiggle(config, frameA, frameB)` (bakes SampleWiggle onto selected numeric/CFrame channels as keys every frame — deterministic), `:SetDynamicParent(trackId, targetInstance, frameA, frameB)` (see section 8)
- Audio preview: `:UpdateAudio()` — for each Sound track ensure a preview clone in ctx.AudioHost (clone original Sound), apply action keys (Play/Stop/Pause/Resume in Data.Action), Volume/PlaybackSpeed channels, and scrub-sync TimePosition = (frame - actionStartFrame)/FPS*Speed. Called from EvaluateAtFrame and SetFrame. Stop -> :Stop all clones.
- Markers: `:BindOnMarker(fn)` (fn(track, markerData, frame)), fired during EvaluateAtFrame when a Marker key's frame is crossed; Marker key Data = {Name=, Value=} (rig KeyframeMarker export) or {Event=, Payload=} (cutscene event).
- Undo: `:Snapshot()` -> table (tracks/channels/keys serialized via ProjectManager.SerializeValue), `:Restore(snap)`, `:PushUndo(label)` = ProjectManager:PushUndo(label, self:Snapshot()) called BEFORE mutation; `:Undo()` = local cur=Snapshot; local prev=ProjectManager:Undo(cur); Restore(prev). `:Redo()` symmetric.
- `:Cleanup()`.

### ViewportGizmos
- `:Init(pluginRef, ctx, deps)` deps={TimelineEngine, RigController}
- `:SetToolMode(mode)` "Select"|"Move"|"Rotate"|"IK"; `:SetAxisSpace(world: boolean)`; `:SetSnapping({Rot=deg, Move=studs})`
- `:BindTrack(track, jointName?)` (proxy part -> workspace.CurrentCamera; Handles/ArcHandles adornee proxy, Visible per tool mode; for IK mode show SphereHandleAdornment end-effector + pole handles); `:Unbind()`
- Drag: Handles.MouseDrag/MouseDragEnd, ArcHandles same -> convert axis delta to desired world CFrame -> RigController.ComputeJointTransformFromWorld or part pivot -> TimelineEngine:NotifyTransform(trackId, channel, value, dragging==false)
- `:ToggleVisible()`, `:Update()` (sync proxy on FrameChanged; redraw motion path + onion + cinema + subtitle), `:ToggleMotionPath(on)` (WireframeHandleAdornment on workspace.Terrain, ZIndex=-1 when AlwaysOnTop; Catmull-Rom sampled world positions of selected channel keys), `:DrawCameraFrustum(cam)` (12-line wireframe box from CFrame/FOV)
- Onion: `:ToggleOnion(on)`, `:StampOnion()`, `:ClearOnion()`, `:SetOnionConfig({Count=3, Opacity=0.5})` — translucent non-CanQuery/Anchored clones tinted red (past) / green (future), for rig tracks evaluate past/future frames
- `:ShowCinema(letterbox: number, vignette: number, fade: number)` — CoreGui ScreenGui: black top/bottom bars (height = letterbox*0.12 viewport), vignette via 4 edge gradient frames (UIGradient transparency), fade via full black frame Transparency=1-fade
- `:ShowSubtitle(props, progress)` — TextLabel w/ UIStroke, typewriter: visible chars = floor(#text * progress), Font/TextColor3/StrokeColor/TextSize/YOffset/Align from props
- `:PickUnderMouse()` -> Instance|nil (plugin:GetMouse() Target raycast-filtered: skip nil/Terrain/locked/Nonselectable)
- `:BakeIKSpan(trackId, jointA, jointB, frameA, frameB)` — solve IK per frame across span, AddKeyframe each
- `:Cleanup()` (destroy ALL CoreGui adornments, proxy, HUD, clones, connections; restore bound pose)

### EasyWeld
- `:Init(pluginRef, ctx, deps{TimelineEngine, RigController})`
- `:Clean(model)` (ChangeHistory-wrapped: strip Scripts inside, remove old Welds/WeldConstraints touching model parts, Massless=true + CanCollide=false on non-root parts)
- `:Weld(partA, partB)` (WeldConstraint)
- `:Join(partA, partB)` (Motor6D Part0=partA, Part1=partB, C0=partA.CFrame:ToObjectSpace(partB.CFrame), C1=identity)
- `:JoinInPlace(partA, partB)` (Motor6D preserving world: C0 = partA.CFrame:ToObjectSpace(partB.CFrame), C1 = CFrame.identity — same as Join but sets MaxVelocity/keeps world via storing relative; for preserving C1: C1=identity and C0 relative — implement Join as snapping Part0 origin (C0=identity) and JoinInPlace as relative C0)
- `:AttachProp(prop, character, limbName)` ("RightHand"/"LeftHand"/"Torso"/"Head" — resolve R6/R15 limb names, JoinInPlace to that limb, auto TimelineEngine:AddTrack(prop, "Part"))

### CharacterInserter
- `:Init(pluginRef, ctx, deps{RigController})`
- `:SpawnRig(rigType, position?)` rigType "R6"|"R15"|"Block" — builds rig from scratch: BaseParts + Motor6D joints + Humanoid + AnimationController? (Humanoid only), grounded at position or in front of workspace.CurrentCamera focus (camera.CFrame.LookVector * 8 studs, Y grounded at Raycast down hit or camera focus Y). ChangeHistory-wrapped. Returns Model.
- `:SpawnAvatar(query, rigType)` — pcall-wrapped: if numeric or #query string digits -> UserId else Players:GetUserIdFromNameAsync; GetHumanoidDescriptionFromUserIdAsync; CreateHumanoidModelFromDescriptionAsync(desc, rigType=="R6" and Enum.HumanoidRigType.R6 or Enum.HumanoidRigType.R15); ground+pivot; parent workspace.

### PoseLibrary
- `:Init(pluginRef, ctx, deps{RigController, TimelineEngine})`
- `:GetStarterPoses()` -> {{Name, RigType, Pose={[jointName]=CFrame}}} (R6: T-Pose, Wave, Run Mid-Stride, Sit, Point; R15: T-Pose, Wave, Run, Sit — enough for real use)
- `:SaveCustomPose(name, rigData)` (poseMap = current applied pose from rigData.Joints[name].Motor.C0 * Rest0:Inverse()); stores JSON in ServerStorage.ExpAnimatorPoses/<name> (ModuleScript "return '<json>'" or StringValue)
- `:ListPoses()` -> {{Name, IsCustom}}; `:LoadPose(name)` -> poseMap|nil; `:DeletePose(name)`
- `:ApplyPose(poseMap, opts{Blend=0..1, Mirror=false, OnlyLimbs={names}|nil})` — blend = lerp current->target per joint (CFrame:Lerp(Blend)), mirror swaps+MirrorCFrame before blending

### CutscenePlayerTemplate
- `:GetSource()` -> string. The string is a COMPLETE standalone ModuleScript (no requires, no plugin global) defining `ExpCutscenePlayer` class: `.new(sceneDataModule)` — requires the passed module, deserializes tagged values, builds tracks; methods: `:Play()`, `:Pause()`, `:Resume()`, `:Stop()` (restores snapshot: rig rest poses via Transform=identity, part props, lighting, camera), `:SetFrame(f)`, `:SetSpeed(mult)` (negative = reverse), `:BindActor(trackName, model)` (remap rig track target), `:OnMarker(fn)`, `:AtFrame(frame, fn)`, signal `.Ended` (BindableEvent). Runtime drives Motor6D.Transform / Bone.Transform ONLY. Camera: CFrame/FOV/AttachToPart/LookAtPart per key Data; Letterbox/Fade via ScreenGui created in player LocalScript context? NO — runtime module creates ScreenGui parented to LocalPlayer PlayerGui when available; if no LocalPlayer (server) skip HUD. Sound: real Sound instances (workspace) with Play/Stop/Pause/Resume/TimePosition. Subtitle via PlayerGui ScreenGui TextLabel. Particles: Enabled/Rate + Data.Action "Emit"(:Emit(count))/"Clear"(:Clear()). Use RunService.RenderStepped? At runtime server: Heartbeat; client: RenderStepped — pick RunService:IsClient() and use RenderStepped else Heartbeat.

### Exporter
- `:Init(pluginRef, ctx, deps{TimelineEngine, RigController, CutscenePlayerTemplate})`
- `:ExportKeyframeSequence(project, rigTrackId)` -> KeyframeSequence instance parented to rig:FindFirstChild("AnimSaves") or new Folder; `.Loop` (property name Loop, NEVER Looped) = project.LoopEnabled; `.Priority` = project.Priority. For each joint channel: keyframes at time=Frame/FPS; Pose.CFrame = key.Value (animTransform); easing map: "Linear"->Enum.PoseEasingStyle.Linear, "Constant"->Constant, "Elastic"->Elastic, "Bounce"->Bounce, everything else (Sine/Cubic/Quart/Quint/Exponential/Circular/Back/Bezier) -> bake: resample at project FPS producing CubicV2 (Enum.PoseEasingStyle.CubicV2) keys. Direction mapping (Roblox Pose semantics are INVERTED vs TweenService): "In"->Enum.PoseEasingDirection.Out, "Out"->Enum.PoseEasingDirection.In, "InOut"/"OutIn"->InOut. Root pose first (empty Pose at root); hierarchy: for each joint create Pose named joint under pose of Part0's joint (or root Keyframe). Markers: Marker key Data.Name -> Keyframe:AddMarker(KeyframeMarker) (frame -> containing Keyframe; create Keyframe at marker time if absent). FaceControls: Folder "FaceControls" under the Head pose with NumberPose per facial channel (Value clamped 0..1, EasingStyle Linear).
- `:ExportCurveAnimation(project, rigTrackId)` -> CurveAnimation in rig.AnimSaves; `.Loop`, `.Priority`. Per joint: Folder (named joint) containing Vector3Curve "Position" + EulerRotationCurve "Rotation" (RotationOrder=Enum.RotationOrder.XYZ); fill FloatCurves via euler = cf:ToOrientation() (returns rx,ry,rz in XYZ order? ToOrientation returns (rx,ry,rz) applied as CFrame.Angles(rx,ry,rz)? ToOrientation returns angles for fromEulerAnglesYXZ? — use cf:ToEulerAnglesXYZ() pcall fallback ToOrientation; use returned rx,ry,rz) and pos = cf.Position; keys: FloatCurveKey.new(timeSec, value, interp) with interp = easing "Constant"->Constant, "Linear"->Linear, else Cubic; tangent from Bezier: slope = derivative — approx via (valueAt(t+h)-valueAt(t-h))/h/(2h time) — compute numeric tangent in value units per second; set key.LeftTangent/RightTangent (pcall; only on Cubic for Right). FaceControls Folder directly under CurveAnimation with FloatCurve per facial channel (0..1). MarkerCurve: Instance.new("MarkerCurve") under CurveAnimation; :InsertMarkerAtTime(timeSec, marker string <=64 chars, printable).
- `:ExportCutscenePackage(project)` -> Folder ReplicatedStorage.ExpCutscenes: ModuleScript "SceneData" (Source = "return '" .. escaped JSON .. "'" — escape quotes/backslashes; if too long use [[ ]] long-string safe check) + ModuleScript "ExpCutscenePlayer" (Source = CutscenePlayerTemplate:GetSource()). ChangeHistory-wrapped. Returns folder.

### CurveEditorUI
- `:Init(pluginRef, ctx, deps{TimelineEngine, parentFrame})` — parentFrame = container in TimelineUI center (toggled DopeSheet/Graph)
- `:Show(trackId, channelName)`, `:Hide()`, `:Refresh()` — draws grid, keys (draggable circles via Frames), bezier segments as polylines (UIBuilder.DrawLineSeq), per-key tangent handles (small draggable dots; handle drag = recompute Bezier {x1,y1,x2,y2} from tangent positions, direction modes: Auto-Smooth/Aligned/Broken/Linear/Constant via toolbar row)
- Drag interactions all via parentFrame InputBegan/InputChanged/InputEnded + MouseWheelForward/Backward (zoom around cursor X)

### ToolsDrawerUI
- `:Init(pluginRef, ctx, deps)` deps={TimelineEngine, RigController, PoseLibrary, EasyWeld, CharacterInserter, Exporter, ViewportGizmos, parentFrame}
- Tabs: Inspector | Rig Map | Pose Library | Easy Weld | Characters | Export. `:Refresh()` re-renders active tab; `:ShowTab(name)`.
- Inspector: for selected key(s): easing dropdown, direction dropdown, Bezier toggle+4 number inputs, per-kind Data editors (subtitle text fields, sound action dropdown, marker name/value, particle emit count), Color3 editor = 3 sliders H? use R/G/B sliders 0-255, previews: Particle :Emit button (calls emitter:Emit(count)), Sound preview button.
- Rig Map: uses RigController.GetRigLayout; clickable boxes -> highlights (selected=accent, keyed=track color, IK-pinned=warn); click selects joint for gizmo bind + Inspector.
- Pose Library tab: grid of pose cards (ViewportFrame thumbnails rendering a live rig clone with the pose applied — ViewportFrame + WorldModel + camera), Blend slider 0-100%, Mirror checkbox, "Apply Full"/"Apply Selected Limbs" buttons, Save Current Pose input.
- Easy Weld tab: buttons Clean/Weld/Join/Join in Place acting on Selection (filtered), limb dropdown + "Attach Prop" button.
- Characters tab: R6/R15/Block spawn buttons, username TextBox + Fetch button.
- Export tab: FPS label, Priority dropdown, buttons Export KeyframeSequence / Export CurveAnimation / Export Cutscene Package / Copy JSON.

### TimelineUI
- `:Init(pluginRef, ctx, deps)` deps={TimelineEngine, ProjectManager, CurveEditorUI, ToolsDrawerUI, ViewportGizmos, Exporter}
- `:Build(widget)` — constructs entire panel: top ribbon (project dropdown, +Add Selected, tool pills Select/Move/Rotate/IK/Camera, Axis Local/World, snapping, AUTO-KEY glowing toggle, Key All, Onion Skin, DopeSheet/Graph toggle, Cinema hide UI, Export, ? Hotkeys), transport row (First/PrevKey/Prev/Play/Next/NextKey/Loop, Loop In/Out bracket buttons, frame TextBox, MM:SS:FF timecode label, FPS dropdown, TotalFrames + auto-fit), left outliner (search TextBox, category filter, expand/collapse, per-row: color badge, name, Solo/Mute/Lock/Delete buttons, + sub-channel), center dope sheet (rows per track/channel; keys = 10px frames positioned ((frame - viewStart)*pxPerFrame); shape by easing: diamond(rotated square)/circle/square/pill; playhead line; zoom around cursor MouseWheel; middle-click pan; scrub via ruler drag; marquee selection overlay on InputBegan+drag with Shift), right ToolsDrawerUI container (collapsible 280px). AudioHost hidden frame inside widget.
- ALL input via widget root GuiObject events (rule 8). Keyboard shortcuts handled here: Space play, 1 first frame, 4/6 prev/next frame, J/K prev/next key, Tab loop toggle (set widget-focused), [ ] loop in/out, B onion, C camera preview, I IK mode, R move/rotate toggle, Y axis space, G reset pose, M split, S solo toggling? (S = solo selected track), L lock, Del/- delete, +/- add key, Shift+K key all, Ctrl+G/U group/ungroup, Ctrl+R mirror, Ctrl+Z/Y undo/redo, Ctrl+C/X/V copy/cut/paste, Ctrl+Shift+V paste into, Alt+F select all, Shift+F auto-fit, Ctrl+H hide UI, * add marker, 3 time stretch (opens modal with factor), N onion stamp, Ctrl+B gizmo visible, Shift+H gizmo hide. Modal system: UIBuilder.Modal.
- `:Refresh()` re-renders outliner + dope sheet rows (listen ctx.Core.Changed), `:SetView(startFrame, pxPerFrame)`.

### MainPlugin.server.lua (only file allowed to touch `plugin`)
- assert(plugin). Toolbar: one button "ExpAnimator" (toggles widget visible). Widget: `local widget = if plugin.CreateDockWidgetPluginGuiAsync then plugin:CreateDockWidgetPluginGuiAsync("ExpAnimatorStudioMain", info) else plugin:CreateDockWidgetPluginGui("ExpAnimatorStudioMain", info)`; info = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, false, 1280, 720, 940, 560); widget.Title = "ExpAnimator Studio"; widget.Name = "ExpAnimatorStudio".
- Build ctx (Widget, Theme=Constants.Theme, AudioHost=hidden Frame inside widget, Notify toast label bottom-right of widget, Core bindables). Init order: TimelineEngine, RigController, ProjectManager, ViewportGizmos, EasyWeld, CharacterInserter, PoseLibrary, CutscenePlayerTemplate, Exporter, then UI: UIBuilder none needed, CurveEditorUI, ToolsDrawerUI, TimelineUI(:Build). Toggle button wiring: widget.Opened/Closed + button click; button icon state.
- PluginActions (CreatePluginAction id "ExpAnimator_..." text/statusTip, allowBinding=true): AddKey, KeyAll, PlayPause, Stop, NextFrame, PrevFrame, NextKey, PrevKey, ToggleAutoKey, ToggleOnion, MirrorPose, ResetPose, Undo, Redo, CinemaMode, Hotkeys.
- Cleanup: local function Cleanup() called on widget.Closing? (not an event; use plugin.Unloading) — TimelineEngine:Stop+RestoreScene, all modules :Cleanup(), disconnect connections, destroy CoreGui stuff. Also plugin.Deactivation -> Pause.

## 7. CHANNEL SPECS (Constants.CHANNEL_SPECS[kind] = {{Name, Type}}; Rig is special: joints + "Face/..." )

- Part/Model: CFrame(CFrame), Size(Vector3), Color(Color3), Transparency(number), Reflectance(number), Material(string, applied via Enum.Material[name]), CastShadow(boolean), Anchored(boolean). Model: only CFrame (pivot).
- Camera: CFrame(CFrame), FieldOfView(number). Key Data may hold {AttachTo=path table, AttachOffset=CF, LookAt=path table, LookOffset=CF}.
- Cinema: Letterbox(number 0..1), Vignette(number), Fade(number) -> ViewportGizmos:ShowCinema.
- Lighting: ClockTime, Brightness, FogStart, FogEnd (number); Ambient, OutdoorAmbient, FogColor (Color3).
- ColorCorrection: Brightness, Contrast, Saturation (number), TintColor (Color3). Bloom: Intensity, Size, Threshold. Blur: Size. DepthOfField: FarIntensity, NearIntensity, FocusDistance. Atmosphere: Density, Offset, Haze, Glare (number), Color, Decay (Color3).
- Terrain: WaterColor(Color3), WaterReflectance, WaterTransparency, WaterWaveSize, WaterWaveSpeed (number).
- Light: Brightness, Range, Angle (number), Color (Color3), Enabled (boolean).
- Particle: Enabled (boolean), Rate (number); action keys on channel "Action": Data.Action = "Emit"(Data.Count)|"Clear".
- Highlight: FillTransparency, OutlineTransparency (number), FillColor, OutlineColor (Color3). Beam: Brightness, Width0, Width1, Transparency0, Transparency1 (number), Color0/Color1 (Color3). Trail: Lifetime(number).
- GuiObject: Position(Vector3 treated as {X,Y}+0? -> apply as UDim2.fromOffset(x,y); store Vector3), Size, Rotation(number), BackgroundTransparency(number), BackgroundColor3(Color3).
- Sound: Volume, PlaybackSpeed (number); action keys on "Action": Data.Action="Play"|"Stop"|"Pause"|"Resume", Data.Offset=number (TimePosition at Play).
- Subtitle: single channel "Text"; key Data = {Text, Font=string, TextColor={r,g,b}, StrokeColor={r,g,b}, TextSize=number, YOffset=number, Align="Left"|"Center"|"Right", CPS=number(typewriter chars/sec)}.
- Marker: single channel "Events"; key Data = {Name, Value} (rig marker) or {Event, Payload} (cutscene event); Value/Payload strings.

## 8. DYNAMIC PARENTING (space switching) — evaluation semantics

Track.ParentBindings = {{TargetPath, Target, FrameA, FrameB}}. When SetDynamicParent(trackId, target, A, B) is called:
1. Evaluate target world CFrame at A and at each key frame inside [A,B] (target is BasePart/Bone: part.CFrame or bone.TransformedWorldCFrame).
2. For every key in [A,B] of the track's CFrame channel: key.Data.ParentRel = SerializeValue(targetCF(keyFrame):Inverse() * keyWorldValue). Keys outside range: SHIFT to preserve seam: delta = (worldAtBoundary_new - worldAtBoundary_old); keys before A: translate by -delta relative (apply shift to Value), keys after B: translate by +delta... Implement: worldBefore = sample(frameA-0.01) original; newWorld = targetCF(A)*rel(frameA) => shift = newWorld - worldBefore for keys < A (subtract shift from position); similarly at B for keys > B (add deltaB). Rotation seams: acceptable to only translate-shift (rotation continuous because rel interpolation matches original at boundary exactly by construction at the boundary frame).
3. During EvaluateAtFrame in [A,B]: raw = sample ignoring parenting; if both neighbor keys have Data.ParentRel: rel = lerp(deserialized relA, relB, alpha); value = targetCF(frame) * rel. targetCF(frame) = target part's CURRENT world CFrame (it is itself evaluated earlier that pass — evaluate tracks in creation order; document that parent targets should be earlier tracks; if target not evaluated use live part CFrame).

## 9. FILE-SPECIFIC NOTES (additions beyond API list)

- TimelineUI dope sheet performance: rebuild rows only on Changed or view change; cap visible keys ~2000.
- All TimelineUI/ToolsDrawerUI/CurveEditorUI controls created via UIBuilder helpers; no raw Instance.new for styled widgets.
- No module may yield during Init except CharacterInserter async fetch (task.spawn + Notify on error).
- Every `pcall` around risky API (ChangeHistoryService TryBeginRecording, ToEulerAnglesXYZ, SetKeys, InsertKey, CreateHumanoidModelFromDescriptionAsync, bone transforms).
- Enum.Material fromName: pcall(Enum.Material[name]) fallback Plastic.
