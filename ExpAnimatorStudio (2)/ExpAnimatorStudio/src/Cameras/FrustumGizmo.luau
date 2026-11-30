--[[
    ExpAnimator Studio — FrustumGizmo
    ------------------------------------------------------------------
    Viewport frustum visualization for the camera key NEAREST the
    playhead: 12 frustum edges + an eye-point cross drawn through a
    Gizmos wireframe (WireframeHandleAdornment adorned to
    workspace.Terrain with identity CFrame, AlwaysOnTop + ZIndex = -1
    — Section 1, Rule 5, enforced inside Gizmos.CreateWireframe).
    Redraws are throttled to 30 Hz via os.clock. Never touches the
    global `plugin` (Rule 1); no UserInputService (Rule 2).
    License: MIT (see repository root)
]]

local RunService = game:GetService("RunService")

local Maid = require(script.Parent.Parent.Core.Maid)

local FrustumGizmo = {}
FrustumGizmo.Name = "Frustum"

-- ================================================================== constants

local FRUSTUM_NEAR = 0.5        -- studs, near plane distance (frozen §5)
local FRUSTUM_FAR = 8           -- studs, far plane distance (frozen §5)
local FRUSTUM_ASPECT = 16 / 9   -- frozen §5 aspect ratio
local DEFAULT_FOV = 70          -- fallback when the FOV channel has no sample (frozen §5)
local EYE_CROSS_SIZE = 1        -- studs, total length of each eye-cross axis
local REDRAW_INTERVAL = 1 / 30  -- seconds between redraws (30 Hz throttle, os.clock)
local WIRE_NAME = "ExpFrustum"  -- registry name inside the Gizmos folder
local LINE_THICKNESS = 0.03     -- studs, matches the Gizmos wireframe default

-- ====================================================================== state

local _pluginRef = nil -- [Rule 1] captured reference; the global is never read here
local _services = nil
local _maid = nil
local _destroyed = false

local _visible = false
local _wire = nil            -- WireframeHandleAdornment (lazily acquired from Gizmos)
local _lastDraw = 0          -- os.clock() timestamp of the last completed redraw
local _scheduledConn = nil   -- Heartbeat connection parking one throttled redraw
local _warnedNoWire = false  -- warn-once flag for a missing Gizmos layer

-- ===================================================================== helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] Frustum: " .. tostring(message))
end

--- Resolve one of the two camera channels (contract §5) through the frozen
--- Camera contract getter, pcall-guarded — a missing Camera module or a
--- failed read must degrade the gizmo, never crash a signal handler.
---   "CFrame" -> Camera:GetCFrameTrack() (Kind "Camera")
---   "FieldOfView" -> Camera:GetFovTrack() (Kind "Number")
local function resolveCameraChannel(channel)
    local getter = (channel == "CFrame") and "GetCFrameTrack" or "GetFovTrack"

    local camera = _services ~= nil and _services.Camera or nil
    if camera == nil or type(camera[getter]) ~= "function" then
        return nil
    end
    local ok, track = pcall(function()
        return camera[getter](camera)
    end)
    if ok then
        return track
    end
    return nil
end

--- Lazily acquire the shared wireframe layer. Gizmos.CreateWireframe is a
--- plain (dot) factory — the props table is passed directly. Parenting to
--- CoreGui, the Terrain adornment with identity CFrame and the
--- AlwaysOnTop + ZIndex = -1 pairing are ALL Gizmos' responsibility
--- ([Rule 5]); this module only supplies its identity and accent tint.
local function acquireWire()
    if _wire ~= nil and _wire.Parent ~= nil then
        return _wire
    end
    _wire = nil

    local gizmos = _services ~= nil and _services.Gizmos or nil
    if gizmos == nil or type(gizmos.CreateWireframe) ~= "function" then
        return nil
    end

    -- Theme accent-ish tint, resolved defensively (Theme is studio-aware).
    local accent = Color3.fromRGB(23, 162, 232) -- #17A2E8 fallback
    local theme = _services.Theme
    if theme ~= nil and type(theme.Get) == "function" then
        local ok, color = pcall(theme.Get, theme, "Accent")
        if ok and typeof(color) == "Color3" then
            accent = color
        end
    end

    -- Gizmos.CreateWireframe is dot-defined (props is its ONLY argument),
    -- matching the Gizmos call convention used across the suite.
    local ok, wire = pcall(gizmos.CreateWireframe, {
        Name = WIRE_NAME,
        Color3 = accent,
        Transparency = 0,
        LineThickness = LINE_THICKNESS,
        -- AlwaysOnTop + ZIndex = -1 defaults live inside Gizmos ([Rule 5]).
    })
    if ok and wire ~= nil then
        _wire = wire
        _warnedNoWire = false
        return _wire
    end

    if not _warnedNoWire then
        _warnedNoWire = true
        logWarn("Gizmos wireframe unavailable — frustum drawing disabled")
    end
    return nil
end

--- Empty the wireframe before a redraw; returns the adornment to draw
--- into, or nil when drawing is impossible. WireframeHandleAdornment
--- Clear() is pcall-guarded: on Studio builds without it we recreate the
--- adornment instead (destroying a registry entry is safe — Gizmos'
--- ReleaseHandles pcalls its teardown list; Gizmos:CleanupAll owns unload).
local function clearWire()
    local wire = _wire
    if wire == nil or wire.Parent == nil then
        _wire = nil
        return acquireWire()
    end

    local ok = pcall(function() return wire:Clear() end)
    if ok then
        return wire
    end

    pcall(function() wire:Destroy() end)
    _wire = nil
    return acquireWire()
end

--- Tear the wireframe down completely (no lines, no adornment): used by
--- SetVisible(false) and whenever there is nothing left to draw.
local function hideWire()
    if _wire ~= nil then
        pcall(function() _wire:Destroy() end)
        _wire = nil
    end
end

--- Cancel a parked throttled redraw, if one exists.
local function cancelScheduled()
    if _scheduledConn ~= nil then
        pcall(function() _scheduledConn:Disconnect() end)
        _scheduledConn = nil
    end
end

-- ==================================================================== geometry

--- Eight frustum corner points in WORLD space around `eye` (a CFrame whose
--- -Z axis is the view direction, per Roblox camera convention). FOV is
--- the vertical field of view in degrees; horizontal extent follows from
--- the frozen 16/9 aspect. The wireframe's identity CFrame means these raw
--- world coordinates are already in adornment space ([Rule 5]).
local function frustumRings(eye, fovDegrees)
    local tanHalf = math.tan(math.rad(fovDegrees) * 0.5)
    local function ring(distance)
        local halfHeight = tanHalf * distance
        local halfWidth = halfHeight * FRUSTUM_ASPECT
        return {
            eye:PointToWorldSpace(Vector3.new(-halfWidth, halfHeight, -distance)), -- top-left
            eye:PointToWorldSpace(Vector3.new(halfWidth, halfHeight, -distance)),  -- top-right
            eye:PointToWorldSpace(Vector3.new(halfWidth, -halfHeight, -distance)), -- bottom-right
            eye:PointToWorldSpace(Vector3.new(-halfWidth, -halfHeight, -distance)),-- bottom-left
        }
    end
    return ring(FRUSTUM_NEAR), ring(FRUSTUM_FAR)
end

--- 12 edges: the near rectangle, the far rectangle, and 4 silhouette
--- connectors between matching corners.
local function drawFrustumEdges(wire, nearRing, farRing)
    local edges = {
        { nearRing[1], nearRing[2] }, { nearRing[2], nearRing[3] },
        { nearRing[3], nearRing[4] }, { nearRing[4], nearRing[1] },
        { farRing[1], farRing[2] },   { farRing[2], farRing[3] },
        { farRing[3], farRing[4] },   { farRing[4], farRing[1] },
        { nearRing[1], farRing[1] },  { nearRing[2], farRing[2] },
        { nearRing[3], farRing[3] },  { nearRing[4], farRing[4] },
    }
    for _, edge in ipairs(edges) do
        pcall(function() wire:AddLine(edge[1], edge[2]) end)
    end
end

--- A small cross at the eye point: one short segment per camera axis
--- (right / up / look tripod) so the eye position reads at any angle.
local function drawEyeCross(wire, eye)
    local half = EYE_CROSS_SIZE * 0.5
    local center = eye.Position
    local axes = { eye.RightVector, eye.UpVector, eye.LookVector }
    for _, axis in ipairs(axes) do
        pcall(function() wire:AddLine(center - axis * half, center + axis * half) end)
    end
end

-- ==================================================================== throttle

--- 30 Hz redraw throttle that never drops the final playhead movement: a
--- request either draws immediately (interval elapsed) or parks ONE
--- Heartbeat connection that fires as soon as the interval passes; while
--- parked, further requests are absorbed (latest state wins).
local function requestRedraw()
    if _destroyed or not _visible then
        return
    end
    if _scheduledConn ~= nil then
        return -- already parked; it converges on the newest state by itself
    end

    local dueAt = _lastDraw + REDRAW_INTERVAL
    if os.clock() >= dueAt then
        _lastDraw = os.clock()
        FrustumGizmo:Update()
        return
    end

    _scheduledConn = RunService.Heartbeat:Connect(function()
        if os.clock() < dueAt then
            return -- keep parking until the 30 Hz window elapses
        end
        _scheduledConn:Disconnect()
        _scheduledConn = nil
        if _destroyed or not _visible then
            return
        end
        _lastDraw = os.clock()
        FrustumGizmo:Update()
    end)
    _maid:GiveTask(_scheduledConn)
end

-- ====================================================================== update

--- Redraw the frustum of the camera key NEAREST the playhead. Contract §5
--- geometry: position = the key's stored CFrame (key.Value DIRECTLY — NOT
--- a track Sample: the cone sits on the authored key pose, not an
--- interpolation towards it), FOV = fov-track sample at the key's own time
--- with a 70° fallback, aspect 16/9, near 0.5, far 8 studs. No camera
--- keys → clear the wireframe.
function FrustumGizmo:Update()
    if _destroyed or not _visible then
        return
    end

    local track = resolveCameraChannel("CFrame")
    local okKeys, keys = false, nil
    if track ~= nil then
        okKeys, keys = pcall(track.GetKeys, track)
    end
    if not okKeys or type(keys) ~= "table" or #keys == 0 then
        hideWire()
        return
    end

    local engine = _services ~= nil and _services.Engine or nil
    local playhead = (engine ~= nil and tonumber(engine.Playhead)) or 0

    -- Nearest key to the playhead (linear scan; camera tracks are small).
    local nearest = nil
    local bestDelta = math.huge
    for _, key in ipairs(keys) do
        local delta = math.abs(key.Time - playhead)
        if delta < bestDelta then
            nearest = key
            bestDelta = delta
        end
    end

    -- The key's stored value IS the cone origin — never Sample() here.
    local eye = nearest.Value
    if typeof(eye) ~= "CFrame" then
        logWarn("Update: camera key value is not a CFrame — cleared")
        hideWire()
        return
    end

    -- FOV sampled AT the key's time, falling back to 70 when unsampled.
    local fov = DEFAULT_FOV
    local fovTrack = resolveCameraChannel("FieldOfView")
    if fovTrack ~= nil then
        local ok, value = pcall(fovTrack.Sample, fovTrack, nearest.Time)
        if ok and type(value) == "number" and value > 0 then
            fov = math.clamp(value, 1, 120)
        end
    end

    local wire = clearWire()
    if wire == nil then
        return -- Gizmos layer unavailable (warn-once already fired)
    end

    local nearRing, farRing = frustumRings(eye, fov)
    drawFrustumEdges(wire, nearRing, farRing)
    drawEyeCross(wire, eye)
end

-- ================================================================== visibility

--- Show/hide the frustum. SetVisible(true) always performs a fresh update
--- (the nearest key may have moved since the last draw); SetVisible(false)
--- tears the wireframe down completely so nothing adorns the viewport.
function FrustumGizmo:SetVisible(visible)
    visible = visible == true
    if _destroyed then
        return false
    end
    _visible = visible

    if visible then
        _lastDraw = 0 -- force-immediate: bypass the throttle on re-enable
        FrustumGizmo:Update()
    else
        cancelScheduled()
        hideWire()
    end
    return _visible
end

function FrustumGizmo:IsVisible()
    return _visible
end

-- =================================================================== lifecycle

function FrustumGizmo.Init(pluginRef, services)
    -- [Rule 1] pluginRef arrives as a parameter; the global is never read here.
    _pluginRef = pluginRef
    _services = services
    _maid = Maid.new("FrustumGizmo")
    _destroyed, _visible, _wire = false, false, nil
    _scheduledConn, _lastDraw, _warnedNoWire = nil, 0, false
end

function FrustumGizmo.Start()
    if _services == nil or _services.Engine == nil then
        logWarn("Start called before Init or without Engine — no subscriptions")
        return
    end
    local engine = _services.Engine

    -- Playhead movement drives redraws through the 30 Hz os.clock throttle.
    _maid:GiveTask(engine.PlayheadChanged:Connect(function()
        requestRedraw()
    end))

    -- Key edits on the camera CFrame channel redraw immediately: they are
    -- user-driven (low frequency) and the cone must follow add/remove/undo
    -- without waiting for a playhead tick.
    _maid:GiveTask(engine.KeysChanged:Connect(function(track)
        local current = resolveCameraChannel("CFrame")
        if current ~= nil and track == current then
            _lastDraw = os.clock()
            FrustumGizmo:Update()
        end
    end))

    -- Keep the accent tint live across Studio dark/light theme switches.
    local theme = _services.Theme
    if theme ~= nil and theme.ThemeChanged ~= nil then
        _maid:GiveTask(theme.ThemeChanged:Connect(function()
            if _wire ~= nil and _wire.Parent ~= nil then
                pcall(function()
                    _wire.Color3 = theme:Get("Accent")
                end)
            end
        end))
    end
end

function FrustumGizmo.Destroy()
    _destroyed = true
    _visible = false

    cancelScheduled()

    if _wire ~= nil then
        -- Destroy ONLY this module's adornment: Gizmos:ReleaseHandles() is a
        -- SHARED registry flush (IK spheres / motion paths live there too)
        -- and must never be called by one gizmo owner ([Rule 5]).
        pcall(function() _wire:Destroy() end)
        _wire = nil
    end

    if _maid ~= nil then
        _maid:Clean()
    end
end

return FrustumGizmo
