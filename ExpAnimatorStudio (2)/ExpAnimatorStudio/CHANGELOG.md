# Changelog

All notable changes to ExpAnimator Studio are documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [1.0.0] — Initial Release

### Added — Animation
- Timeline dope sheet editor with per-track keyframe rows, scrubbing, play/pause and loop playback.
- Visual easing graph editor with cubic Bezier handles; custom easings saved per keyframe.
- FK posing via drag handles on the bound rig; direct joint manipulation with live preview.
- Two-bone IK solver plus FABRIK multi-bone chains with pole-vector control.
- Pose library: save, name, browse and apply saved poses to any bound rig.

### Added — Cameras
- Camera shot system (shot list, duration, interpolation between shots).
- Frustum gizmo for in-viewport camera framing with FOV / roll handles.
- Motion path renderer showing interpolated camera trajectories in the workspace.

### Added — Audio
- Audio controller with sound preview, timeline-synced audio tracks and volume envelopes.

### Added — Environment
- Environment/lighting animation: time of day, fog, atmosphere, lighting property keyframes.

### Added — Export & Data
- Keyframe export (JSON) and full cutscene serialization/import/export.
- Project save/load with full history bridge integration.
- Runtime bundle export: self-contained cutscene player that needs **zero plugins** in-game.

### Added — Runtime
- `CutscenePlayerModule` for drop-in playback of exported cutscenes in any experience.
- Script templates for server runner and client playback out of the box.

### Added — Editor UX
- Unlimited undo/redo stack spanning every editor action.
- Dark/light theme sync with Studio theme; full UI library for widgets, dockable panels and dialogs.
- 4 built-in languages: English (en), Spanish (es), Chinese (zh), German (de).
- Icon system and config-driven editor defaults.

### Notes
- Zero external dependencies; pure Roblox Luau.
- Safety-first architecture (see README §1) — all editing is session-local, all destructive actions are undoable.
