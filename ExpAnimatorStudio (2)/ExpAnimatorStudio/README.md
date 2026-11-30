# ExpAnimator Studio

**ExpAnimator Studio** is a free, open-source animation and cutscene suite for Roblox
Studio — a full Moon Animator 2–equivalent workflow with **zero third-party
dependencies**. Everything ships as plain Luau modules and one plugin entry script:
no Fusion, no Roact, no paid assets, no obfuscated backs. Fork it, read it, extend it.

Built for animators, cutscene directors and machinima creators who want a real
dope sheet, real easing curves, real camera work, and a runtime player that works
in any published experience — without the plugin.

---

## ✨ Features

### Animation & Timeline
- **Dope-sheet timeline** with per-track keyframe rows, drag-to-move keys, scrubbing,
  play/pause/loop, adaptive vertical line grid and a zoom-anchored ruler.
- **Easing graph editor** — cubic-Bezier easing curves drawn per keyframe with
  draggable handles; ship with the full `EasingLibrary` presets.
- **FK posing** — direct joint manipulation on the bound rig with live preview.
- **Two-bone IK** plus **FABRIK multi-bone chains** with pole-vector control.
- **Pose library** — save named poses, browse them, and apply to any bound rig.
- **Timeline engine** — deterministic sampling, playback loop, and per-track
  interpolation modes.

### Cameras
- **Camera shot system** — shot list with durations and shot-to-shot interpolation.
- **Frustum gizmo** — in-viewport camera framing with FOV/roll handles
  (`AlwaysOnTop` decals, selection-filtered).
- **Motion path renderer** — visualizes interpolated camera trajectories in the
  3D viewport.

### Audio & Environment
- **Audio controller** — sound preview per key, timeline-synced audio tracks,
  volume envelopes.
- **Environment animation** — keyframe time-of-day, fog, atmosphere and lighting
  properties across the timeline.

### Export & Runtime
- **Keyframe export (JSON)** and **full cutscene serialization** with import/export.
- **Project save/load** with complete history bridge integration.
- **Runtime bundle** — export a self-contained cutscene player: playback in-game
  uses the bundled `CutscenePlayerModule`, `CutsceneRunnerTemplate` and
  `CutsceneClientTemplate` with **zero plugin dependencies** at runtime.

### Editor UX
- **Unlimited undo/redo** — every editing action is recorded and reversible.
- **Dark/light theme sync** with the Studio theme, driven by `Core/Theme`.
- **4 languages**: English (en), Spanish (es), Chinese (zh), German (de).
- Dockable widget panels, dialogs, icon system and a complete in-house UI library.

---

## 1. Safety Architecture — The 6 Rules

ExpAnimator Studio is engineered around six hard safety rules that every module
enforces and cites inline (`-- [Rule N]`):

1. **Plugin global isolation** — the `plugin` global exists *only* inside
   `MainPlugin.server.luau`; every other module receives it through an explicit
   `:Init(pluginRef, services)` call, so nothing else can touch editor globals.
2. **Widget-surface input ownership** — all pointer/keyboard input inside editor
   widgets is claimed through the widget input manager (handlers can claim events;
   global shortcuts live only in the toolbar layer), preventing input leaks into
   Studio.
3. **Edit-mode-only rig mutation** — rigs are edited strictly through the
   edit-mode C0/Motor6D path, and the runtime side animates via
   `Bone.Transform` with restore-to-identity guarantees, so animation never
   corrupts rigs or the DataModel.
4. **Audio preview containment** — preview sounds are cloned into a hidden
   widget-owned sound layer and destroyed with the widget, never parented into
   the game world.
5. **Viewport gizmo hygiene** — all gizmos/decals render with `AlwaysOnTop = true`
   and `ZIndex = -1`, and selection filters out `nil`/Terrain/locked/unsupported
   instances, so editor visuals can't dim or hijack user selections.
6. **Everything is undoable and restorable** — no DataModel mutation happens
   outside `History.Record(...)`; every controller (camera preview, environment,
   widgets) snapshots state on start and restores it on shutdown via the
   unlimited `UndoStack` and `HistoryBridge`.

---

## 📦 Install

### Option A — Roblox Studio Plugins Folder (no tooling)

1. Download `dist/ExpAnimatorStudio.rbxmx` from this repo (or the release zip).
2. Copy it into your local Studio **Plugins** folder:
   - **Windows:** `%LOCALAPPDATA%\Roblox\Plugins`
   - **macOS:** `~/Documents/Roblox/Plugins`
   *(Or in Studio: **Plugins tab → Plugins Folder** button opens it directly.)*
3. Restart Studio — or simply **drag-and-drop** the `.rbxmx` into an open Studio
   window and run the resulting `MainPlugin` script once (right-click → *Run* works
   too for testing).

The **ExpAnimator Studio** toolbar button appears in the Plugins tab.

### Option B — Rojo (recommended for development)

Requires [Rojo 7](https://rojo.space):

```bash
git clone <this-repo> ExpAnimatorStudio
cd ExpAnimatorStudio
rojo serve default.project.json
```

Then in Studio with the Rojo plugin connected, sync the tree. The project file
maps the whole `src/` tree — `MainPlugin.server.luau` becomes the plugin Script
and every subfolder becomes a Folder, exactly as the `.rbxmx` does. From Studio,
run the `MainPlugin` script inside **ServerScriptService** (or your synced root)
to launch the editor.

---

## 🚀 Quickstart (Animation)

1. **Bind a rig** — open the *Rig Panel*, select a rig with a Humanoid (R6/R15) or
   Motor6D rig in the Explorer, and press **Bind**. The rig appears in the rig list.
2. **Add tracks** — in the Timeline, add tracks per joint/property you want to
   animate; drag the playhead to the start time.
3. **Key it** — pose the rig with FK handles or IK chains (Rig Panel / viewport
   gizmos), then press **K** (or the key button) to set a keyframe at the playhead.
4. **Refine** — open the **Graph Editor** to shape easing curves between keys;
   scrub and preview with play/pause.
5. **Play & export** — press play to preview in-place; when happy, use the
   **Export dialog** to write keyframe JSON, a cutscene file, or a runtime bundle.

## 🎬 Quickstart (Runtime Cutscene)

1. Finish a cutscene and choose **Export → Runtime bundle** in the Export dialog.
2. The exporter produces a folder containing the serialized cutscene data plus the
   runtime templates (`CutsceneRunnerTemplate`, `CutsceneClientTemplate`,
   `CutscenePlayerModule`).
3. Paste that folder into your game (e.g. `ReplicatedStorage/Cutscenes`).
4. From any script:
   ```lua
   local Cutscenes = game:GetService("ReplicatedStorage"):WaitForChild("Cutscenes")
   local Player = require(Cutscenes.CutscenePlayerModule)
   Player:Play(Cutscenes.MyCutscene) -- zero plugin dependencies, plays to all clients
   ```

---

## 📁 Folder Structure

| Path | Contents |
| --- | --- |
| `src/` | Plugin source tree (all Luau) |
| `src/MainPlugin.server.luau` | Plugin entry Script; owns the `plugin` global (Rule 1) |
| `src/Core/` | Config, Icons, Localization, Maid, Signal, Theme, UndoStack, Util |
| `src/Animation/` | EasingLibrary, IKController, KeyframeModel, PoseLibrary, RigController, TimelineEngine, TrackModel |
| `src/Cameras/` | CameraController, FrustumGizmo |
| `src/Audio/` | AudioController |
| `src/Environment/` | EnvironmentController |
| `src/Views/` | GizmoManager, MotionPathRenderer, PosingController, SelectionController |
| `src/Data/` | CutsceneSerializer, HistoryBridge, Importer, ProjectSerializer |
| `src/Export/` | Exporter |
| `src/Runtime/` | CutscenePlayerModule (Module), runner/client templates (Script/LocalScript) |
| `src/UI/` | AudioPanelUI, CameraPanelUI, ExportDialogUI, GraphEditorUI, InspectorUI, RigPanelUI, TimelineUI, ToolbarUI, UiLib, WidgetManager |
| `scripts/` | Build tooling (`build_rbxmx.py`, lint) |
| `dist/` | Build artifacts: `ExpAnimatorStudio.rbxmx`, `ExpAnimatorStudio.zip` |
| `default.project.json` | Rojo 7 project file |
| `INTERFACES.md` | Full internal API reference |
| `CHANGELOG.md` | Release notes |

---

## 🧪 Building the `.rbxmx`

```bash
python3 scripts/build_rbxmx.py
```

Regenerates `dist/ExpAnimatorStudio.rbxmx` from `src/`, verifies XML
well-formedness, and prints an instance-count summary.

## 📄 License

MIT — see [LICENSE](LICENSE). Copyright (c) 2026 ExpAnimator Studio Contributors.
Free to use, modify, and ship in your own projects, commercial or otherwise.
