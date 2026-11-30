--[[
    ExpAnimator Studio — MotionPathRenderer
    ------------------------------------------------------------------
    Viewport overlay for trajectories: samples every Camera track (and,
    when opted in, every Part track) into a world-space polyline, one
    box marker per keyframe, look-direction ticks on camera keys,
    travel-direction ticks along the polyline and a live playhead
    cursor.

    Rule 5 discipline for this module: ALL geometry goes through ONE
    WireframeHandleAdornment acquired via services.Gizmos.CreateWireframe
    (dot call — props is the only argument, same convention FrustumGizmo
    uses). The adornment lives in the CoreGui gizmo folder,
    is adorned to workspace.Terrain with identity CFrame — so every
    AddLine / AddPath / AddBox coordinate is raw world-space — and uses
    AlwaysOnTop = true together with ZIndex = -1 to dodge Studio's
    half-brightness dimming of ZIndex >= 0 lines. Hiding flips Visible
    only (the instance is kept for the next toggle); Destroy releases
    it via pcall and drops every listener through the module Maid.

    Redraws are throttled to 10 Hz (os.clock based, leading edge plus a
    Heartbeat-pumped trailing flush) so drag-scrubbing and playback
    never flood the adornment. The global `plugin` is never touched
    (Rule 1); no UserInputService is used anywhere (Rule 2).
    License: MIT (see repository root)
]]

local RunService = game:GetService("RunService")

local Maid = require(script.Parent.Parent.Core.Maid)
local Config = require(script.Parent.Parent.Core.Config)

local MotionPath = {}
MotionPath.Name = "MotionPath"

-- ============================================================== constants

local WIREFRAME_NAME = "ExpMotionPath"
local SAMPLE_STEP = 0.05            -- seconds between path samples (contract)
local MAX_SAMPLES = 4000            -- per-track sample cap for very long timelines
local MIN_POINTS_FOR_PATH = 2       -- AddPath needs at least a segment
local KEY_MARKER_SIZE = Vector3.new(0.35, 0.35, 0.35)
local PLAYHEAD_MARKER_SIZE = Vector3.new(0.6, 0.6, 0.6)
local LOOK_TICK_LENGTH = 1.75       -- studs of look-direction tick at camera keys
local DIRECTION_TICK_STRIDE = 12    -- one travel tick every N path samples
local DIRECTION_TICK_LENGTH = 0.6
local POINT_EPSILON = 1e-4          -- dedupe threshold for zero-length segments
local REDRAW_INTERVAL = 0.1         -- 10 Hz throttle window (os.clock based)

-- ================================================================== state

local _pluginRef = nil -- [Rule 1] captured reference; the global is never read here
local _services = nil
local _maid = Maid.new("MotionPathRenderer")

local _wireframe = nil              -- the single WireframeHandleAdornment [Rule 5]
local _visible = false
local _showParts = false
local _destroyed = false
local _wireframeWarned = false      -- warn-once when Gizmos cannot host adornments

-- Trailing-flush pump: the leading-edge gate drops events inside the
-- 10 Hz window and marks a slot pending; a shared Heartbeat connection
-- (created lazily, self-disconnecting when idle) flushes the newest
-- state exactly one interval later. No deprecated task.delay involved.
local _lastPlayheadDraw = 0
local _pendingPlayhead = false
local _lastKeysDraw = 0
local _pendingKeys = false
local _pumpConn = nil

-- Geometry cache. Rebuilt on Update / keys / tracks / state changes and
-- replayed cheaply on throttled playhead ticks — the path itself does
-- not move with the playhead, only the cursor does.
local _cache = { Paths = {}, Boxes = {}, Lines = {} }

-- ================================================================= helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] MotionPath: " .. tostring(message))
end

--- Acquire (or re-acquire) the single motion-path wireframe [Rule 5].
--- Re-acquisition covers any external teardown of our adornment (unload
--- path, CleanupAll) — our next draw simply rebuilds instead of drawing
--- into a dead instance.
local function ensureWireframe()
    if _destroyed then
        return nil
    end
    if _wireframe ~= nil and _wireframe.Parent ~= nil then
        return _wireframe
    end
    local gizmos = _services ~= nil and _services.Gizmos or nil
    if gizmos == nil then
        return nil
    end
    -- [Rule 5] ONE world-space wireframe per renderer, created through
    -- the GizmoManager so it lands in CoreGui, adorned to
    -- workspace.Terrain, AlwaysOnTop with ZIndex = -1.
    -- NOTE: Gizmos.CreateWireframe is dot-defined (props is its only
    -- argument, same convention FrustumGizmo relies on) — a colon call
    -- would pass the Gizmos module as `props` and silently drop the
    -- name / accent color / line thickness below.
    local wireframe = gizmos.CreateWireframe({
        Name = WIREFRAME_NAME,
        Color3 = (_services.Theme ~= nil) and _services.Theme:Get("Accent") or nil,
        LineThickness = 0.04,
    })
    if wireframe == nil then
        -- GizmoManager could not reach CoreGui (restricted context):
        -- degrade to a silent no-op overlay instead of throwing per draw.
        if not _wireframeWarned then
            _wireframeWarned = true
            logWarn("no wireframe host available — path overlay disabled")
        end
        return nil
    end
    _wireframe = wireframe
    wireframe.Visible = _visible
    return wireframe
end

--- Recolor from the live Studio theme (dark / light accent swap).
local function applyAccentColor()
    if _wireframe ~= nil and _services ~= nil and _services.Theme ~= nil then
        _wireframe.Color3 = _services.Theme:Get("Accent")
    end
end

--- A track contributes a path when it is an enabled CFrame channel the
--- renderer is set to show. The Property check keeps hypothetical future
--- non-CFrame camera channels out of the polyline sampler.
local function trackRelevant(track)
    if track == nil or not track.Enabled or track.Property ~= "CFrame" then
        return false
    end
    if track.Kind == "Camera" then
        return true
    end
    return _showParts and track.Kind == "Part"
end

--- Ordered draw list: camera paths first, then opted-in part paths.
--- Disabled tracks are skipped — the timeline eye hides a track from
--- preview everywhere, and the motion path is preview.
local function collectDrawnTracks()
    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil then
        return {}
    end
    local cameras, parts = {}, {}
    for _, track in ipairs(engine:GetTracks()) do
        if trackRelevant(track) then
            if track.Kind == "Camera" then
                table.insert(cameras, track)
            else
                table.insert(parts, track)
            end
        end
    end
    local ordered = {}
    for _, track in ipairs(cameras) do
        table.insert(ordered, track)
    end
    for _, track in ipairs(parts) do
        table.insert(ordered, track)
    end
    return ordered
end

--- Sample one CFrame track from 0..Engine.Length into world positions.
--- Constant-interpolation spans and stationary holds produce consecutive
--- identical points; those are deduped so AddPath never feeds degenerate
--- zero-length segments into the GPU lines.
local function samplePathPoints(track)
    local engine = _services.Engine
    local length = math.max(engine.Length, Config.MIN_LENGTH)
    local step = SAMPLE_STEP
    if length / step > MAX_SAMPLES then
        -- Performance guard: keep the 0.05 s contract resolution for
        -- normal timelines, but bound the redraw cost for hour-long
        -- cutscenes (Config.MAX_LENGTH allows 1800 s).
        step = length / MAX_SAMPLES
    end

    local points = {}
    local lastPoint = nil
    local t = 0
    while t < length - 1e-6 do
        local value = track:Sample(t)
        if typeof(value) == "CFrame" then
            local position = value.Position
            if lastPoint == nil or (position - lastPoint).Magnitude > POINT_EPSILON then
                table.insert(points, position)
                lastPoint = position
            end
        end
        t += step
    end

    -- The strided loop can land just short of the end; close the path
    -- with the exact terminal sample so the polyline reaches Length.
    local endValue = track:Sample(length)
    if typeof(endValue) == "CFrame" then
        local position = endValue.Position
        if lastPoint == nil or (position - lastPoint).Magnitude > POINT_EPSILON then
            table.insert(points, position)
        end
    end
    return points
end

--- One box per key; camera keys additionally get a look-direction tick
--- so framing intent is readable without enabling the frustum overlay.
local function collectKeyMarkers(track, cache)
    for _, key in ipairs(track:GetKeys()) do
        local value = key.Value
        if typeof(value) == "CFrame" then
            table.insert(cache.Boxes, { CFrame = value, Size = KEY_MARKER_SIZE })
            if track.Kind == "Camera" then
                local from = value.Position
                table.insert(cache.Lines, {
                    From = from,
                    To = from + value.LookVector * LOOK_TICK_LENGTH,
                })
            end
        end
    end
end

--- Short tails behind every Nth sample make travel direction readable
--- even where the path doubles back on itself or crosses over.
local function collectDirectionTicks(points, cache)
    for index = 1, #points do
        if (index - 1) % DIRECTION_TICK_STRIDE == 0 then
            local a = points[index]
            local b = points[index + 1]
            if b ~= nil then
                local tangent = b - a
                if tangent.Magnitude > POINT_EPSILON then
                    table.insert(cache.Lines, {
                        From = a - tangent.Unit * DIRECTION_TICK_LENGTH,
                        To = a,
                    })
                end
            end
        end
    end
end

--- Full resample of every drawn track into the geometry cache.
local function rebuildCache()
    local cache = { Paths = {}, Boxes = {}, Lines = {} }
    for _, track in ipairs(collectDrawnTracks()) do
        local points = samplePathPoints(track)
        if #points >= MIN_POINTS_FOR_PATH then
            table.insert(cache.Paths, points)
        end
        collectKeyMarkers(track, cache)
        collectDirectionTicks(points, cache)
    end
    _cache = cache
    return cache
end

--- Playhead cursor: a slightly larger box at the sampled position of the
--- first drawn track (camera wins over parts). This is what makes the
--- throttled PlayheadChanged repaint meaningful instead of wasteful.
local function drawPlayheadCursor(wireframe)
    local engine = _services.Engine
    for _, track in ipairs(collectDrawnTracks()) do
        local value = track:Sample(engine.Playhead)
        if typeof(value) == "CFrame" then
            wireframe:AddBox(value, PLAYHEAD_MARKER_SIZE)
            break
        end
    end
end

--- Push the cached geometry into the wireframe. pcall: a sibling view
--- module may release all adornments between our ensureWireframe and
--- our draw — one failed frame must warn, not break the caller.
local function drawGeometry(wireframe)
    local ok, err = pcall(function()
        wireframe:Clear() -- [Rule 5] WireframeHandleAdornment world-space API
        for _, points in ipairs(_cache.Paths) do
            wireframe:AddPath(points, false)
        end
        for _, box in ipairs(_cache.Boxes) do
            wireframe:AddBox(box.CFrame, box.Size)
        end
        for _, line in ipairs(_cache.Lines) do
            wireframe:AddLine(line.From, line.To)
        end
        drawPlayheadCursor(wireframe)
    end)
    if not ok then
        logWarn("redraw failed: " .. tostring(err))
    end
end

--- Redraw. fromCache=false resamples every track first (keys, length or
--- track set changed); fromCache=true replays the cached polyline and
--- refreshes only the playhead cursor.
local function redraw(fromCache)
    if _destroyed or not _visible then
        return
    end
    local wireframe = ensureWireframe()
    if wireframe == nil then
        return
    end
    if not fromCache then
        rebuildCache()
    end
    drawGeometry(wireframe)
end

-- ======================================================== trailing pump

--- Shared Heartbeat pump for throttled trailing flushes. Self-disconnects
--- once neither slot is pending, so idle sessions cost zero callbacks
--- (the connection is recreated lazily on the next throttled burst).
local function pumpTrailing()
    local now = os.clock()
    local busy = false

    if _pendingPlayhead then
        if now - _lastPlayheadDraw >= REDRAW_INTERVAL then
            _pendingPlayhead = false
            _lastPlayheadDraw = now
            redraw(true) -- path cache still valid; cursor only
        else
            busy = true
        end
    end
    if _pendingKeys then
        if now - _lastKeysDraw >= REDRAW_INTERVAL then
            _pendingKeys = false
            _lastKeysDraw = now
            redraw(false) -- keys changed: full resample
        else
            busy = true
        end
    end

    if not busy and _pumpConn ~= nil then
        _pumpConn:Disconnect()
        _pumpConn = nil
    end
end

local function ensureTrailingPump()
    if _pumpConn ~= nil or _destroyed then
        return
    end
    _pumpConn = RunService.Heartbeat:Connect(pumpTrailing)
end

-- ======================================================== signal handlers

--- [Rule 5] Throttled to 10 Hz (os.clock): leading-edge gate plus one
--- trailing flush so a fast scrub never freezes the cursor at a stale
--- position after the last event of a drag.
local function onPlayheadChanged(_time)
    if _destroyed or not _visible then
        return
    end
    local now = os.clock()
    if now - _lastPlayheadDraw >= REDRAW_INTERVAL then
        _lastPlayheadDraw = now
        redraw(true)
    else
        _pendingPlayhead = true
        ensureTrailingPump()
    end
end

local function onKeysChanged(track)
    if _destroyed or not _visible or not trackRelevant(track) then
        return
    end
    local now = os.clock()
    if now - _lastKeysDraw >= REDRAW_INTERVAL then
        _lastKeysDraw = now
        redraw(false)
    else
        _pendingKeys = true
        ensureTrailingPump()
    end
end

local function onStateChanged()
    -- Length / fps / snap changes reshape the sampled path.
    if _visible and not _destroyed then
        redraw(false)
    end
end

local function onTrackListChanged(track)
    -- TrackAdded / TrackRemoved only matter when the drawn set changes.
    if _visible and not _destroyed and trackRelevant(track) then
        redraw(false)
    end
end

local function onProjectChanged()
    -- LoadProject / NewProject destroy tracks WITHOUT firing
    -- TrackRemoved, so the project boundary repaints here as well.
    if _visible and not _destroyed then
        redraw(false)
    end
end

-- ============================================================== lifecycle

function MotionPath.Init(pluginRef, services)
    -- [Rule 1] the plugin reference arrives as a parameter; the global
    -- `plugin` is only ever touched inside MainPlugin.server.luau.
    _pluginRef = pluginRef
    _services = services
    _visible = false
    _showParts = false
    _destroyed = false
    _wireframe = nil
    _wireframeWarned = false
    _pumpConn = nil
    _pendingPlayhead = false
    _pendingKeys = false
    _cache = { Paths = {}, Boxes = {}, Lines = {} }
end

function MotionPath.Start()
    ensureWireframe() -- pre-warm; a CoreGui failure warns exactly once

    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil then
        logWarn("Start called before Init or without Engine — no path subscriptions")
        return
    end

    _maid:GiveTask(engine.PlayheadChanged:Connect(onPlayheadChanged))
    _maid:GiveTask(engine.KeysChanged:Connect(onKeysChanged))
    _maid:GiveTask(engine.StateChanged:Connect(onStateChanged))
    _maid:GiveTask(engine.TrackAdded:Connect(onTrackListChanged))
    _maid:GiveTask(engine.TrackRemoved:Connect(onTrackListChanged))
    _maid:GiveTask(engine.ProjectChanged:Connect(onProjectChanged))
    if _services.Theme ~= nil then
        _maid:GiveTask(_services.Theme.ThemeChanged:Connect(applyAccentColor))
    end
end

function MotionPath.Destroy()
    if _destroyed then
        return
    end
    _destroyed = true
    _maid:Clean()
    if _pumpConn ~= nil then
        pcall(function()
            _pumpConn:Disconnect()
        end)
        _pumpConn = nil
    end
    if _wireframe ~= nil then
        -- pcall: Gizmos:CleanupAll may already have destroyed the
        -- adornment on the unload path; a second destroy must not throw.
        pcall(function()
            _wireframe:Destroy()
        end)
        _wireframe = nil
    end
    _cache = { Paths = {}, Boxes = {}, Lines = {} }
end

-- ============================================================= public API

--- Show or hide the overlay. Hide keeps the wireframe instance alive
--- ([Rule 5]: toggling must not churn CoreGui artifacts).
function MotionPath:SetVisible(visible)
    visible = visible == true
    if _destroyed or visible == _visible then
        return
    end
    _visible = visible
    if visible then
        local wireframe = ensureWireframe()
        if wireframe ~= nil then
            wireframe.Visible = true
        end
        self:Update()
    else
        if _wireframe ~= nil then
            _wireframe.Visible = false
        end
    end
end

function MotionPath:IsVisible()
    if _destroyed then
        return false
    end
    return _visible and _wireframe ~= nil and _wireframe.Parent ~= nil
end

--- Include Part CFrame tracks in the overlay (Toolbar / CameraPanel opt-in).
function MotionPath:SetShowParts(showParts)
    showParts = showParts == true
    if _destroyed or showParts == _showParts then
        return
    end
    _showParts = showParts
    if _visible then
        self:Update() -- the drawn track set changed: full resample
    end
end

--- Clear + rebuild from the live Engine state (contract entry point;
--- also used internally by every structural change path).
function MotionPath:Update()
    if _destroyed or not _visible then
        return
    end
    _lastPlayheadDraw = os.clock()
    _lastKeysDraw = _lastPlayheadDraw
    redraw(false)
end

return MotionPath
