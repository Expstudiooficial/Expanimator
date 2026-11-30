--[[
    ExpAnimator Studio — GraphEditorUI
    ------------------------------------------------------------------
    The curve editor: a bottom dock panel that plots every drawable
    channel (CFrame position + euler degrees, Number, Color RGB) of the
    tracks that own selected keys. Owns the shared channels chip bar,
    sampled curve polylines, key dots with vertical value drags and
    horizontal time drags, tangent handles (BezierIn/Out), marquee
    box-select, click-to-add-key, cursor-anchored wheel zoom and
    middle-mouse pan.

    Section 1 rules enforced here:
      Rule 1 — the plugin reference is only ever received via Init;
               the `plugin` global is never touched.
      Rule 2 — ALL surface input flows through the widget input hub
               (Widget:BindInput) or widget-surface GuiObject events;
               UserInputService is never referenced on this panel.
      Rule 6 — every mutation goes through Engine undo-aware ops, or
               one coalesced Engine.Undo push per drag session.
    License: MIT (see repository root)
]]

local Config = require(script.Parent.Parent.Core.Config)
local Icons = require(script.Parent.Parent.Core.Icons)
local Maid = require(script.Parent.Parent.Core.Maid)
local Util = require(script.Parent.Parent.Core.Util)

local Graph = {}
Graph.Name = "Graph"

-- ------------------------------------------------------------------ state

local _pluginRef = nil -- [Rule 1] arrives via Init; the global is never read
local _services = nil
local _maid = nil

-- UI references
local _root = nil
local _canvas = nil
local _plot = nil -- world-coordinate container that pans via its Position
local _gridLayer = nil
local _curveLayer = nil
local _keyLayer = nil
local _playhead = nil
local _marquee = nil
local _hintLabel = nil
local _chipScroll = nil
local _statusLabel = nil

-- time-axis view (the y axis auto-fits, so it needs no view state)
local _view = { Time0 = 0, PxPerSec = Config.DEFAULT_PX_PER_SEC }

-- channel state (module-level persisted chip set per spec)
local _active = {} -- ["<trackId>|<channelId>"] -> boolean (nil = default ON)
local _curTracks = {} -- tracks derived from the current key selection
local _curChannels = {} -- [trackId] -> { active channel descriptors }
local _ranges = {} -- [group] -> { Min =, Max = } shared auto-fit ranges
local _chipsSig = ""

-- transient gesture state
local _drag = nil -- key-dot drag {Track, Key, Channel, StartY, StartValue, StartRawValue, LastX}
local _tangentDrag = nil -- tangent-handle drag {Track, Key, Which}
local _pan = nil -- middle-mouse pan {StartPos, Start0}
local _marqueeDrag = nil -- {StartX, StartY, StartInput}
local _pressConsumed = false
local _openPopup = nil

-- repaint scheduling
local _visible = false -- bottom panel starts hidden per spec
local _pendingRepaint = false
local _lastPlayheadPaint = 0
local _playheadPending = false
local _lastWheelAt = 0
local _lastGridPaint = 0

-- ================================================================ constants

local SAMPLES = 120 -- curve samples per channel across 0..Length (spec: ~120)
local TANGENT_PX = 80 -- pixels per tangent unit (spec)
local KEY_DOT = 7 -- key dot square size in px (spec)
local HANDLE_DOT = 9 -- tangent handle size in px
local CLICK_CHANNEL_PX = 14 -- click tolerance when picking the nearest curve
local PLOT_PAD_TOP = 16
local PLOT_PAD_BOTTOM = 14
local CHIP_HEIGHT = 18

local TICK_STEPS = { 1 / 30, 0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300 }

-- Strings not yet present in the locale table fall back to English here so a
-- missing translation can never render a raw key. Every label still flows
-- through services.L.Get (its fallback chain contract is honored first).
local FALLBACK_EN = {
    GraphHintNoSelection = "Select keys on a track to edit its curves.",
    GraphHintNotDrawable = "Audio / Event tracks have no drawable curves.",
    GraphTangentAuto = "Auto Tangents",
    GraphTangentCustom = "Custom (Bezier)",
}

local function tr(key, ...)
    local value = key
    if _services ~= nil and _services.L ~= nil then
        value = _services.L.Get(key, ...)
    end
    if value == key and FALLBACK_EN[key] ~= nil then
        if select("#", ...) > 0 then
            local ok, formatted = pcall(string.format, FALLBACK_EN[key], ...)
            return ok and formatted or FALLBACK_EN[key]
        end
        return FALLBACK_EN[key]
    end
    return value
end

-- ============================================================= ui helpers

local function isCFrameKind(kind)
    return kind == "Motor" or kind == "Bone" or kind == "Part" or kind == "Camera"
end

local function overCanvas(input)
    if _canvas == nil then
        return false
    end
    local p = input.Position
    local a = _canvas.AbsolutePosition
    local s = _canvas.AbsoluteSize
    return p.X >= a.X and p.X <= a.X + s.X
        and p.Y >= a.Y and p.Y <= a.Y + s.Y
end

local function closePopup()
    local popup = _openPopup
    _openPopup = nil
    if popup ~= nil and popup.Parent ~= nil then
        pcall(function()
            popup:Destroy()
        end)
    end
end

--- Transient popup anchored at an input position (UiLib.Popup contract).
--- pcall-guarded: a popup failure must never break the input handler.
local function popupAt(input, items)
    local widget = _services ~= nil and _services.Widget or nil
    if widget == nil or widget.Root == nil or widget.Root.Parent == nil then
        return
    end
    closePopup()
    local ok, popup = pcall(function()
        local anchor = Instance.new("Frame")
        anchor.BackgroundTransparency = 1
        anchor.Size = UDim2.fromOffset(2, 2)
        anchor.Position = UDim2.fromOffset(
            input.Position.X - widget.Root.AbsolutePosition.X,
            input.Position.Y - widget.Root.AbsolutePosition.Y
        )
        anchor.Parent = widget.Root
        local menu = _services.UiLib.Popup(widget.Root, anchor, items)
        task.delay(0.1, function()
            if anchor.Parent ~= nil then
                anchor:Destroy()
            end
        end)
        return menu
    end)
    if ok and popup ~= nil then
        _openPopup = popup
        if popup.Destroying ~= nil then
            popup.Destroying:Connect(function()
                if _openPopup == popup then
                    _openPopup = nil
                end
            end)
        end
    end
end

--- Rotated-frame line segment used for curve segments and tangent sticks.
local function drawLine(parent, x0, y0, x1, y1, token, thickness, transparency, zindex)
    local dx = x1 - x0
    local dy = y1 - y0
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.75 or parent == nil then
        return
    end
    _services.UiLib.Frame({
        Size = UDim2.fromOffset(len, thickness or 1),
        Position = UDim2.fromOffset((x0 + x1) * 0.5, (y0 + y1) * 0.5),
        AnchorPoint = Vector2.new(0.5, 0.5),
        Rotation = math.deg(math.atan2(dy, dx)),
        BackgroundColor3 = token,
        BackgroundTransparency = transparency or 0,
        BorderSizePixel = 0,
        ZIndex = zindex or 3,
        Parent = parent,
    })
end

--- Plot primitives: small centered square/circle and a 1px vertical line.
local function plotDot(parent, x, y, size, token, zindex, name, corner, transparency)
    return _services.UiLib.Frame({
        Name = name or "Pt", Size = UDim2.fromOffset(size, size),
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(x, y),
        BackgroundColor3 = token, BackgroundTransparency = transparency or 0,
        CornerRadius = corner or 0, BorderSizePixel = 0, ZIndex = zindex or 3, Parent = parent,
    })
end

local function plotVLine(parent, x, token, transparency)
    return _services.UiLib.Frame({
        Size = UDim2.new(0, 1, 1, 0), Position = UDim2.fromOffset(x, 0),
        BackgroundColor3 = token, BackgroundTransparency = transparency,
        BorderSizePixel = 0, ZIndex = 1, Parent = parent,
    })
end

-- =============================================================== channels

--- Drawable channel descriptors for one track. Shape is private to this
--- module: { Id =, Label =, Unit = "pos"|"rot"|"num"|"col", Axis = 1..3,
--- Group = } where Group names the shared auto-fit range bucket.
local function channelsForTrack(track)
    local list = {}
    if isCFrameKind(track.Kind) then
        -- CFrame tracks -> position channels + euler-degrees channels
        table.insert(list, { Id = "pos:X", Label = "X", Unit = "pos", Axis = 1, Group = "pos" })
        table.insert(list, { Id = "pos:Y", Label = "Y", Unit = "pos", Axis = 2, Group = "pos" })
        table.insert(list, { Id = "pos:Z", Label = "Z", Unit = "pos", Axis = 3, Group = "pos" })
        table.insert(list, { Id = "rot:RX", Label = "RX", Unit = "rot", Axis = 1, Group = "rot" })
        table.insert(list, { Id = "rot:RY", Label = "RY", Unit = "rot", Axis = 2, Group = "rot" })
        table.insert(list, { Id = "rot:RZ", Label = "RZ", Unit = "rot", Axis = 3, Group = "rot" })
    elseif track.Kind == "Number" then
        local label = (track.Property ~= nil and track.Property ~= "") and track.Property or track.Name
        table.insert(list, { Id = "num", Label = label, Unit = "num", Axis = 1, Group = "num:" .. track.Id })
    elseif track.Kind == "Color" then
        table.insert(list, { Id = "col:R", Label = "R", Unit = "col", Axis = 1, Group = "col" })
        table.insert(list, { Id = "col:G", Label = "G", Unit = "col", Axis = 2, Group = "col" })
        table.insert(list, { Id = "col:B", Label = "B", Unit = "col", Axis = 3, Group = "col" })
    elseif track.Kind == "Environment" then
        -- Environment tracks may animate number OR color properties; sniff the
        -- first typed key value to decide which channel set applies.
        local vtype = nil
        for _, key in ipairs(track:GetKeys()) do
            local tv = typeof(key.Value)
            if tv == "number" or tv == "Color3" then
                vtype = tv
                break
            end
        end
        if vtype == "number" then
            local label = (track.Property ~= nil and track.Property ~= "") and track.Property or track.Name
            table.insert(list, { Id = "num", Label = label, Unit = "num", Axis = 1,
                Group = "num:" .. track.Id })
        elseif vtype == "Color3" then
            table.insert(list, { Id = "col:R", Label = "R", Unit = "col", Axis = 1, Group = "col" })
            table.insert(list, { Id = "col:G", Label = "G", Unit = "col", Axis = 2, Group = "col" })
            table.insert(list, { Id = "col:B", Label = "B", Unit = "col", Axis = 3, Group = "col" })
        end
    end
    -- Audio / Event tracks (and anything untyped) -> not drawable: the
    -- channels bar shows the hint label instead of chips for those.
    return list
end

--- key.Value -> scalar on a channel; nil when the value type mismatches.
local function channelScalar(channel, value)
    local tv = typeof(value)
    if channel.Unit == "pos" and tv == "CFrame" then
        local p = value.Position
        return (select(channel.Axis, p.X, p.Y, p.Z))
    elseif channel.Unit == "rot" and tv == "CFrame" then
        local ok, rx, ry, rz = pcall(value.ToEulerAnglesYXZ, value)
        if not ok then
            return nil
        end
        return math.deg((select(channel.Axis, rx, ry, rz)))
    elseif channel.Unit == "num" and tv == "number" then
        return value
    elseif channel.Unit == "col" and tv == "Color3" then
        return (select(channel.Axis, value.R, value.G, value.B))
    end
    return nil
end

--- Rebuild a full key value with ONE channel component replaced. Position:
--- translation swap keeps rotation; Rotation: euler degrees are re-packed
--- via CFrame.fromEulerAnglesYXZ (matching Util.TableToCFrame).
local function reconstructValue(channel, value, scalar)
    local tv = typeof(value)
    if channel.Unit == "pos" and tv == "CFrame" then
        local p = value.Position
        local x = channel.Axis == 1 and scalar or p.X
        local y = channel.Axis == 2 and scalar or p.Y
        local z = channel.Axis == 3 and scalar or p.Z
        return CFrame.new(x, y, z) * value.Rotation
    elseif channel.Unit == "rot" and tv == "CFrame" then
        local ok, rx, ry, rz = pcall(value.ToEulerAnglesYXZ, value)
        if not ok then
            return nil
        end
        local d1 = channel.Axis == 1 and scalar or math.deg(rx)
        local d2 = channel.Axis == 2 and scalar or math.deg(ry)
        local d3 = channel.Axis == 3 and scalar or math.deg(rz)
        return CFrame.fromEulerAnglesYXZ(math.rad(d1), math.rad(d2), math.rad(d3)) + value.Position
    elseif channel.Unit == "num" and tv == "number" then
        return scalar
    elseif channel.Unit == "col" and tv == "Color3" then
        local s = Util.Clamp(scalar, 0, 1)
        local r = channel.Axis == 1 and s or value.R
        local g = channel.Axis == 2 and s or value.G
        local b = channel.Axis == 3 and s or value.B
        return Color3.new(r, g, b)
    end
    return nil
end

--- The drawable universe = unique tracks that own selected keys.
local function computeSelectionTracks()
    local tracks = {}
    local seen = {}
    for _, item in ipairs(_services.Engine:GetSelectedKeys()) do
        local track = item.Track
        if track ~= nil and not seen[track.Id] then
            seen[track.Id] = true
            table.insert(tracks, track)
        end
    end
    return tracks
end

-- ============================================================== transforms

--- World x (inside the panning plot layer) for a time value.
function Graph._timeToX(t)
    return t * _view.PxPerSec
end

--- Screen x (canvas-local) for a time value.
function Graph._timeToScreenX(t)
    return Graph._timeToX(t) - _view.Time0 * _view.PxPerSec
end

function Graph._xToTime(screenX)
    return _view.Time0 + screenX / math.max(1, _view.PxPerSec)
end

--- Keep the visible window inside [0, Length] (no overscroll dead zones).
function Graph._clampTime0(t0)
    local span = 0
    if _canvas ~= nil then
        span = _canvas.AbsoluteSize.X / math.max(1, _view.PxPerSec)
    end
    return math.clamp(t0, 0, math.max(0, _services.Engine.Length - span))
end

--- Move the world-coordinate plot layer to match the view window.
function Graph._applyPan()
    if _plot ~= nil then
        _plot.Position = UDim2.fromOffset(-_view.Time0 * _view.PxPerSec, 0)
    end
end

--- Map a channel scalar to a canvas y through its shared auto-fit range.
local function valueToY(channel, v)
    local range = _ranges[channel.Group]
    if range == nil or _canvas == nil then
        return nil
    end
    local span = range.Max - range.Min
    if span <= 1e-9 then
        span = 1
    end
    local h = _canvas.AbsoluteSize.Y - PLOT_PAD_TOP - PLOT_PAD_BOTTOM
    return PLOT_PAD_TOP + (1 - (v - range.Min) / span) * h
end

-- ============================================================ undo (Rule 6)

--- Value drag edit: set the reconstructed value now and push ONE coalesced
--- command per drag session (Tag "graph-drag-"..key.Id + CoalesceWindow —
--- the TimelineEngine push pattern; skipped while an undo replay runs).
function Graph._pushValueDragUndo(key, startValue, newValue)
    local engine = _services.Engine
    if engine.Undo.Busy then
        return
    end
    engine.Undo:Push({
        Name = "Edit Key Value (Graph)",
        Tag = "graph-drag-" .. key.Id,
        CoalesceWindow = Config.DRAG_COALESCE_WINDOW,
        Undo = function()
            key:SetValue(startValue)
        end,
        Redo = function()
            key:SetValue(newValue)
        end,
    })
end

--- Vertical dot drag applies one reconstructed value + coalesced undo push.
function Graph._applyValueDrag(key, channel, scalar)
    local value = reconstructValue(channel, key.Value, scalar)
    if value == nil then
        return
    end
    local startValue = key.Value
    if _drag ~= nil and _drag.Key == key then
        startValue = _drag.StartRawValue
    end
    key:SetValue(value)
    Graph._pushValueDragUndo(key, startValue, value)
end

-- ================================================================= repaint

local function pickTickStep()
    for _, step in ipairs(TICK_STEPS) do
        if step * _view.PxPerSec >= 80 then
            return step
        end
    end
    return TICK_STEPS[#TICK_STEPS]
end

--- Grid only repaints on window changes (pan is throttled separately) so a
--- pan gesture slides curves/dots for free and only regenerates the ticks.
function Graph._repaintGrid()
    if _gridLayer == nil or _canvas == nil or not _visible then
        return
    end
    for _, child in ipairs(_gridLayer:GetChildren()) do
        child:Destroy()
    end
    local UiLib = _services.UiLib
    local length = _services.Engine.Length
    local step = pickTickStep()
    local span = _canvas.AbsoluteSize.X / math.max(1, _view.PxPerSec)
    local t0 = math.max(0, _view.Time0 - span)
    local t1 = math.min(length + span, _view.Time0 + span * 2)
    local t = math.floor(t0 / step) * step

    while t <= t1 + 1e-6 do
        local x = Graph._timeToX(t)
        local isMajor = math.abs(t / step - math.floor(t / step)) < 1e-6
        plotVLine(_gridLayer, x, isMajor and "GridStrong" or "Grid", isMajor and 0.55 or 0.85)
        if isMajor and t <= length + 1e-6 then
            UiLib.Label(Util.FormatTime(t), {
                Size = UDim2.fromOffset(64, 12), Position = UDim2.fromOffset(x + 3, 1),
                TextSize = 9, TextColor3 = "SubText", TextXAlignment = Enum.TextXAlignment.Left,
                ZIndex = 2, Parent = _gridLayer,
            })
        end
        t += step
        if step <= 0 then
            break
        end
    end

    -- horizontal reference thirds (pure visual: several shared ranges may be
    -- visible at once, so per-range value labels would collide)
    for _, frac in ipairs({ 1 / 3, 2 / 3 }) do
        UiLib.Frame({
            Size = UDim2.new(1, 0, 0, 1), Position = UDim2.new(0, 0, frac, 0),
            BackgroundColor3 = "Grid", BackgroundTransparency = 0.88,
            BorderSizePixel = 0, ZIndex = 1, Parent = _gridLayer,
        })
    end
end

local function computeActiveChannels()
    _curTracks = computeSelectionTracks()
    local channels = {}
    for _, track in ipairs(_curTracks) do
        local chs = {}
        for _, ch in ipairs(channelsForTrack(track)) do
            if _active[track.Id .. "|" .. ch.Id] ~= false then
                table.insert(chs, ch)
            end
        end
        if #chs > 0 then
            channels[track.Id] = chs
        end
    end
    _curChannels = channels
end

local function computeChipsSignature()
    local parts = {}
    for _, track in ipairs(_curTracks) do
        local sig = track.Id
        for _, ch in ipairs(channelsForTrack(track)) do
            sig = sig .. ";" .. ch.Id .. "=" .. tostring(_active[track.Id .. "|" .. ch.Id] ~= false)
        end
        table.insert(parts, sig)
    end
    return table.concat(parts, "|")
end

--- ONE shared y-range per unit group (spec): position XYZ share "pos",
--- euler RX/RY/RZ share "rot", color RGB share "col", each Number track owns
--- "num:<trackId>". Keys define the range; 10% padding on both sides.
local function computeRanges()
    local engine = _services.Engine
    local raw = {}
    for trackId, chs in pairs(_curChannels) do
        local track = engine:TrackById(trackId)
        if track ~= nil then
            for _, ch in ipairs(chs) do
                local r = raw[ch.Group]
                if r == nil then
                    r = { Min = math.huge, Max = -math.huge }
                    raw[ch.Group] = r
                end
                for _, key in ipairs(track:GetKeys()) do
                    local v = channelScalar(ch, key.Value)
                    if v ~= nil then
                        if v < r.Min then
                            r.Min = v
                        end
                        if v > r.Max then
                            r.Max = v
                        end
                    end
                end
            end
        end
    end

    local ranges = {}
    for group, r in pairs(raw) do
        if r.Min <= r.Max then
            local span = r.Max - r.Min
            if span <= 1e-9 then
                local grow = 0.5
                if string.sub(group, 1, 3) == "rot" then
                    grow = 1
                elseif string.sub(group, 1, 3) == "col" then
                    grow = 0.05
                end
                r.Min -= grow
                r.Max += grow
                span = r.Max - r.Min
            end
            local pad = span * 0.1
            ranges[group] = { Min = r.Min - pad, Max = r.Max + pad }
        end
    end
    _ranges = ranges
end

--- Polylines: ~120 sampled points per channel drawn as thin 2x2 frames
--- (ZIndex 3, token GraphCurve) joined by 1px segments. One Sample() call
--- per time step feeds every channel of the track (cheap shared pass).
local function drawCurves()
    local engine = _services.Engine
    local length = math.max(engine.Length, 1e-3)
    for trackId, chs in pairs(_curChannels) do
        local track = engine:TrackById(trackId)
        if track ~= nil and track:KeyCount() > 0 then
            local transparency = track.Enabled and 0 or 0.45
            local prev = {}
            for i = 0, SAMPLES do
                local t = (i / SAMPLES) * length
                local ok, value = pcall(track.Sample, track, t)
                if ok and value ~= nil then
                    for _, ch in ipairs(chs) do
                        local v = channelScalar(ch, value)
                        local y = v ~= nil and valueToY(ch, v) or nil
                        if y ~= nil then
                            local x = Graph._timeToX(t)
                            local p0 = prev[ch.Id]
                            if p0 ~= nil then
                                drawLine(_curveLayer, p0.x, p0.y, x, y, "GraphCurve", 1,
                                    math.min(0.85, transparency + 0.25), 3)
                            end
                            plotDot(_curveLayer, x, y, 2, "GraphCurve", 3, "CurvePt", 0, transparency)
                            prev[ch.Id] = { x = x, y = y }
                        end
                    end
                else
                    prev = {}
                end
            end
        end
    end
end

--- 7x7 key dots on every active channel; clicking selects (ctrl = additive),
--- dragging edits (vertical = value, horizontal = time via Engine ops).
local function drawKeyDots()
    local engine = _services.Engine
    for trackId, chs in pairs(_curChannels) do
        local track = engine:TrackById(trackId)
        if track ~= nil then
            for _, key in ipairs(track:GetKeys()) do
                local x = Graph._timeToX(key.Time)
                local selected = engine:IsSelected(track.Id, key.Id)
                for _, ch in ipairs(chs) do
                    local v = channelScalar(ch, key.Value)
                    local y = v ~= nil and valueToY(ch, v) or nil
                    if y ~= nil then
                        local dot = plotDot(_keyLayer, x, y, KEY_DOT,
                            selected and "KeyframeSelected" or "Keyframe", 5, "KeyDot", 3)
                        Graph._bindDot(dot, track, key, ch)
                    end
                end
            end
        end
    end
end

--- Tangent handles for a SINGLE selected key on an eased/bezier track.
--- Handle offsets follow the spec: key point + (-BezierIn.X*80, -BezierIn.Y*80)
--- and key point + (BezierOut.X*80, -BezierOut.Y*80); they ride the first
--- active channel of the key's track (tangents shape the ease alpha shared
--- by all channels of that key pair).
local function drawTangentHandles()
    local engine = _services.Engine
    local selected = engine:GetSelectedKeys()
    if #selected ~= 1 then
        return
    end
    local track = selected[1].Track
    local key = selected[1].Key
    if key.Interpolation ~= "Easing" and key.Interpolation ~= "Bezier" then
        return -- Linear / Constant keys have no tangent geometry
    end
    local chs = _curChannels[track.Id]
    if chs == nil or #chs == 0 then
        return
    end
    local ch = chs[1]
    local v = channelScalar(ch, key.Value)
    if v == nil then
        return
    end
    local x = Graph._timeToX(key.Time)
    local y = valueToY(ch, v)
    if y == nil then
        return
    end

    local inOff = Vector2.new(-key.BezierIn.X * TANGENT_PX, -key.BezierIn.Y * TANGENT_PX)
    local outOff = Vector2.new(key.BezierOut.X * TANGENT_PX, -key.BezierOut.Y * TANGENT_PX)
    drawLine(_keyLayer, x, y, x + inOff.X, y + inOff.Y, "GraphTangent", 1, 0.35, 6)
    drawLine(_keyLayer, x, y, x + outOff.X, y + outOff.Y, "GraphTangent", 1, 0.35, 6)
    Graph._bindHandle(
        plotDot(_keyLayer, x + inOff.X, y + inOff.Y, HANDLE_DOT, "GraphTangent", 6, "TangentIn", 4),
        track, key, "In")
    Graph._bindHandle(
        plotDot(_keyLayer, x + outOff.X, y + outOff.Y, HANDLE_DOT, "GraphTangent", 6, "TangentOut", 4),
        track, key, "Out")
end

function Graph._repaintInner()
    local engine = _services.Engine

    computeActiveChannels()
    local sig = computeChipsSignature()
    if sig ~= _chipsSig then
        _chipsSig = sig
        Graph._rebuildChips()
    end
    computeRanges()

    for _, layer in ipairs({ _gridLayer, _curveLayer, _keyLayer }) do
        for _, child in ipairs(layer:GetChildren()) do
            child:Destroy()
        end
    end

    Graph._repaintGrid()
    drawCurves()
    drawKeyDots()
    drawTangentHandles()

    -- status + empty-state hint
    local count = #engine.Selected
    if count > 0 then
        _statusLabel.Text = _services.L.Get("MultiKeys", count)
    else
        _statusLabel.Text = tr("GraphHintNoSelection")
    end
    if next(_curChannels) == nil then
        _hintLabel.Text = (#_curTracks > 0) and tr("GraphHintNotDrawable") or tr("GraphHintNoSelection")
        _hintLabel.Visible = true
    else
        _hintLabel.Visible = false
    end

    Graph._applyPan()
    Graph._paintPlayhead()
end

function Graph._repaint()
    if _services == nil or _canvas == nil or not _visible then
        return -- hidden panels repaint on SetVisible(true)
    end
    local ok, err = pcall(Graph._repaintInner)
    if not ok then
        warn("[ExpAnimator Studio] Graph repaint failed: " .. tostring(err))
    end
end

--- Coalesced repaint: engine signals may fire several times per frame and
--- drag handlers run at mouse rate; the task.defer guard collapses them
--- into one rebuild and can never recurse into itself (redraw budget rule).
function Graph._requestRepaint()
    if _pendingRepaint then
        return
    end
    _pendingRepaint = true
    task.defer(function()
        _pendingRepaint = false
        Graph._repaint()
    end)
end

function Graph._paintPlayhead()
    if _playhead == nil or _canvas == nil or _services == nil then
        return
    end
    local x = Graph._timeToX(_services.Engine.Playhead)
    _playhead.Position = UDim2.fromOffset(x, 0)
    local screenX = Graph._timeToScreenX(_services.Engine.Playhead)
    _playhead.Visible = _visible and screenX >= -4 and screenX <= _canvas.AbsoluteSize.X + 4
end

--- Playback-rate playhead updates are throttled to ~30 Hz (os.clock budget).
function Graph._onPlayheadChanged()
    local now = os.clock()
    if now - _lastPlayheadPaint < 1 / 30 then
        if not _playheadPending then
            _playheadPending = true
            task.delay(1 / 30, function()
                _playheadPending = false
                Graph._paintPlayhead()
            end)
        end
        return
    end
    _lastPlayheadPaint = now
    Graph._paintPlayhead()
end

-- ============================================================= channels bar

function Graph._rebuildChips()
    if _chipScroll == nil or _services == nil then
        return
    end
    for _, child in ipairs(_chipScroll:GetChildren()) do
        if not child:IsA("UIListLayout") then
            child:Destroy()
        end
    end

    local UiLib = _services.UiLib
    local notDrawable = {}
    local order = 0

    for _, track in ipairs(_curTracks) do
        local chs = channelsForTrack(track)
        if #chs == 0 then
            table.insert(notDrawable, track.RigTarget or track.Name)
        else
            order += 1
            local displayName = track.RigTarget or track.Name
            local prefixWidth = math.clamp(10 + #displayName * 6, 44, 150)
            UiLib.Label(displayName, {
                Size = UDim2.fromOffset(prefixWidth, CHIP_HEIGHT),
                TextSize = 11, TextColor3 = "SubText",
                TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
                LayoutOrder = order, Parent = _chipScroll,
            })
            for _, ch in ipairs(chs) do
                order += 1
                local chipKey = track.Id .. "|" .. ch.Id
                local active = _active[chipKey] ~= false
                local chipWidth = math.clamp(10 + #ch.Label * 7, 24, 96)
                UiLib.Button(ch.Label, {
                    Size = UDim2.fromOffset(chipWidth, CHIP_HEIGHT),
                    TextSize = 11,
                    BackgroundColor3 = active and "Accent" or "ThirdBackground",
                    TextColor3 = active and "AccentText" or "SubText",
                    CornerRadius = 3, BorderSizePixel = 0,
                    LayoutOrder = order, Parent = _chipScroll,
                    OnClick = function()
                        Graph._toggleChannel(chipKey)
                    end,
                })
            end
        end
    end

    if #notDrawable > 0 then
        order += 1
        UiLib.Label(table.concat(notDrawable, ", ") .. " — " .. tr("GraphHintNotDrawable"), {
            Size = UDim2.fromOffset(340, CHIP_HEIGHT),
            TextSize = 11, TextColor3 = "SubText",
            TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
            LayoutOrder = order, Parent = _chipScroll,
        })
    end
end

function Graph._toggleChannel(chipKey)
    -- nil counts as ON (default), so the first flip stores an explicit state
    _active[chipKey] = not (_active[chipKey] ~= false)
    Graph._requestRepaint() -- the signature change rebuilds the chips
end

-- ================================================================== input
-- [Rule 2] every gesture claims through the widget input hub exactly like
-- TimelineUI (BindInput transient handlers); the wheel ALSO listens on the
-- canvas GuiObject because a sibling panel registered earlier may claim hub
-- wheel events globally (dispatch order = registration order) — still pure
-- widget-surface events, UserInputService is never touched here.

--- Drop every transient gesture. Recovery for presses whose release landed
--- outside the widget window (no InputEnded is delivered there) or for a
--- dock closed mid-drag; drag undo is already coalesced/pushed per move.
local function resetGestures()
    _drag = nil
    _tangentDrag = nil
    _pan = nil
    _marqueeDrag = nil
    _pressConsumed = false
    closePopup()
    if _marquee ~= nil then
        _marquee.Visible = false
    end
end

function Graph._beginMarquee(input)
    local x = input.Position.X - _canvas.AbsolutePosition.X
    local y = input.Position.Y - _canvas.AbsolutePosition.Y
    _marqueeDrag = {
        StartX = x,
        StartY = y,
        StartInput = { X = input.Position.X, Y = input.Position.Y },
    }
    _marquee.Visible = true
    _marquee.Position = UDim2.fromOffset(x, y)
    _marquee.Size = UDim2.fromOffset(0, 0)
end

function Graph._finishMarquee()
    _marquee.Visible = false
    if _marqueeDrag == nil then
        return
    end
    local startInput = _marqueeDrag.StartInput
    local x0 = math.min(_marqueeDrag.StartX, _marquee.Position.X.Offset)
    local y0 = math.min(_marqueeDrag.StartY, _marquee.Position.Y.Offset)
    local width = _marquee.Size.X.Offset
    local height = _marquee.Size.Y.Offset
    local x1 = x0 + width
    local y1 = y0 + height
    _marqueeDrag = nil

    if width < 4 and height < 4 then
        Graph._handleCanvasClick(startInput) -- a click, not a drag
        return
    end

    -- Box-select: a key is picked when ANY active channel dot falls in the
    -- rect (TimelineUI pattern: additive into Engine.Selected, one Fire).
    local engine = _services.Engine
    local panX = _view.Time0 * _view.PxPerSec
    local added = false
    for trackId, chs in pairs(_curChannels) do
        local track = engine:TrackById(trackId)
        if track ~= nil then
            for _, key in ipairs(track:GetKeys()) do
                local sx = Graph._timeToX(key.Time) - panX
                if sx >= x0 - 3 and sx <= x1 + 3 then
                    for _, ch in ipairs(chs) do
                        local v = channelScalar(ch, key.Value)
                        local sy = v ~= nil and valueToY(ch, v) or nil
                        if sy ~= nil and sy >= y0 - 3 and sy <= y1 + 3 then
                            if not engine:IsSelected(track.Id, key.Id) then
                                table.insert(engine.Selected, { TrackId = track.Id, KeyId = key.Id })
                                added = true
                            end
                            break
                        end
                    end
                end
            end
        end
    end
    if added then
        engine.SelectionChanged:Fire()
    end
end

--- Click on empty curve area: add a key on the nearest active channel curve
--- (within CLICK_CHANNEL_PX) at that time; the key freezes the current
--- sampled state of the track (clicked channel affirmed via reconstruct).
function Graph._handleCanvasClick(input)
    local engine = _services.Engine
    local mx = input.X - _canvas.AbsolutePosition.X
    local my = input.Y - _canvas.AbsolutePosition.Y
    local t = math.clamp(Graph._xToTime(mx), 0, engine.Length)

    local bestChannel = nil
    local bestTrack = nil
    local bestValue = nil
    local bestDist = CLICK_CHANNEL_PX

    for trackId, chs in pairs(_curChannels) do
        local track = engine:TrackById(trackId)
        if track ~= nil then
            local ok, value = pcall(track.Sample, track, t)
            if ok and value ~= nil then
                for _, ch in ipairs(chs) do
                    local v = channelScalar(ch, value)
                    if v ~= nil then
                        local y = valueToY(ch, v)
                        if y ~= nil then
                            local dist = math.abs(y - my)
                            if dist < bestDist then
                                bestDist = dist
                                bestChannel = ch
                                bestTrack = track
                                bestValue = value
                            end
                        end
                    end
                end
            end
        end
    end

    if bestTrack ~= nil then
        local value = bestValue
        local scalar = channelScalar(bestChannel, bestValue)
        if scalar ~= nil then
            local rebuilt = reconstructValue(bestChannel, bestValue, scalar)
            if rebuilt ~= nil then
                value = rebuilt
            end
        end
        local key = engine:AddKeyWithUndo(bestTrack, t, value)
        if key ~= nil then
            engine:SelectKey(bestTrack.Id, key.Id, false)
        end
    else
        engine:ClearSelection()
    end
end

function Graph._wheelZoom(input, direction)
    if not overCanvas(input) then
        return
    end
    local now = os.clock()
    if now - _lastWheelAt < 0.05 then
        return -- hub + direct canvas event both fire for one notch: dedupe
    end
    _lastWheelAt = now

    local mx = input.Position.X - _canvas.AbsolutePosition.X
    local anchorTime = Graph._xToTime(mx)
    local factor = direction > 0 and Config.ZOOM_STEP or 1 / Config.ZOOM_STEP
    local newPx = math.clamp(_view.PxPerSec * factor, Config.MIN_PX_PER_SEC, Config.MAX_PX_PER_SEC)
    if newPx == _view.PxPerSec then
        return
    end
    -- cursor-anchored zoom: the time under the cursor stays under the cursor
    _view.PxPerSec = newPx
    _view.Time0 = Graph._clampTime0(anchorTime - mx / newPx)
    Graph._repaint()
end

function Graph._bindDot(dot, track, key, channel)
    dot.InputBegan:Connect(function(input)
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 then
            _pressConsumed = true
            local engine = _services.Engine
            local ctrl = input:IsModifierKeyDown(Enum.ModifierKey.Ctrl)
            engine:SelectKey(track.Id, key.Id, ctrl)
            _drag = {
                Track = track,
                Key = key,
                Channel = channel,
                StartY = input.Position.Y,
                StartValue = channelScalar(channel, key.Value),
                StartRawValue = key.Value,
                LastX = input.Position.X,
            }
        elseif t == Enum.UserInputType.MouseButton2 then
            -- select only; the hub's deferred path opens the tangent menu so
            -- exactly one popup exists per right-click regardless of which
            -- GuiObject connection ran first
            _pressConsumed = true
            if not _services.Engine:IsSelected(track.Id, key.Id) then
                _services.Engine:SelectKey(track.Id, key.Id, input:IsModifierKeyDown(Enum.ModifierKey.Ctrl))
            end
        end
    end)
end

function Graph._bindHandle(handle, track, key, which)
    handle.InputBegan:Connect(function(input)
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 then
            _pressConsumed = true
            local engine = _services.Engine
            -- first drag from a non-bezier key converts it to Bezier (spec)
            if key.Interpolation ~= "Bezier" then
                engine:SetKeyInterpolationWithUndo(key, "Bezier")
            end
            _tangentDrag = { Track = track, Key = key, Which = which }
        elseif t == Enum.UserInputType.MouseButton2 then
            _pressConsumed = true
            _services.Engine:SelectKey(track.Id, key.Id, false)
        end
    end)
end

function Graph._applyTangentPreset()
    local engine = _services.Engine
    for _, item in ipairs(engine:GetSelectedKeys()) do
        if item.Key.Interpolation ~= "Bezier" then
            engine:SetKeyInterpolationWithUndo(item.Key, "Bezier")
        end
        engine:SetKeyBezierWithUndo(item.Key, Vector2.new(0.4, 0), Vector2.new(0.6, 1))
    end
end

function Graph._applyInterpolation(mode)
    local engine = _services.Engine
    for _, item in ipairs(engine:GetSelectedKeys()) do
        engine:SetKeyInterpolationWithUndo(item.Key, mode)
    end
end

--- Right-click popup: tangent presets for the selected keys (+ dup/delete).
--- "Linear" / "Constant" / "Bezier" are interpolation tokens, the same
--- string values the Inspector dropdown passes to the Engine.
function Graph._tangentMenu(input)
    local engine = _services.Engine
    local items = {
        { Text = tr("GraphTangentAuto"), OnClick = function()
            Graph._applyTangentPreset()
        end },
        { Text = "Linear", OnClick = function()
            Graph._applyInterpolation("Linear")
        end },
        { Text = "Constant", OnClick = function()
            Graph._applyInterpolation("Constant")
        end },
        { Text = tr("GraphTangentCustom"), OnClick = function()
            Graph._applyInterpolation("Bezier")
        end },
        { Divider = true },
        { Text = _services.L.Get("DuplicateKey"), OnClick = function()
            engine:DuplicateSelectedWithUndo()
        end },
        { Text = _services.L.Get("ContextMenuDelete"), OnClick = function()
            engine:DeleteSelectedWithUndo()
        end, Danger = true },
    }
    popupAt(input, items)
end

function Graph._moveTangentDrag(input)
    local drag = _tangentDrag
    local key = drag.Key
    local chs = _curChannels[drag.Track.Id]
    local ch = chs ~= nil and chs[1] or nil
    if ch == nil or _canvas == nil then
        return
    end
    local v = channelScalar(ch, key.Value)
    local baseY = v ~= nil and valueToY(ch, v) or nil
    if baseY == nil then
        return
    end
    local panX = _view.Time0 * _view.PxPerSec
    local dx = (input.Position.X - _canvas.AbsolutePosition.X) - panX - Graph._timeToX(key.Time)
    local dy = (input.Position.Y - _canvas.AbsolutePosition.Y) - baseY

    local engine = _services.Engine
    if drag.Which == "In" then
        local inV = Vector2.new(math.clamp(-dx / TANGENT_PX, 0, 1), -dy / TANGENT_PX)
        engine:SetKeyBezierWithUndo(key, inV, key.BezierOut) -- engine coalesces "tangent-drag-<id>"
    else
        local outV = Vector2.new(math.clamp(dx / TANGENT_PX, 0, 1), -dy / TANGENT_PX)
        engine:SetKeyBezierWithUndo(key, key.BezierIn, outV)
    end
    Graph._requestRepaint()
end

function Graph._onInputBegan(input)
    if not overCanvas(input) then
        return false
    end
    local t = input.UserInputType
    if t == Enum.UserInputType.MouseButton1 then
        closePopup()
        -- Key dots / handles claim their own press from widget-surface events;
        -- this deferred check runs after ALL same-frame handlers, so the flag
        -- is reliable regardless of connection order.
        task.defer(function()
            if _pressConsumed then
                return
            end
            if _drag == nil and _tangentDrag == nil and _marqueeDrag == nil then
                Graph._beginMarquee(input)
            end
        end)
        return true
    elseif t == Enum.UserInputType.MouseButton2 then
        -- Single deferred open point for the tangent menu: dots/handles only
        -- adjust the selection synchronously (they run before this defer),
        -- then the flag resets and exactly one popup is opened per right-click.
        task.defer(function()
            _pressConsumed = false
            closePopup()
            Graph._tangentMenu(input)
        end)
        return true
    elseif t == Enum.UserInputType.MouseButton3 then
        closePopup()
        _pan = {
            StartPos = Vector2.new(input.Position.X, input.Position.Y),
            Start0 = _view.Time0,
        }
        _lastGridPaint = os.clock()
        return true
    end
    return false
end

function Graph._onInputChanged(input)
    if input.UserInputType ~= Enum.UserInputType.MouseMovement then
        return false
    end

    if _tangentDrag ~= nil then
        Graph._moveTangentDrag(input)
        return true
    end

    if _drag ~= nil then
        -- Axis-locked dot drag (spec): vertical edits the channel value,
        -- horizontal moves time. The axis is classified once from the first
        -- few pixels of movement so a gesture streams exactly ONE coalesced
        -- undo tag (value: "graph-drag-<id>", time: engine "move-selected").
        local dx = input.Position.X - _drag.LastX
        _drag.LastX = input.Position.X
        if _drag.Mode == nil then
            local ady = math.abs(input.Position.Y - _drag.StartY)
            if math.abs(dx) + ady >= 4 then
                _drag.Mode = math.abs(dx) >= ady and "time" or "value"
            end
        end
        if _drag.Mode == "time" then
            if math.abs(dx) >= 1 then
                _services.Engine:MoveSelectedKeysWithUndo(dx / math.max(1, _view.PxPerSec))
                Graph._requestRepaint()
            end
            return true
        elseif _drag.Mode == "value" then
            local range = _ranges[_drag.Channel.Group]
            if range ~= nil and _drag.StartValue ~= nil then
                local dyPx = input.Position.Y - _drag.StartY
                if math.abs(dyPx) >= 0.5 then
                    local span = math.max(1e-9, range.Max - range.Min)
                    local plotH = math.max(1, _canvas.AbsoluteSize.Y - PLOT_PAD_TOP - PLOT_PAD_BOTTOM)
                    Graph._applyValueDrag(_drag.Key, _drag.Channel, _drag.StartValue - dyPx * (span / plotH))
                end
            end
            Graph._requestRepaint()
            return true
        end
        return true -- drag active, axis not classified yet: consume the move
    end

    if _pan ~= nil then
        local dx = input.Position.X - _pan.StartPos.X
        _view.Time0 = Graph._clampTime0(_pan.Start0 - dx / math.max(1, _view.PxPerSec))
        Graph._applyPan()
        Graph._paintPlayhead()
        local now = os.clock()
        if now - _lastGridPaint > 0.2 then
            _lastGridPaint = now
            Graph._repaintGrid()
        end
        return true
    end

    if _marqueeDrag ~= nil then
        local x = input.Position.X - _canvas.AbsolutePosition.X
        local y = input.Position.Y - _canvas.AbsolutePosition.Y
        _marquee.Position = UDim2.fromOffset(
            math.min(x, _marqueeDrag.StartX),
            math.min(y, _marqueeDrag.StartY)
        )
        _marquee.Size = UDim2.fromOffset(
            math.abs(x - _marqueeDrag.StartX),
            math.abs(y - _marqueeDrag.StartY)
        )
        return true
    end

    return false
end

function Graph._onInputEnded(input)
    local t = input.UserInputType
    if t == Enum.UserInputType.MouseButton1 then
        if _tangentDrag ~= nil then
            _tangentDrag = nil
            _pressConsumed = false
            Graph._requestRepaint()
            return true
        end
        if _drag ~= nil then
            _drag = nil
            _pressConsumed = false
            Graph._requestRepaint()
            return true
        end
        if _marqueeDrag ~= nil then
            Graph._finishMarquee()
            _pressConsumed = false
            return true
        end
        _pressConsumed = false
    elseif t == Enum.UserInputType.MouseButton3 and _pan ~= nil then
        _pan = nil
        Graph._repaintGrid()
        return true
    end
    return false
end

function Graph._connectInput()
    local unbind = _services.Widget:BindInput({
        OnInputBegan = function(input)
            return Graph._onInputBegan(input)
        end,
        OnInputChanged = function(input)
            return Graph._onInputChanged(input)
        end,
        OnInputEnded = function(input)
            return Graph._onInputEnded(input)
        end,
        OnWheelForward = function(input)
            Graph._wheelZoom(input, 1)
            return overCanvas(input)
        end,
        OnWheelBackward = function(input)
            Graph._wheelZoom(input, -1)
            return overCanvas(input)
        end,
    })
    _maid:GiveTask(unbind)

    -- [Rule 2] Direct canvas wheel fallback: sibling panels may claim hub
    -- wheel events before this panel (registration order), so the canvas
    -- also listens on its own widget-surface MouseWheel signals. The
    -- timestamp dedupe in _wheelZoom prevents double-applying one notch.
    _maid:GiveTask(_canvas.MouseWheelForward:Connect(function(x, y)
        -- GuiObject.MouseWheel* fires with (x, y) numbers, not an InputObject;
        -- normalize through the hub's helper so _wheelZoom can read .Position.
        Graph._wheelZoom(_services.Widget.WheelInput(x, y), 1)
    end))
    _maid:GiveTask(_canvas.MouseWheelBackward:Connect(function(x, y)
        Graph._wheelZoom(_services.Widget.WheelInput(x, y), -1)
    end))

    _maid:GiveTask(_canvas:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
        Graph._requestRepaint()
    end))

    -- Escape hatch for gestures whose release happened outside the widget
    -- window: reset when the pointer leaves the widget surface.
    local widgetRoot = _services.Widget ~= nil and _services.Widget.Root or nil
    if widgetRoot ~= nil then
        _maid:GiveTask(widgetRoot.MouseLeave:Connect(function()
            resetGestures()
        end))
    end
end

-- ============================================================== lifecycle

function Graph.Init(pluginRef, services)
    _pluginRef = pluginRef -- [Rule 1] stored reference; global never touched
    _services = services
    _maid = Maid.new("GraphEditorUI")
end

function Graph.Start()
    local engine = _services.Engine
    _maid:GiveTask(engine.SelectionChanged:Connect(function()
        Graph._requestRepaint()
    end))
    -- KeysChanged carries the edited track; a targeted per-channel rebuild
    -- is the sanctioned optimization via the deferred full-refresh guard.
    _maid:GiveTask(engine.KeysChanged:Connect(function(track)
        _ = track
        Graph._requestRepaint()
    end))
    _maid:GiveTask(engine.StateChanged:Connect(function()
        Graph._requestRepaint()
    end))
    _maid:GiveTask(engine.ProjectChanged:Connect(function()
        table.clear(_active)
        _chipsSig = ""
        Graph._requestRepaint()
    end))
    _maid:GiveTask(engine.TrackRemoved:Connect(function()
        Graph._requestRepaint()
    end))
    _maid:GiveTask(engine.PlayheadChanged:Connect(function()
        Graph._onPlayheadChanged()
    end))
    -- Closing the widget mid-gesture must never strand a drag state.
    _maid:GiveTask(_services.Widget.VisibilityChanged:Connect(function(visible)
        if not visible then
            resetGestures()
        end
    end))
    -- Undo/Redo replays mutate key values without firing KeysChanged (see
    -- Engine:SetKeyValueWithUndo), so the stack signal drives repaints too.
    _maid:GiveTask(engine.Undo.Changed:Connect(function()
        Graph._requestRepaint()
    end))
end

function Graph:Build(parent)
    if _root ~= nil then
        return _root
    end
    -- MainPlugin builds panels without an explicit parent; the widget root
    -- created by WidgetManager.Start is the contract location.
    if parent == nil and _services.Widget ~= nil then
        parent = _services.Widget.Root
    end
    local UiLib = _services.UiLib

    -- bottom-docked panel; the parent slot is provided by MainPlugin
    _root = UiLib.Frame({
        Name = "GraphPanel",
        Size = UDim2.new(1, 0, 0, Config.GRAPH_HEIGHT_DEFAULT),
        Position = UDim2.new(0, 0, 1, 0), AnchorPoint = Vector2.new(0, 1),
        BackgroundColor3 = "SecondBackground", BorderSizePixel = 0,
        Visible = _visible, -- default hidden; Toolbar's Graph button toggles
        Parent = parent,
    })

    -- ------------------------------------------------------------ header
    local header = UiLib.Frame({
        Name = "Header", Size = UDim2.new(1, 0, 0, 24), BackgroundTransparency = 1, Parent = _root,
    })
    UiLib.Label(Icons.Get("Wave") .. " " .. _services.L.Get("Graph"), {
        Size = UDim2.new(0, 120, 1, 0), Position = UDim2.new(0, 8, 0, 0),
        TextSize = 12, FontWeight = "Bold", TextColor3 = "Text",
        TextXAlignment = Enum.TextXAlignment.Left, Parent = header,
    })
    _statusLabel = UiLib.Label("", {
        Size = UDim2.new(1, -140, 1, 0), Position = UDim2.new(0, 130, 0, 0),
        TextSize = 11, TextColor3 = "SubText",
        TextXAlignment = Enum.TextXAlignment.Right, TextTruncate = Enum.TextTruncate.AtEnd,
        Parent = header,
    })

    -- ------------------------------------------------------ channels bar
    local channelsBar = UiLib.Frame({
        Name = "ChannelsBar", Size = UDim2.new(1, 0, 0, 22),
        Position = UDim2.new(0, 0, 0, 24), BackgroundTransparency = 1, Parent = _root,
    })

    _chipScroll = Instance.new("ScrollingFrame")
    _chipScroll.Name = "Chips"
    _chipScroll.Size = UDim2.new(1, -16, 1, 0)
    _chipScroll.Position = UDim2.new(0, 8, 0, 0)
    _chipScroll.BackgroundTransparency = 1
    _chipScroll.BorderSizePixel = 0
    _chipScroll.ScrollBarThickness = 2
    _chipScroll.ScrollingDirection = Enum.ScrollingDirection.X
    _chipScroll.ScrollBarImageColor3 = _services.Theme:Get("GridStrong")
    _chipScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
    _chipScroll.Parent = channelsBar

    local chipLayout = Instance.new("UIListLayout")
    chipLayout.FillDirection = Enum.FillDirection.Horizontal
    chipLayout.Padding = UDim.new(0, 4)
    chipLayout.SortOrder = Enum.SortOrder.LayoutOrder
    chipLayout.VerticalAlignment = Enum.VerticalAlignment.Center
    chipLayout.Parent = _chipScroll
    _maid:GiveTask(chipLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
        _chipScroll.CanvasSize = UDim2.fromOffset(chipLayout.AbsoluteContentSize.X + 8, 0)
    end))

    UiLib.Frame({
        Name = "Separator", Size = UDim2.new(1, 0, 0, 1), Position = UDim2.new(0, 0, 0, 46),
        BackgroundColor3 = "Border", BorderSizePixel = 0, Parent = _root,
    })

    -- ------------------------------------------------------------ canvas
    _canvas = UiLib.Frame({
        Name = "Canvas", Size = UDim2.new(1, 0, 1, -47), Position = UDim2.new(0, 0, 0, 47),
        BackgroundColor3 = "MainBackground", BorderSizePixel = 0, ClipsDescendants = true,
        Parent = _root,
    })

    -- world-coordinate plot layer: panning slides this frame instead of
    -- rebuilding every curve (only the grid window regenerates, throttled)
    _plot = UiLib.Frame({
        Name = "Plot", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = _canvas,
    })
    _gridLayer = UiLib.Frame({
        Name = "GridLayer", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = _plot,
    })
    _curveLayer = UiLib.Frame({
        Name = "CurveLayer", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = _plot,
    })
    _keyLayer = UiLib.Frame({
        Name = "KeyLayer", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = _plot,
    })

    _playhead = UiLib.Frame({
        Name = "Playhead", Size = UDim2.new(0, 1, 1, 0), BackgroundColor3 = "Playhead",
        BorderSizePixel = 0, ZIndex = 20, Parent = _plot,
    })
    local cap = UiLib.Frame({
        Name = "PlayheadCap", Size = UDim2.fromOffset(9, 6), AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0, 0, 0, 0), BackgroundColor3 = "Playhead",
        BorderSizePixel = 0, ZIndex = 21, Parent = _playhead,
    })
    _ = cap

    _marquee = UiLib.Frame({
        Name = "Marquee", Size = UDim2.fromOffset(0, 0), BackgroundColor3 = "SelectionSoft",
        BackgroundTransparency = 0.6, BorderSizePixel = 0, ZIndex = 30,
        Visible = false, Parent = _canvas,
    })

    _hintLabel = UiLib.Label(tr("GraphHintNoSelection"), {
        Size = UDim2.new(1, -40, 0, 60), Position = UDim2.new(0.5, 0, 0.5, 0),
        AnchorPoint = Vector2.new(0.5, 0.5), TextSize = 12, TextColor3 = "SubText",
        TextXAlignment = Enum.TextXAlignment.Center, TextWrapped = true,
        ZIndex = 40, Parent = _canvas,
    })

    Graph._connectInput()
    Graph._repaint()

    return _root
end

function Graph:SetVisible(visible)
    visible = visible == true
    _visible = visible
    if _root ~= nil then
        _root.Visible = visible
    end
    if visible then
        Graph._requestRepaint()
        Graph._paintPlayhead()
    else
        -- drop transient gestures so a hidden panel never holds drag state
        resetGestures()
    end
end

function Graph:IsVisible()
    return _visible == true
end

--- Full rebuild for selected tracks (contract entry point; also used by the
--- KeysChanged path through the deferred guard in _requestRepaint).
function Graph:Refresh()
    Graph._repaint()
end

function Graph:Destroy()
    if _maid ~= nil then
        _maid:Clean()
    end
    if _root ~= nil then
        _root:Destroy()
    end
    _root = nil
    _canvas = nil
    _plot = nil
    _gridLayer = nil
    _curveLayer = nil
    _keyLayer = nil
    _playhead = nil
    _marquee = nil
    _hintLabel = nil
    _chipScroll = nil
    _statusLabel = nil
    _openPopup = nil
    _drag = nil
    _tangentDrag = nil
    _pan = nil
    _marqueeDrag = nil
    table.clear(_active)
    table.clear(_curTracks)
    table.clear(_curChannels)
    table.clear(_ranges)
    _chipsSig = ""
    _view.Time0 = 0
    _view.PxPerSec = Config.DEFAULT_PX_PER_SEC
end

return Graph
