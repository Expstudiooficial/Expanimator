# ExpAnimator Studio

A complete, zero-dependency Roblox Studio animation & cutscene plugin — a Moon Animator 2–style suite in a single movable/dockable panel.

- **One toolbar button** opens/closes the whole studio panel.
- **Pure programmatic UI** (no image assets, all input via GuiObject events).
- **Edit-Mode** rig posing (`Motor6D.C0 = Rest0 * animTransform`) and **runtime** playback (`Motor6D.Transform`).
- KeyframeSequence / CurveAnimation / Cutscene-package export, plus JSON project save/load and auto-save.

---

## Install

The built plugin is installed at:

```
%LOCALAPPDATA%\Roblox\Plugins\ExpAnimatorStudio.rbxmx
```

To install on any machine:

1. Open **Roblox Studio** once so it creates `%LOCALAPPDATA%\Roblox\Plugins`.
2. Copy `ExpAnimatorStudio.rbxmx` into that `Plugins` folder.
3. In Studio: **Plugins** tab → **Manage Plugins** (or just restart Studio).
4. Click the **ExpAnimator** toolbar button to open the panel.

> If you replace the file while Studio is open, close Studio first — Studio memory-maps the `.rbxmx` and will lock the file.

---

## Quick start

1. Click the **ExpAnimator** toolbar button. The panel docks at the **bottom** of Studio (drag its title to float it).
2. Click a character / part / model in the viewport or Explorer. The status pill in the header shows what's selected.
3. Press **＋ Add Selected**. A limb counts as its whole rig, so clicking an arm adds the character.
4. The **⟳ Rotate** tool turns on automatically. Click a limb in the viewport (it lights up blue on hover) and drag the rings.
   - **✥ Move** moves the joint or object, **IK** drags a hand or foot and bends the limb, and **Studio** hands the mouse back to Studio's own tools.
   - **Local / World** switches the gizmo axes. Rotation and move snapping are set in the header.
5. Press **◆ Key Joint** (or `Enter`) to key the limb you're posing, or **◆ Key Pose** (`Shift+Enter`) to key everything. You can also turn on **AUTO-KEY**, which adds a key on every gizmo drag.
6. Move the playhead (click or drag the ruler / tracks), pose again, and key again.
7. Press **Space** to play. Export from the **Export** tab (KeyframeSequence, CurveAnimation, or a cutscene package into `ReplicatedStorage.ExpCutscenes`).

No rig handy? **Characters** tab → *Spawn R15 Rig*.

---

## Panel layout

- **Header row 1**: ＋ Add Selected, ◆ Key Pose, ◆ Key Joint, AUTO-KEY, and New / Save / Load / ? on the right.
- **Header row 2**: tool (Studio / Rotate / Move / IK), Local/World axes, rotate and move snapping, and the live **status pill**.
- **Transport**: play/pause/stop, frame and key stepping, loop + in/out, frame box, timecode, playback speed.
- **Track bar**: expand/collapse, select all, delete, zoom, fit, FPS, length.
- **Dope sheet**:
  - Click a **joint row name** to pose that joint, and press its **◆** to key just that channel.
  - Track row: **◆** keys the whole track, **S/M/×** solo, mute and remove.
  - **Click** a key to select it, **Shift+click** to add to the selection, and **drag** keys left or right to retime them.
  - Click a **summary tick** on a track row to select that whole pose. **Double-click** a key to open the curve editor.
  - Thin bars between keys show where motion happens.
- **Tools drawer**: **Inspector** (frame, quick easing presets, easing style and direction, per-kind data), **Rig Map** (joint buttons, key/mirror/reset), **Pose Library**, **Easy Weld**, **Characters**, **Export**.

---

## Keyboard shortcuts

Click the panel first. `Space`, `Enter` and `J`/`K` also work while the 3D viewport has focus.

| Key | Action |
|-----|--------|
| `Space` | Play / Pause |
| `Enter` / `=` | Key the bound joint / object |
| `Shift+Enter` | Key Pose (everything) |
| `←` `→` or `4` / `6` | Previous / next frame (`Shift` = 10 frames) |
| `J` / `K` | Previous / next keyframe |
| `Home` / `End` | First frame / last key |
| `Tab` | Toggle loop |
| `[` / `]` | Loop-in / loop-out at playhead |
| `Q` / `R` / `T` / `I` | Studio tool / Rotate / Move / IK |
| `L` | Local / World gizmo axes |
| `Delete` / `Backspace` | Delete selected keys |
| `Esc` | Clear key selection |
| `Ctrl+A` | Select all keys |
| `F` | Fit timeline |
| Wheel on ruler | Zoom (`Shift+wheel` pans) |
| `B` / `N` | Onion skin toggle / stamp |
| `C` | Camera frustum |
| `G` | Reset pose |
| `M` | Split at playhead |
| `Ctrl+R` | Mirror pose |
| `Ctrl+Z` / `Ctrl+Y` | Undo / Redo (keeps your playhead) |
| `Ctrl+C` / `Ctrl+X` / `Ctrl+V` | Copy / Cut / Paste keys |
| `Ctrl+G` / `Ctrl+U` | Group / Ungroup |
| `Ctrl+H` | Hide UI (cinema) |
| `Shift+H` | Gizmo visible |
| `*` | Add marker |

---

## Version 1.0 — projects, export, smart keying

- **Project Hub (start screen).** Opening the panel shows every project saved in this place, with search and sort (recent / name / size). Each project can be opened, renamed, duplicated or deleted. *New project* asks for name, FPS and length, and can add your selection. You can also import a KeyframeSequence as a new project or recover the auto-save. Get back to it with **☰ Projects**.
- **Saving.** The header shows the project name with *● unsaved* / *✓ saved* (click it to rename). **Save** button and `Ctrl+S`. Opening another project asks before throwing away unsaved work. Auto-save runs every 60 s by default (⚙). Saves are read without running code, and mute / lock / collapse are kept.
- **Fixed:** the help text and the Load list were invisible. The panel uses global layering and popup contents were drawn under the popup card. All popups now lift their contents.
- **Fixed:** Length only applied on Enter. It now applies when you click away too, accepts seconds (`4s`), moves loop-out with it, and warns about keys past the end. A shaded **END** zone shows where the animation stops.
- **Smart keying.**
  - Keys and the playhead snap to whole frames, and playback pauses on a whole frame.
  - Keying on or within half a frame of an existing key **updates** that key instead of adding a second one. This works for Key Joint, Key Pose, Auto-Key, Studio-tool Auto-Key, paste and breakdown.
  - A joint's first key after frame 0 also keys its rest pose at frame 0, so the move animates in instead of popping.
  - **Step: +N** in the header moves the playhead forward after each key (pose-to-pose). ⚙ can include Auto-Key.
- **⚙ Settings** (saved per user): snapping, rest-pose hold, step size, step on Auto-Key, easing of new keys, auto-save interval.
- **Export to Roblox.**
  - **★ Publish to Roblox…** builds the KeyframeSequence and opens Studio's upload window.
  - **Save as .rbxm file…** and *Export to AnimSaves* (single rig or all rigs).
  - Paste the uploaded ID to create a ready `Animation` in `ReplicatedStorage.ExpAnimations`, with a script snippet.
- **Import KeyframeSequence** (Export tab or Project Hub) turns animations from the Animation Editor, Moon Animator or the Toolbox into editable keys.
- **Pose clipboard** (Rig Map): Copy pose → Paste / Paste mirrored, which is handy for walk cycles.
- **Missing objects.** Tracks whose object was renamed or deleted show ⚠. Select the right object and click the name to relink. Projects also find objects that were moved into another folder.
- **Fixed:** after Undo or opening a project, the gizmo kept keying an old copy of the track.

## Version 1.0 — smooth motion

- **Auto Smooth interpolation (new default).** The old Sine In-Out easing slowed to a stop at every key, which made motion look robotic. New keys now use a time-aware spline that flows through keys. It never overshoots holds or wobbles, and rotations are splined without euler flips. Old projects: Inspector → *Make everything Auto Smooth*.
- **Seamless loops.** When looping is on and a channel ends where it starts, the spline wraps around, so cycles have no hitch. *Make seamless loop* closes every channel and sets the loop range.
- **Exports bake the smooth motion** (KeyframeSequence, CurveAnimation and the cutscene package), so in-game playback matches the editor.
- **Smarter Key Pose.** It keys only joints you posed or already animated, so untouched joints stay clean.
- **Auto-Key catches Studio tools.** Moving or rotating an animated part or model with Studio's own Move / Rotate tools adds a key (one per drag).
- **Smarter picking.** Clicking a hat, accessory or welded prop poses the limb it's attached to. On skinned meshes you get the nearest bone. Selecting a Motor6D or Bone in the Explorer binds it. Custom rigs (joints in folders, no Humanoid) are detected.
- **Breakdown tool.** With a limb bound and no keys selected, the Inspector shows 0–100% buttons. They blend between the previous and next key and key the result, either for that joint or the whole rig.
- **Retime.** Select keys → Inspector → Faster / Slower.
- The status pill says whether the current frame is keyed and reminds you when Auto-Key is on.

## Version 1.0 — core fixes

- **Selection works.** The plugin called `plugin:GetSelectedInstances()`, which does not exist in Roblox, so it always saw nothing selected. It now uses the `Selection` service.
- **Limb picking.** Studio selects the whole model when you click a limb, so single joints could never be picked. The pose tools now pick limbs themselves, with a hover outline.
- **Gizmo actually drags.** The drag-start handler was never connected, and the joint math mixed two coordinate spaces. Both are fixed and checked with exact math tests.
- **IK rewritten.** The old solver crashed (it indexed a multi-return as a table).
- **Key values fixed.** *Key Pose* read joints as `C0·Rest⁻¹` instead of `Rest⁻¹·C0`, so limbs drifted on playback.
- **Exports fixed.** KeyframeSequence and CurveAnimation used joint names in a flat list. Roblox needs the part hierarchy (`HumanoidRootPart › LowerTorso › …`). Rotation curves were also written in degrees instead of radians.
- **Hotkeys work.** The handler read `input.ModifierKeys`, which doesn't exist, so it errored on every key. Keys are now also caught inside the panel.
- **Scrubbing.** It mixed viewport and panel coordinates. It now follows the mouse exactly.
- **Undo / Redo** keeps the playhead and re-attaches the real instances. Name lookups used to grab the wrong "Rig" when two had the same name.
- **Rest pose** is stored on each joint (`ExpAnimRestC0` attribute), so rigs saved mid-pose still reset correctly.
- **New:** status pill, tool bar, Key Joint, per-channel ◆ keys, key dragging, shift-select, easing presets, interpolation bars, playback speed, wheel zoom, and auto-paging during playback.

---

## Project layout

```
RobloxAnimator/
├─ ExpAnimatorStudio.rbxmx          # built plugin (install this)
├─ README.md
├─ build.py                         # rebuilds the .rbxmx from source
└─ ExpAnimatorStudio/
   ├─ MainPlugin.server.lua         # the ONLY file that touches `plugin`
   └─ Modules/
      ├─ Constants.luau             # theme, channel specs, easing lists, hotkeys
      ├─ Types.luau                 # shared type aliases
      ├─ UIBuilder.luau             # programmatic UI primitives
      ├─ Interpolation.luau         # easing, cubic-bezier, wiggle math
      ├─ RigController.luau         # rig discovery, edit-mode pose apply/mirror
      ├─ ProjectManager.luau        # serialize/undo/autosave
      ├─ TimelineEngine.luau        # state hub: tracks, keys, playback, audio
      ├─ ViewportGizmos.luau        # handles, IK, onion skin, cinema, subtitles
      ├─ CharacterInserter.luau     # block rigs + avatar import
      ├─ PoseLibrary.luau           # starter + custom poses
      ├─ EasyWeld.luau              # clean / weld / join / attach props
      ├─ Exporter.luau              # KeyframeSequence / CurveAnimation / cutscene
      ├─ CutscenePlayerTemplate.luau# generated runtime player source
      ├─ CurveEditorUI.luau         # graph editor + tangents
      ├─ ToolsDrawerUI.luau         # right-side tool tabs
      └─ TimelineUI.luau            # the whole panel
```

All modules receive dependencies through `Init(pluginRef, ctx, deps)` — no module reads the `plugin` global.

---

## Rebuild the plugin

After editing any source file:

```
python build.py
python _install.py     # copies it into %LOCALAPPDATA%\Roblox\Plugins (close Studio first)
```

Tests (no Studio needed):

```
python _compile.py                       # syntax-compile every script
python _smoke.py                         # regenerate the test modules
cd _smoke && %TEMP%\opencode\luau.exe main2.luau   # UI + workflow
luau.exe main.luau                       # older smoke test
python mk_math.py && luau.exe mathtest.luau   # exact joint / gizmo / IK math
```

This regenerates `ExpAnimatorStudio.rbxmx` from `MainPlugin.server.lua` + every `Modules/*.luau`. Then copy the fresh `.rbxmx` into your Plugins folder (close Studio first if it's open).

---

## Notes

- Sound/particle previews play in Edit Mode via clones parented to the panel's hidden `AudioHost`.
- Gizmos, onion skin, cinema letterbox, and subtitle overlays render in `CoreGui` (never saved into your place).
- Undo/redo is driven through `ProjectManager` snapshots and wrapped in `ChangeHistoryService` for exports.
- Everything is zero-dependency: no external packages, no image asset IDs.
