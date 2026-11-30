--[[
    ExpAnimator Studio — CameraController
    ------------------------------------------------------------------
    Camera keying and viewport preview for the timeline. Owns the two
    camera channels (CFrame track, Kind "Camera" + FieldOfView track,
    Kind "Number", both targeting game.Workspace.CurrentCamera), the
    undo-aware "Key From View" action, Scriptable-camera preview with
    its snapshot/restore guarantees (Section 1, Rule 6), and the
    "Camera" playback applier registered with the TimelineEngine so
    scrubbing and playback drive workspace.CurrentCamera while preview
    is enabled. The global `plugin` is never touched (Rule 1); no
    UserInputService is used anywhere (Rule 2); every camera write is
    transient preview state restored on Stop/Unload/Destroy (Rule 6).
    License: MIT (see repository root)
]]

local Maid = require(script.Parent.Parent.Core.Maid)

local CameraController = {}
CameraController.Name = "Camera"

-- ================================================================== constants
-- The identity triples below are FROZEN by INTERFACES.md §5 — TimelineEngine
-- groups tracks by them and the serializers round-trip them verbatim.

local CAMERA_TARGET_PATH = "game.Workspace.CurrentCamera"
local PROPERTY_CFRAME = "CFrame"
local PROPERTY_FOV = "FieldOfView"

local CFRAME_TRACK_NAME = "Camera.CFrame"
local FOV_TRACK_NAME = "Camera.FieldOfView"

--- Fallback vertical field of view when the FOV channel has no sample
--- (fresh camera or a CFrame-only project).
local DEFAULT_FOV = 70

--- Roblox Camera.FieldOfView only accepts [1, 120]; a corrupt track value
--- would otherwise make the property write throw every applier tick.
local MIN_VALID_FOV = 1
local MAX_VALID_FOV = 120

local function clampFov(fov)
    return math.clamp(tonumber(fov) or DEFAULT_FOV, MIN_VALID_FOV, MAX_VALID_FOV)
end

--- The two frozen channel identities (INTERFACES.md §5). Single source of
--- truth for creation (EnsureTracks), lookup (resolveTrack), validation
--- (EnsureTracks sanity check) and the timeline's camera grouping.
local TRACK_IDENTITIES = {
    CFrame = {
        Kind = "Camera",
        TargetPath = CAMERA_TARGET_PATH,
        Property = PROPERTY_CFRAME,
        Name = CFRAME_TRACK_NAME,
    },
    FieldOfView = {
        Kind = "Number",
        TargetPath = CAMERA_TARGET_PATH,
        Property = PROPERTY_FOV,
        Name = FOV_TRACK_NAME,
    },
}

-- ====================================================================== state

local _pluginRef = nil -- [Rule 1] captured reference; the global is never read here
local _services = nil
local _maid = nil
local _destroyed = false

-- Cached track references. Every public getter re-validates the cache
-- against the Engine registry, so a project reload / track removal can
-- never leave this module holding a destroyed TrackModel.
local _cframeTrack = nil
local _fovTrack = nil

-- Preview session state (Rule 6):
--   _previewEnabled : applier no-ops while false (editor camera is sacred)
--   _snapshot       : captured EXACTLY ONCE per preview session
local _previewEnabled = false
local _snapshot = nil -- { CameraType = Enum.CameraType, CFrame = CFrame, FieldOfView = number }

-- ===================================================================== helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] Camera: " .. tostring(message))
end

--- Fragile Studio access, guarded: workspace.CurrentCamera can be briefly
--- nil across camera swaps, and a nil here must never kill the applier.
local function getCamera()
    local ok, camera = pcall(function()
        return workspace.CurrentCamera
    end)
    if ok and camera ~= nil then
        return camera
    end
    return nil
end

--- Human-readable identity of a track for warning messages.
local function describeTrack(track)
    if track == nil then
        return "nil"
    end
    return string.format("%s (Kind=%s Property=%s)",
        tostring(track.Name), tostring(track.Kind), tostring(track.Property))
end

--- A track matches a frozen channel identity when all four fields agree.
local function matchesIdentity(track, identity)
    return track ~= nil
        and track.Kind == identity.Kind
        and track.TargetPath == identity.TargetPath
        and track.Property == identity.Property
end

--- Frozen identity triple of the camera CFrame channel (contract §5).
local function isCFrameTrack(track)
    return matchesIdentity(track, TRACK_IDENTITIES.CFrame)
end

--- Frozen identity triple of the camera FieldOfView channel (contract §5).
local function isFovTrack(track)
    return matchesIdentity(track, TRACK_IDENTITIES.FieldOfView)
end

local function isCameraTrack(track)
    return isCFrameTrack(track) or isFovTrack(track)
end

--- Find a track by its frozen identity on the camera target. Uses the
--- contract API Engine:FindTrack; pcall-guarded so a torn-down engine
--- cannot throw into a signal handler.
local function resolveTrack(identity)
    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil or type(engine.FindTrack) ~= "function" then
        return nil
    end
    local ok, track = pcall(function()
        return engine:FindTrack(function(t)
            return matchesIdentity(t, identity)
        end)
    end)
    if ok then
        return track -- may be nil when the channel does not exist yet
    end
    return nil
end

--- A cached track is only trustworthy while the Engine still registers it.
--- Returns the live track or nil (which makes the next getter re-resolve).
local function validCache(track)
    if track == nil then
        return nil
    end
    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil or type(engine.TrackById) ~= "function" then
        return track
    end
    local ok, live = pcall(function()
        return engine:TrackById(track.Id)
    end)
    if ok and live == track then
        return track
    end
    return nil
end

--- Drop cached references (project reload, track removal, undo of track
--- creation). Cheap and idempotent.
function CameraController._invalidateCache()
    _cframeTrack = nil
    _fovTrack = nil
end

-- ================================================================== lifecycle

function CameraController.Init(pluginRef, services)
    -- [Rule 1] the plugin reference arrives as a parameter; the global
    -- `plugin` is only ever touched inside MainPlugin.server.luau.
    _pluginRef = pluginRef
    _services = services
    _maid = Maid.new("CameraController")
    _cframeTrack, _fovTrack = nil, nil
    _previewEnabled = false
    _snapshot = nil
    _destroyed = false
end

function CameraController.Start()
    if _services == nil or _services.Engine == nil then
        logWarn("Start called before Init or without Engine — applier not registered")
        return
    end
    local engine = _services.Engine

    -- Contract §5: the playhead dataflow. The Engine calls this closure
    -- with (time, mode) on every scrub tick and playback frame.
    engine:RegisterApplier("Camera", function(time, mode)
        CameraController:ApplyAt(time, mode)
    end)

    -- Cache maintenance: loaded/new projects destroy every track; keep the
    -- getters honest even if a removal bypasses our identity check.
    _maid:GiveTask(engine.TrackRemoved:Connect(function(track)
        if isCameraTrack(track) then
            CameraController._invalidateCache()
        end
    end))
    _maid:GiveTask(engine.ProjectChanged:Connect(function()
        CameraController._invalidateCache()
    end))

    -- While preview is enabled, key edits (add / undo / redo / drag) must
    -- instantly re-apply at the playhead so the viewport follows the data.
    _maid:GiveTask(engine.KeysChanged:Connect(function(track)
        if not _previewEnabled or _destroyed or not isCameraTrack(track) then
            return
        end
        CameraController:ApplyAt(engine.Playhead, "Scrub")
    end))

    -- NOTE (Rule 6 restore wiring): Engine:Stop() already calls
    -- _services.Camera:DisablePreview() as part of its frozen stop sequence,
    -- and MainPlugin's Unloading teardown calls it again before Destroy.
    -- Both paths funnel into DisablePreview below — no extra subscription.
end

function CameraController.Destroy()
    _destroyed = true
    -- [Rule 6] restore the user's editor camera before any teardown order
    -- detail can matter. Safe even if preview was never enabled.
    CameraController:DisablePreview()
    if _maid ~= nil then
        _maid:Clean()
    end
    CameraController._invalidateCache()
    _snapshot = nil
end

-- ====================================================================== tracks

function CameraController:GetCFrameTrack()
    _cframeTrack = validCache(_cframeTrack) or resolveTrack(TRACK_IDENTITIES.CFrame)
    return _cframeTrack
end

function CameraController:GetFovTrack()
    _fovTrack = validCache(_fovTrack) or resolveTrack(TRACK_IDENTITIES.FieldOfView)
    return _fovTrack
end

--- Lazily create (or fetch) BOTH camera channels and return them as
--- (cframeTrack, fovTrack). Identity is created exactly as frozen in §5:
---   { Kind = "Camera", TargetPath = "game.Workspace.CurrentCamera", Property = "CFrame" }
---   { Kind = "Number", TargetPath = "game.Workspace.CurrentCamera", Property = "FieldOfView" }
--- Engine:EnsureTrack matches on Kind+TargetPath+Property, so repeated
--- calls (every Key From View, every panel refresh) are free after the
--- first one. Either return value may be nil if the Engine is unavailable —
--- callers treat that as "nothing keyed" rather than an error.
function CameraController:EnsureTracks()
    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil or type(engine.EnsureTrack) ~= "function" then
        logWarn("EnsureTracks: TimelineEngine unavailable — camera channels not created")
        return self:GetCFrameTrack(), self:GetFovTrack()
    end

    local cframeTrack = self:EnsureOneTrack(TRACK_IDENTITIES.CFrame)
    local fovTrack = self:EnsureOneTrack(TRACK_IDENTITIES.FieldOfView)
    return cframeTrack, fovTrack
end

--- Create-or-fetch a single channel from its frozen identity and sanity-
--- check what the Engine handed back (a mismatched identity would poison
--- the applier and the frustum renderer downstream).
function CameraController:EnsureOneTrack(identity)
    local engine = _services.Engine

    local existing = self:GetCFrameTrack()
    if identity == TRACK_IDENTITIES.FieldOfView then
        existing = self:GetFovTrack()
    end
    if existing ~= nil then
        return existing
    end

    local ok, track = pcall(engine.EnsureTrack, engine, {
        Name = identity.Name,
        Kind = identity.Kind,
        TargetPath = identity.TargetPath,
        Property = identity.Property,
    })
    if not ok or track == nil then
        logWarn("EnsureTracks: could not create track '"
            .. tostring(identity.Name) .. "': " .. tostring(ok and "nil track" or track))
        return nil
    end
    if not matchesIdentity(track, identity) then
        logWarn("EnsureTracks: Engine returned a foreign identity: "
            .. describeTrack(track))
        return nil
    end

    if identity == TRACK_IDENTITIES.CFrame then
        _cframeTrack = track
    else
        _fovTrack = track
    end
    return track
end

-- ====================================================================== keying

--- Key BOTH camera tracks from the live editor view (workspace.CurrentCamera).
--- Undo coverage flows through Engine:AddKeyWithUndo (Rule 6), which snaps
--- to the timeline FPS, clamps to [0, Length] and pushes one coalescible
--- command per key. `time` defaults to the current playhead.
--- Returns (cframeKey, fovKey); either may be nil when keying was refused.
function CameraController:KeyFromView(time)
    local camera = getCamera()
    if camera == nil then
        logWarn("KeyFromView: workspace.CurrentCamera unavailable — nothing keyed")
        return nil, nil
    end

    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil or type(engine.AddKeyWithUndo) ~= "function" then
        logWarn("KeyFromView: Engine:AddKeyWithUndo unavailable — nothing keyed")
        return nil, nil
    end

    local playhead = tonumber(engine.Playhead) or 0
    local t = tonumber(time) or playhead

    local cframeTrack, fovTrack = self:EnsureTracks()
    if cframeTrack == nil or fovTrack == nil then
        return nil, nil
    end

    -- Read the live view first: a failed property read must not leave the
    -- pair half-keyed with garbage.
    local viewCFrame = nil
    local viewFov = DEFAULT_FOV
    pcall(function()
        viewCFrame = camera.CFrame
    end)
    pcall(function()
        local fov = camera.FieldOfView
        if type(fov) == "number" then
            viewFov = clampFov(fov)
        end
    end)
    if viewCFrame == nil then
        logWarn("KeyFromView: could not read camera.CFrame — nothing keyed")
        return nil, nil
    end

    local cframeKey, fovKey = nil, nil
    local okCf, keyCf = pcall(function()
        return engine:AddKeyWithUndo(cframeTrack, t, viewCFrame)
    end)
    if okCf then
        cframeKey = keyCf
    else
        logWarn("KeyFromView: CFrame key failed: " .. tostring(keyCf))
    end

    local okNum, keyNum = pcall(function()
        return engine:AddKeyWithUndo(fovTrack, t, viewFov)
    end)
    if okNum then
        fovKey = keyNum
    else
        logWarn("KeyFromView: FieldOfView key failed: " .. tostring(keyNum))
    end

    return cframeKey, fovKey
end

-- ===================================================================== preview
-- [Rule 6] Preview owns a snapshot captured ONCE per preview session and
-- restores it on DisablePreview / Engine:Stop / the MainPlugin unload path
-- / Destroy. Camera preview is transient viewport state — exactly like the
-- rig C0 snapshots (Rule 3/6) — so it deliberately does NOT route through
-- services.History.Record: it must never pollute the Studio undo history.

--- Capture {CameraType, CFrame, FieldOfView} with per-property guards so a
--- partially failing read still yields a restorable snapshot.
local function captureSnapshot(camera)
    local snapshot = {}

    local okType, cameraType = pcall(function()
        return camera.CameraType
    end)
    snapshot.CameraType = (okType and typeof(cameraType) == "EnumItem")
        and cameraType or Enum.CameraType.Custom

    local okCf, cframe = pcall(function()
        return camera.CFrame
    end)
    snapshot.CFrame = (okCf and typeof(cframe) == "CFrame") and cframe or CFrame.identity

    local okFov, fov = pcall(function()
        return camera.FieldOfView
    end)
    snapshot.FieldOfView = (okFov and type(fov) == "number") and fov or DEFAULT_FOV

    return snapshot
end

--- Enable or disable Scriptable camera preview. Enabling captures the
--- snapshot exactly once (repeat EnablePreview(true) calls never overwrite
--- it — Rule 6 "capture once") and immediately applies the sampled keyed
--- state at the current playhead. Disabling routes into DisablePreview.
function CameraController:EnablePreview(enabled)
    enabled = enabled == true
    if enabled == _previewEnabled then
        return _previewEnabled -- no state churn, no snapshot overwrite
    end
    if not enabled then
        self:DisablePreview()
        return false
    end

    local camera = getCamera()
    if camera == nil then
        logWarn("EnablePreview: no workspace.CurrentCamera — preview stays off")
        return false
    end

    _snapshot = captureSnapshot(camera)
    _previewEnabled = true

    -- Jump straight to the keyed state at the playhead so enabling preview
    -- is visually equivalent to a scrub (mode "Scrub" behaves the same).
    local playhead = 0
    local engine = _services ~= nil and _services.Engine or nil
    if engine ~= nil then
        playhead = tonumber(engine.Playhead) or 0
    end
    self:ApplyAt(playhead, "Scrub")
    return true
end

--- Restore the snapshot (CameraType, CFrame, FieldOfView) and hand control
--- back to Studio by forcing CameraType back to Custom. Every write is
--- individually guarded: one failed restore must not abort the others
--- (Rule 6 restore guarantee). Safe to call when preview was never enabled.
function CameraController:DisablePreview()
    _previewEnabled = false
    local snapshot = _snapshot
    _snapshot = nil
    if snapshot == nil then
        return
    end

    local camera = getCamera()
    if camera == nil then
        logWarn("DisablePreview: workspace.CurrentCamera vanished before restore")
        return
    end

    pcall(function()
        camera.CFrame = snapshot.CFrame
        camera.FieldOfView = snapshot.FieldOfView
        camera.CameraType = snapshot.CameraType
    end)
    pcall(function()
        camera.CameraType = Enum.CameraType.Custom
    end)
end

function CameraController:IsPreviewEnabled()
    return _previewEnabled
end

-- ===================================================================== applier

--- Engine applier body (registered as "Camera" in Start). While preview is
--- DISABLED this is a strict no-op — the user's editor camera is never
--- touched. `mode` ("Scrub" | "Play") behaves identically: the applied
--- state is a pure function of the tracks and `time`, so scrubbing and
--- playback share one deterministic path.
---
--- Contract §5: CameraType = Scriptable, CFrame = sampled cframe-track
--- value (Track:Sample), FieldOfView = sampled fov value with a 70°
--- fallback when the FOV channel has no sample. A missing CFrame sample
--- (empty track) leaves the current camera position untouched.
function CameraController:ApplyAt(time, mode)
    _ = mode -- "Scrub" and "Play" are intentionally treated the same
    if _destroyed or not _previewEnabled then
        return
    end
    local camera = getCamera()
    if camera == nil then
        return
    end

    local sampledCFrame = nil
    local cframeTrack = self:GetCFrameTrack()
    if cframeTrack ~= nil then
        local ok, value = pcall(function()
            return cframeTrack:Sample(time)
        end)
        if ok and typeof(value) == "CFrame" then
            sampledCFrame = value
        end
    end

    local sampledFov = nil
    local fovTrack = self:GetFovTrack()
    if fovTrack ~= nil then
        local okFov, valueFov = pcall(function()
            return fovTrack:Sample(time)
        end)
        if okFov and type(valueFov) == "number" then
            sampledFov = clampFov(valueFov)
        end
    end

    pcall(function()
        camera.CameraType = Enum.CameraType.Scriptable
        if sampledCFrame ~= nil then
            camera.CFrame = sampledCFrame
        end
        camera.FieldOfView = sampledFov or DEFAULT_FOV
    end)
end

-- ===================================================================== queries

--- Move the playhead to a camera key's time. This is the whole "Focus
--- Nearest Key" data path (CameraPanel → here → Engine:SetPlayhead).
function CameraController:FocusKey(key)
    if key == nil or type(key.Time) ~= "number" then
        return false
    end
    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil or type(engine.SetPlayhead) ~= "function" then
        return false
    end
    local ok, err = pcall(function()
        engine:SetPlayhead(key.Time)
    end)
    if not ok then
        logWarn("FocusKey: SetPlayhead failed: " .. tostring(err))
        return false
    end
    return true
end

return CameraController
