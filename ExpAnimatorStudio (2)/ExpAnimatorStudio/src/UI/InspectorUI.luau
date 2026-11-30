--[[
    ExpAnimator Studio — InspectorUI
    ------------------------------------------------------------------
    The key inspector panel: time, per-kind value editors (CFrame /
    number / color / audio / event), easing controls with a live curve
    preview and "Apply To Track". Pure view layer — every mutation
    flows through Engine undo-aware ops or one pushed command on the
    internal undo stack (Rule 6); every fragile viewport read is
    pcall-guarded (Rule 5); all input stays on the dock surface through
    the UiLib/Widget hub (Rule 2); the plugin reference is only ever
    received through Init, the global is never touched (Rule 1).
    License: MIT (see repository root)
]]

local RunService = game:GetService("RunService")

local Config = require(script.Parent.Parent.Core.Config)
local Icons = require(script.Parent.Parent.Core.Icons)
local Maid = require(script.Parent.Parent.Core.Maid)
local Util = require(script.Parent.Parent.Core.Util)

local M = {}
M.Name = "Inspector"

-- ------------------------------------------------------------------ state

local _services = nil
local _maid = nil
local _root = nil
local _built = false
local _visible = true

local _headerCount = nil
local _emptyHint = nil
local _editorHost = nil
local _previewHost = nil
local _previewCanvas = nil
local _previewDot = nil

local _widgets = {} -- API handles for the currently built editor rows
local _lastSignature = nil
local _refreshQueued = false

local _previewConn = nil -- Heartbeat connection for the animated easing dot
local _previewClock = 0
local _colorGesture = { Active = false, Old = nil }

-- ---------------------------------------------------------------- constants

local PREVIEW_WIDTH = 220
local PREVIEW_HEIGHT = 90
local PREVIEW_PAD = 8
local PREVIEW_SAMPLES = 60
local PREVIEW_PERIOD = 1.2 -- seconds per loop of the animated output dot

local LABEL_WIDTH = 58
local FIELD_HEIGHT = 22
local DROPDOWN_WIDTH = 146

local POS_AXES = { "px", "py", "pz" } -- Util.CFrameToTable keys (radians)
local ROT_AXES = { "rx", "ry", "rz" }

local INTERP_OPTIONS = {
        { Value = "Linear", Text = "Linear" }, { Value = "Easing", Text = "Easing" },
        { Value = "Bezier", Text = "Bezier" }, { Value = "Constant", Text = "Constant" },
}
local DIRECTION_OPTIONS = {}
for _, direction in ipairs(Config.EASING_DIRECTIONS) do
        table.insert(DIRECTION_OPTIONS, { Value = direction, Text = direction })
end

-- ================================================= generic plumbing helpers

local function warnFail(context, err)
        warn("[ExpAnimator Studio] Inspector: " .. tostring(context) .. " — " .. tostring(err))
end

--- Throttled refresh: coalesces signal bursts (selection + keys + state in
--- one frame) into a single deferred pass.
local function queueRefresh()
        if _refreshQueued or not _built then
                return
        end
        _refreshQueued = true
        task.defer(function()
                _refreshQueued = false
                M:Refresh()
        end)
end

--- Push onto the internal timeline undo stack (Rule 6). Never push while an
--- Undo()/Redo() is replaying — mirrors the Engine's own push guard.
local function pushCommand(cmd)
        local undo = (_services ~= nil) and _services.Engine.Undo or nil
        if undo ~= nil and not undo.Busy then
                undo:Push(cmd)
        end
end

--- Re-broadcast KeysChanged so timeline/graph listeners repaint after the
--- Inspector mutated a key directly (key:SetValue / key:SetData paths).
local function fireTrackChanged(track)
        if track ~= nil and _services ~= nil and _services.Engine ~= nil then
                _services.Engine.KeysChanged:Fire(track)
        end
end

local function fireTracks(tracks)
        for _, track in ipairs(tracks) do
                fireTrackChanged(track)
        end
end

-- =========================================================== value kinds

local function findEnvDescriptor(track)
        if track == nil or track.Kind ~= "Environment" then
                return nil
        end
        for _, descriptor in ipairs(Config.ENVIRONMENT_PROPERTIES) do
                if descriptor.Path == track.TargetPath and descriptor.Property == track.Property then
                        return descriptor
                end
        end
        return nil
end

--- Editor family for a track. Environment tracks resolve their property
--- descriptor (Number vs Color) from Config.ENVIRONMENT_PROPERTIES.
local function valueKindOfTrack(track)
        local kind = (track ~= nil) and track.Kind or nil
        if kind == "Motor" or kind == "Bone" or kind == "Part" or kind == "Camera" then
                return "CFrame"
        elseif kind == "Number" or kind == "Color" or kind == "Audio" or kind == "Event" then
                return kind
        elseif kind == "Environment" then
                local descriptor = findEnvDescriptor(track)
                if descriptor ~= nil and descriptor.Type == "Color" then
                        return "Color"
                end
                return "Number"
        end
        return nil
end

--- Iterate every selected key whose track edits like `kind`.
local function forKind(kind, fn)
        for _, item in ipairs(_services.Engine:GetSelectedKeys()) do
                if valueKindOfTrack(item.Track) == kind then
                        fn(item)
                end
        end
end

local function colorsEqual(a, b)
        if typeof(a) ~= "Color3" or typeof(b) ~= "Color3" then
                return a == b
        end
        return math.abs(a.R - b.R) < 1e-4 and math.abs(a.G - b.G) < 1e-4 and math.abs(a.B - b.B) < 1e-4
end

-- ========================================================= CFrame editing
-- Components use the Util.CFrameToTable layout {px,py,pz,rx,ry,rz} (radians);
-- the UI shows degrees and converts at the boundary.

local function cframeComponent(cf, axisKey)
        local value = Util.CFrameToTable(cf)[axisKey] or 0
        return (string.sub(axisKey, 1, 1) == "r") and math.deg(value) or value
end

--- Apply ONE component (position axis, or rotation axis in degrees) to every
--- selected CFrame-kind key, preserving each key's other components.
local function applyCFrameComponent(axisKey, value)
        forKind("CFrame", function(item)
                if typeof(item.Key.Value) ~= "CFrame" then
                        return
                end
                local t = Util.CFrameToTable(item.Key.Value)
                t[axisKey] = (string.sub(axisKey, 1, 1) == "r") and math.rad(value) or value
                _services.Engine:SetKeyValueWithUndo(item.Key, Util.TableToCFrame(t)) -- [Rule 6]
        end)
end

--- Live world CFrame for one track, in the same space its keys use (joint /
--- bone offsets relative to rest, world CFrame for camera/parts). The caller
--- wraps this in pcall — it touches the viewport (Rule 5).
local function captureTrackCFrame(track)
        local kind = track.Kind
        if kind == "Motor" or kind == "Bone" then
                if track.RigId == nil or track.RigTarget == nil then
                        return nil
                end
                -- [Rule 3] Rigs:GetCurrentPose returns the animTransform channel
                -- (Edit: restC0:Inverse() * C0 — the rest snapshot is only ever
                -- read; Play: Transform). Keys store exactly that space.
                -- NOTE: RigController methods are dot-defined — a colon call
                -- would inject the module table as rigId.
                local pose = _services.Rigs.GetCurrentPose(track.RigId)
                local prefix = (kind == "Motor") and "M:" or "B:"
                return (pose ~= nil) and pose[prefix .. tostring(track.RigTarget)] or nil
        elseif kind == "Camera" then
                local camera = workspace.CurrentCamera
                return (camera ~= nil) and camera.CFrame or nil
        elseif kind == "Part" then
                local part = Util.GetInstance(track.TargetPath)
                if part == nil or not part:IsA("BasePart") then
                        return nil
                end
                local rigId = track.RigId or _services.Rigs.FindRigByInstance(part)
                if rigId ~= nil then
                        local rest = _services.Rigs.GetPartRest(rigId, part)
                        if rest ~= nil then
                                return rest:Inverse() * part.CFrame
                        end
                        local pose = _services.Rigs.GetCurrentPose(rigId)
                        local captured = (pose ~= nil) and pose["P:" .. Util.PathOf(part)] or nil
                        if captured ~= nil then
                                return captured
                        end
                end
                return part.CFrame
        end
        return nil
end

--- "Capture From Viewport": stamp the live pose onto ALL selected keys of
--- the primary selection's track kind (one undo-aware op per key).
local function captureFromViewport()
        local entries = {}
        forKind("CFrame", function(item)
                table.insert(entries, item)
        end)
        if #entries == 0 then
                return
        end
        local applied = 0
        for _, item in ipairs(entries) do
                local ok, value = pcall(captureTrackCFrame, item.Track)
                if not ok then
                        warnFail("capture from viewport", value)
                elseif typeof(value) == "CFrame" then
                        _services.Engine:SetKeyValueWithUndo(item.Key, value) -- [Rule 6]
                        applied += 1
                end
        end
        if applied == 0 then
                warn("[ExpAnimator Studio] Inspector: capture failed — no live pose available for the selected tracks")
        end
end

-- ==================================================== key Data editing
-- Audio/Event payloads are replaced atomically via key:SetData with deep
-- copies; every commit lands as ONE command on the internal stack (Rule 6).

local function setDataEntries(entries, which)
        for _, entry in ipairs(entries) do
                entry.Key:SetData(which == "Old" and entry.Old or entry.New)
        end
end

local function commitDataField(kind, field, value, commandName)
        local entries, tracks = {}, {}
        forKind(kind, function(item)
                local old = Util.DeepCopy(item.Key.Data or {})
                local new = Util.DeepCopy(old)
                new[field] = value
                table.insert(entries, { Key = item.Key, Old = old, New = new })
                if Util.IndexOf(tracks, item.Track) == nil then
                        table.insert(tracks, item.Track)
                end
        end)
        if #entries == 0 then
                return
        end
        setDataEntries(entries, "New")
        pushCommand({
                Name = commandName,
                Undo = function()
                        setDataEntries(entries, "Old")
                        fireTracks(tracks)
                end,
                Redo = function()
                        setDataEntries(entries, "New")
                        fireTracks(tracks)
                end,
        })
        fireTracks(tracks)
end

local function commitSoundIdText(text)
        local soundId = Util.NormalizeSoundId(Util.Trim(text))
        if not Util.IsValidSoundId(soundId) then
                warn("[ExpAnimator Studio] " .. tostring(_services.L.Get("InvalidSoundId")))
                local primary = _services.Engine:GetSelectedKeys()[1]
                if primary ~= nil and _widgets.audioSound ~= nil then
                        _widgets.audioSound.Text = tostring((primary.Key.Data or {}).SoundId or "")
                end
                return
        end
        commitDataField("Audio", "SoundId", soundId, "Edit Audio Key")
end

-- =========================================================== color editor
-- Gesture state machine: the first OnChanged after an idle period snapshots
-- the pre-drag colors; during the drag keys are set directly (live repaint,
-- no per-frame undo); on release ONE coalesced command lands on the stack.

local function applySliderColor()
        local sliders = _widgets.colorSliders
        if sliders == nil or sliders[1] == nil or sliders[2] == nil or sliders[3] == nil then
                return
        end
        local color = Color3.new(sliders[1].GetValue(), sliders[2].GetValue(), sliders[3].GetValue())
        local primary = _services.Engine:GetSelectedKeys()[1]
        if primary ~= nil and not _colorGesture.Active and colorsEqual(primary.Key.Value, color) then
                return -- the gesture landed on the current value: nothing to do
        end
        if not _colorGesture.Active then
                _colorGesture.Active = true
                _colorGesture.Old = {}
                forKind("Color", function(item)
                        table.insert(_colorGesture.Old, {
                                Track = item.Track, Key = item.Key, Color = item.Key.Value,
                        })
                end)
        end
        -- Direct mutation during the drag: fires key.Changed for live repaint,
        -- pushes NO undo per frame (Rule 6 keeps the stack lean).
        forKind("Color", function(item)
                item.Key:SetValue(color)
        end)
end

local function finishColorGesture()
        if not _colorGesture.Active then
                return
        end
        _colorGesture.Active = false
        local old = _colorGesture.Old
        _colorGesture.Old = nil
        if old == nil or #old == 0 then
                return
        end
        local primary = _services.Engine:GetSelectedKeys()[1]
        local final = (primary ~= nil and typeof(primary.Key.Value) == "Color3") and primary.Key.Value or nil
        if final == nil then
                return
        end
        local changed = false
        for _, entry in ipairs(old) do
                if not colorsEqual(entry.Color, final) then changed = true break end
        end
        if not changed then
                return
        end
        pushCommand({
                Name = "Edit Key Value",
                Tag = "color-drag-" .. tostring(primary.Key.Id),
                CoalesceWindow = 0.8,
                Undo = function()
                        for _, entry in ipairs(old) do
                                entry.Key:SetValue(entry.Color) -- per-key pre-drag color
                        end
                        fireTracks(old)
                end,
                Redo = function()
                        for _, entry in ipairs(old) do
                                entry.Key:SetValue(final)
                        end
                        fireTracks(old)
                end,
        })
        fireTracks(old)
end

-- ======================================================== apply to track

--- Copy the primary selected key's easing (interpolation + style/direction +
--- bezier tangents) onto EVERY key of its track: one snapshot command (Rule 6).
local function applyEasingToTrack()
        local primary = _services.Engine:GetSelectedKeys()[1]
        if primary == nil then
                return
        end
        local track = primary.Track
        local src = {
                Interp = primary.Key.Interpolation, Style = primary.Key.EasingStyle,
                Dir = primary.Key.EasingDirection, In = primary.Key.BezierIn, Out = primary.Key.BezierOut,
        }
        local snapshot = {}
        for _, key in ipairs(track:GetKeys()) do
                table.insert(snapshot, {
                        Key = key, Interpolation = key.Interpolation, Style = key.EasingStyle,
                        Direction = key.EasingDirection, In = key.BezierIn, Out = key.BezierOut,
                })
        end

        local function writeSource()
                for _, entry in ipairs(snapshot) do
                        entry.Key:SetInterpolation(src.Interp)
                        entry.Key:SetEasing(src.Style, src.Dir)
                        entry.Key:SetBezier(src.In, src.Out)
                end
        end
        local function writeEntry(entry)
                entry.Key:SetInterpolation(entry.Interpolation)
                entry.Key:SetEasing(entry.Style, entry.Direction)
                entry.Key:SetBezier(entry.In, entry.Out)
        end

        writeSource()
        pushCommand({
                Name = "Apply Easing To Track",
                Undo = function()
                        for _, entry in ipairs(snapshot) do
                                writeEntry(entry)
                        end
                        fireTrackChanged(track)
                end,
                Redo = function()
                        writeSource()
                        fireTrackChanged(track)
                end,
        })
        fireTrackChanged(track)
end

-- ========================================================= easing preview

local function sampleEasing(key, t)
        local ok, value = pcall(_services.Easing.Sample,
                key.Interpolation, key.EasingStyle, key.EasingDirection, key.BezierIn, key.BezierOut, t)
        return (ok and type(value) == "number") and value or nil
end

--- Canvas mapping: x = t, y = (1 - value) so the origin is top-left.
local function previewPoint(t, value, inset)
        local x = PREVIEW_PAD + t * (PREVIEW_WIDTH - PREVIEW_PAD * 2) - inset
        local y = PREVIEW_PAD + (1 - value) * (PREVIEW_HEIGHT - PREVIEW_PAD * 2) - inset
        return UDim2.new(0, x, 0, y)
end

local function updatePreviewDot()
        local primary = (_previewDot ~= nil) and _services.Engine:GetSelectedKeys()[1] or nil
        if primary == nil then
                return
        end
        local t = math.clamp(_previewClock / PREVIEW_PERIOD, 0, 1)
        local value = sampleEasing(primary.Key, t)
        if value ~= nil then
                _previewDot.Position = previewPoint(t, value, 0)
        end
end

--- Heartbeat loop for the animated output dot. Heartbeat fires in Edit Mode,
--- so the preview works without pressing Play. Runs only while the panel is
--- visible AND a key is selected; torn down by SetVisible(false)/Destroy.
local function startPreviewLoop()
        if _previewConn ~= nil then
                return
        end
        _previewClock = 0
        _previewConn = RunService.Heartbeat:Connect(function(deltaTime)
                _previewClock = (_previewClock + deltaTime) % PREVIEW_PERIOD
                local ok, err = pcall(updatePreviewDot)
                if not ok then
                        warnFail("easing preview", err)
                end
        end)
end

local function stopPreviewLoop()
        if _previewConn ~= nil then
                _previewConn:Disconnect()
                _previewConn = nil
        end
end

--- Redraw the ~60 static sample dots for the primary key's easing. The
--- animated dot ("PlayDot") survives; only "CurveDot" children are replaced.
local function redrawPreview(primary)
        if _previewCanvas == nil or primary == nil then
                return
        end
        for _, child in ipairs(_previewCanvas:GetChildren()) do
                if child.Name == "CurveDot" then
                        child:Destroy()
                end
        end
        for index = 0, PREVIEW_SAMPLES - 1 do
                local t = index / (PREVIEW_SAMPLES - 1)
                local value = sampleEasing(primary.Key, t)
                if value ~= nil then
                        _services.UiLib.Frame({
                                Name = "CurveDot", Size = UDim2.new(0, 2, 0, 2),
                                Position = previewPoint(t, value, 1),
                                BackgroundColor3 = "GridStrong", BorderSizePixel = 0,
                                ZIndex = 2, Parent = _previewCanvas,
                        })
                end
        end
end

-- ==================================================== widget micro-factories
-- Thin wrappers over UiLib that keep row construction readable. makeTextBox
-- also sidesteps a UiLib passthrough pitfall: UiLib.TextBox forwards callback
-- keys (OnChanged/OnCommit) into UiLib.applyProps, which would assign them as
-- Instance properties and error. The same reason "Primary" is never sent to
-- UiLib.Button below. [Rule 2] these widgets receive input only via the dock
-- surface (UiLib rows / Widget hub) — no UserInputService anywhere here.

local function labeledRow(content, title, height)
        local row = _services.UiLib.Row(content, { Height = height or FIELD_HEIGHT })
        _services.UiLib.Label(title, {
                Size = UDim2.new(0, LABEL_WIDTH, 0, height or FIELD_HEIGHT),
                TextSize = 12, TextColor3 = "SubText",
                TextTruncate = Enum.TextTruncate.AtEnd, Parent = row,
        })
        return row
end

local function subHeader(content, title)
        return _services.UiLib.Label(title, {
                Size = UDim2.new(1, 0, 0, 16), TextSize = 12,
                TextColor3 = "SubText", Parent = content,
        })
end

local function numberBox(parent, props)
        return _services.UiLib.NumberBox({
                Parent = parent,
                Size = props.Size or UDim2.new(1, -(LABEL_WIDTH + 4), 0, FIELD_HEIGHT),
                Value = props.Value or 0, Min = props.Min, Max = props.Max,
                Step = props.Step or 0.05, Precision = props.Precision or 2,
                OnCommit = props.OnCommit,
        })
end

local function makeTextBox(props)
        local box = _services.UiLib.make("TextBox", {
                Size = props.Size or UDim2.new(1, 0, 0, FIELD_HEIGHT),
                Text = props.Text or "", PlaceholderText = props.Placeholder or "",
                PlaceholderColor3 = _services.Theme:Get("SubText"), ClearTextOnFocus = false,
                TextSize = 13, FontFace = Font.new(Enum.Font.Code, Enum.FontWeight.Medium),
                TextXAlignment = Enum.TextXAlignment.Left,
                BackgroundColor3 = "InputBackground", TextColor3 = "Text", Parent = props.Parent,
        })
        if props.OnCommit ~= nil then
                box.FocusLost:Connect(function(enterPressed)
                        if enterPressed then
                                props.OnCommit(box.Text)
                        end
                end)
        end
        return box
end

--- One X/Y/Z component row: three third-width cells, each an axis letter plus
--- a NumberBox. `propsFor(axisKey)` returns the NumberBox props.
local function componentRow(content, axes, propsFor)
        local row = _services.UiLib.Row(content, { Height = FIELD_HEIGHT })
        local boxes = {}
        for index, axisKey in ipairs(axes) do
                local cell = _services.UiLib.Frame({
                        Size = UDim2.new(1 / 3, -4, 0, FIELD_HEIGHT), BackgroundTransparency = 1,
                        Parent = row,
                        List = { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 2) },
                })
                _services.UiLib.Label(string.upper(string.sub(axisKey, 2)), {
                        Size = UDim2.new(0, 10, 1, 0), TextSize = 11,
                        TextColor3 = "DisabledText", Parent = cell,
                })
                boxes[index] = numberBox(cell, propsFor(axisKey))
        end
        return boxes
end

local function buildDropdownRow(content, title, options, initial, onChanged)
        local row = labeledRow(content, title)
        return _services.UiLib.Dropdown({
                Parent = row, Width = DROPDOWN_WIDTH, Options = options,
                Value = initial, OnChanged = onChanged,
        })
end

local function buildAudioNumberRow(content, title, initial, maxValue, field)
        local row = labeledRow(content, title)
        return numberBox(row, {
                Value = initial, Min = 0, Max = maxValue,
                OnCommit = function(value)
                        commitDataField("Audio", field, value, "Edit Audio Key")
                end,
        })
end

--- Flatten Easing.Categories() into dropdown options; category names become
--- readable prefixes so the flat UiLib dropdown still reads as grouped.
local function easingStyleOptions()
        local out = {}
        for _, category in ipairs(_services.Easing.Categories()) do
                for _, style in ipairs(category.Styles or {}) do
                        local text = tostring(category.Name) .. " · " .. tostring(style)
                        table.insert(out, { Value = style, Text = text })
                end
        end
        return out
end

-- ========================================================= section builders

local function buildTimeSection()
        local UiLib = _services.UiLib
        local L = _services.L
        local engine = _services.Engine
        local content = UiLib.Section(_editorHost, L.Get("Time"))
        local primary = engine:GetSelectedKeys()[1]
        local row = labeledRow(content, L.Get("Time"))
        _widgets.timeBox = numberBox(row, {
                Value = (primary ~= nil) and primary.Key.Time or 0,
                Min = 0, Max = math.max(0.1, engine.Length),
                Step = 1 / math.max(1, engine.Fps),
                OnCommit = function(value)
                        local item = engine:GetSelectedKeys()[1]
                        if item ~= nil then
                                engine:SetKeyTimeWithUndo(item.Key, value) -- [Rule 6]
                        end
                end,
        })
end

local function buildCFrameEditor(primary)
        local UiLib = _services.UiLib
        local L = _services.L
        local content = UiLib.Section(_editorHost, L.Get("Value"))
        local value = (typeof(primary.Key.Value) == "CFrame") and primary.Key.Value or CFrame.identity

        subHeader(content, L.Get("Position"))
        _widgets.posBoxes = componentRow(content, POS_AXES, function(axisKey)
                return {
                        Size = UDim2.new(1, -12, 0, FIELD_HEIGHT),
                        Value = cframeComponent(value, axisKey), Step = 0.01,
                        OnCommit = function(newValue)
                                applyCFrameComponent(axisKey, newValue)
                        end,
                }
        end)

        subHeader(content, L.Get("Rotation"))
        _widgets.rotBoxes = componentRow(content, ROT_AXES, function(axisKey)
                return {
                        Size = UDim2.new(1, -12, 0, FIELD_HEIGHT),
                        Value = cframeComponent(value, axisKey),
                        Step = 1, Precision = 1, -- degrees in the UI, radians in keys
                        OnCommit = function(newValue)
                                applyCFrameComponent(axisKey, newValue)
                        end,
                }
        end)

        UiLib.Button(L.Get("CaptureFromViewport"), {
                Size = UDim2.new(1, 0, 0, 24), Parent = content,
                OnClick = function()
                        task.defer(captureFromViewport)
                end,
        })
end

local function buildNumberEditor(primary)
        local UiLib = _services.UiLib
        local L = _services.L
        local content = UiLib.Section(_editorHost, L.Get("Value"))
        local descriptor = findEnvDescriptor(primary.Track)
        local title = (primary.Track.Property ~= nil and primary.Track.Property ~= "")
                and primary.Track.Property or L.Get("Value")
        local row = labeledRow(content, title)
        _widgets.numberBox = numberBox(row, {
                Value = tonumber(primary.Key.Value) or 0,
                Min = (descriptor ~= nil) and descriptor.Min or nil,
                Max = (descriptor ~= nil) and descriptor.Max or nil,
                OnCommit = function(value)
                        forKind("Number", function(item)
                                _services.Engine:SetKeyValueWithUndo(item.Key, value) -- [Rule 6]
                        end)
                end,
        })
end

local function buildColorEditor(primary)
        local UiLib = _services.UiLib
        local L = _services.L
        local content = UiLib.Section(_editorHost, L.Get("Value"))
        local color = (typeof(primary.Key.Value) == "Color3") and primary.Key.Value or Color3.new()
        _widgets.colorSliders = {}
        local channels = {
                { Key = "R", Title = L.Get("ColorRed") },
                { Key = "G", Title = L.Get("ColorGreen") },
                { Key = "B", Title = L.Get("ColorBlue") },
        }
        for index, channel in ipairs(channels) do
                local row = labeledRow(content, channel.Title, 20)
                -- UndoTag arms the slider's OnUndoPair release hook so each
                -- drag gesture ends as ONE coalesced undo command (Rule 6).
                _widgets.colorSliders[index] = UiLib.Slider({
                        Parent = row, Size = UDim2.new(1, -(LABEL_WIDTH + 4), 0, 16),
                        Min = 0, Max = 1, Value = color[channel.Key],
                        UndoTag = "inspector-color",
                        OnChanged = applySliderColor, OnUndoPair = finishColorGesture,
                })
        end
end

local function buildAudioEditor(primary)
        local UiLib = _services.UiLib
        local L = _services.L
        local engine = _services.Engine
        local content = UiLib.Section(_editorHost, L.Get("Value"))
        local data = primary.Key.Data or {}

        -- [Rule 4] The Inspector only edits key payloads; preview playback is
        -- owned by AudioPanel and stays inside the widget sound layer.
        subHeader(content, L.Get("SoundId"))
        _widgets.audioSound = makeTextBox({
                Size = UDim2.new(1, 0, 0, FIELD_HEIGHT),
                Placeholder = "rbxassetid://123456789",
                Text = tostring(data.SoundId or ""), Parent = content,
                OnCommit = commitSoundIdText,
        })
        _widgets.audioVolume = buildAudioNumberRow(
                content, L.Get("Volume"), tonumber(data.Volume) or 1, 10, "Volume")
        _widgets.audioSpeed = buildAudioNumberRow(
                content, L.Get("PlaybackSpeed"), tonumber(data.Speed) or 1, 10, "Speed")
        _widgets.audioOffset = buildAudioNumberRow(
                content, L.Get("Offset"), tonumber(data.Offset) or 0, engine.Length, "Offset")

        local loopRow = UiLib.Row(content, { Height = 22 })
        _widgets.audioLoop = UiLib.Checkbox({
                Parent = loopRow, Size = UDim2.new(0, 150, 0, 20),
                Checked = data.Loop == true, Label = L.Get("Looping"),
                OnChanged = function(checked)
                        commitDataField("Audio", "Loop", checked, "Edit Audio Key")
                end,
        })
end

local function buildEventEditor(primary)
        local UiLib = _services.UiLib
        local L = _services.L
        local content = UiLib.Section(_editorHost, L.Get("Value"))
        local data = primary.Key.Data or {}
        local row = labeledRow(content, L.Get("EventName"))
        _widgets.eventBox = makeTextBox({
                Parent = row, Size = UDim2.new(1, -(LABEL_WIDTH + 4), 0, FIELD_HEIGHT),
                Placeholder = L.Get("EventName"), Text = tostring(data.Name or ""),
                OnCommit = function(text)
                        commitDataField("Event", "Name", Util.Trim(text), "Edit Event Key")
                end,
        })
end

local function buildEasingSection(primary)
        local UiLib = _services.UiLib
        local L = _services.L
        local content = UiLib.Section(_editorHost, L.Get("Easing"))
        local key = primary.Key

        local function onInterpolation(mode)
                for _, item in ipairs(_services.Engine:GetSelectedKeys()) do
                        _services.Engine:SetKeyInterpolationWithUndo(item.Key, mode) -- [Rule 6]
                end
        end
        local function onStyle(style)
                for _, item in ipairs(_services.Engine:GetSelectedKeys()) do
                        _services.Engine:SetKeyEasingWithUndo(item.Key, style, item.Key.EasingDirection)
                end
        end
        local function onDirection(direction)
                for _, item in ipairs(_services.Engine:GetSelectedKeys()) do
                        _services.Engine:SetKeyEasingWithUndo(item.Key, item.Key.EasingStyle, direction)
                end
        end

        _widgets.interpDropdown = buildDropdownRow(
                content, L.Get("Interpolation"), INTERP_OPTIONS, key.Interpolation, onInterpolation)
        _widgets.styleDropdown = buildDropdownRow(
                content, L.Get("EasingStyle"), easingStyleOptions(), key.EasingStyle, onStyle)
        _widgets.dirDropdown = buildDropdownRow(
                content, L.Get("EasingDirection"), DIRECTION_OPTIONS, key.EasingDirection, onDirection)

        -- Accent-styled manually: UiLib.Button forwards unknown prop keys
        -- ("Primary") into applyProps, which would error on TextButton.
        UiLib.Button(L.Get("ApplyToTrack"), {
                Size = UDim2.new(1, 0, 0, 24), BackgroundColor3 = "Accent",
                TextColor3 = "AccentText", Parent = content,
                OnClick = function()
                        task.defer(applyEasingToTrack)
                end,
        })
end

local function rebuildEditors(selected)
        for _, child in ipairs(_editorHost:GetChildren()) do
                child:Destroy()
        end
        _widgets = {}
        if #selected == 0 then
                return
        end
        local primary = selected[1]
        buildTimeSection()
        local vkind = valueKindOfTrack(primary.Track)
        if vkind == "CFrame" then
                buildCFrameEditor(primary)
        elseif vkind == "Number" then
                buildNumberEditor(primary)
        elseif vkind == "Color" then
                buildColorEditor(primary)
        elseif vkind == "Audio" then
                buildAudioEditor(primary)
        elseif vkind == "Event" then
                buildEventEditor(primary)
        end
        buildEasingSection(primary)
end

-- ============================================================ sync / paint

--- Rebuild only when the editor LAYOUT must change (different keys, kinds,
--- primary easing identity, length/fps). Pure value changes go through
--- syncEditorValues so sliders are never rebuilt mid-gesture.
local function buildSignature(selected)
        local parts = { tostring(#selected) }
        for _, item in ipairs(selected) do
                table.insert(parts, item.Track.Id .. ":" .. item.Key.Id
                        .. ":" .. tostring(valueKindOfTrack(item.Track)))
        end
        local primary = selected[1]
        if primary ~= nil then
                table.insert(parts, primary.Key.Interpolation
                        .. "|" .. primary.Key.EasingStyle .. "|" .. primary.Key.EasingDirection)
        end
        table.insert(parts, _services.Engine.Length .. "|" .. _services.Engine.Fps)
        return table.concat(parts, "|")
end

local function syncEditorValues(selected)
        local primary = selected[1]
        if primary == nil then
                return
        end
        local key = primary.Key
        local widgets = _widgets

        if widgets.timeBox ~= nil then widgets.timeBox.SetValue(key.Time, true) end

        local vkind = valueKindOfTrack(primary.Track)
        if vkind == "CFrame" and typeof(key.Value) == "CFrame" then
                for groupName, axes in pairs({ posBoxes = POS_AXES, rotBoxes = ROT_AXES }) do
                        if widgets[groupName] ~= nil then
                                for index, axisKey in ipairs(axes) do
                                        widgets[groupName][index].SetValue(cframeComponent(key.Value, axisKey), true)
                                end
                        end
                end
        elseif vkind == "Number" and widgets.numberBox ~= nil then
                widgets.numberBox.SetValue(tonumber(key.Value) or 0, true)
        elseif vkind == "Color" then
                local color = (typeof(key.Value) == "Color3") and key.Value or Color3.new()
                if widgets.colorSliders ~= nil then
                        widgets.colorSliders[1].SetValue(color.R)
                        widgets.colorSliders[2].SetValue(color.G)
                        widgets.colorSliders[3].SetValue(color.B)
                end
        elseif vkind == "Audio" then
                local data = key.Data or {}
                if widgets.audioSound ~= nil then
                        widgets.audioSound.Text = tostring(data.SoundId or "")
                end
                local fields = {
                        audioVolume = tonumber(data.Volume) or 1,
                        audioSpeed = tonumber(data.Speed) or 1,
                        audioOffset = tonumber(data.Offset) or 0,
                }
                for name, value in pairs(fields) do
                        if widgets[name] ~= nil then widgets[name].SetValue(value, true) end
                end
                if widgets.audioLoop ~= nil then widgets.audioLoop.SetChecked(data.Loop == true) end
        elseif vkind == "Event" and widgets.eventBox ~= nil then
                widgets.eventBox.Text = tostring((key.Data or {}).Name or "")
        end

        if widgets.interpDropdown ~= nil then widgets.interpDropdown.SetValue(key.Interpolation) end
        if widgets.styleDropdown ~= nil then widgets.styleDropdown.SetValue(key.EasingStyle) end
        if widgets.dirDropdown ~= nil then widgets.dirDropdown.SetValue(key.EasingDirection) end
end

local function updateHeader(selected)
        if _headerCount == nil then
                return
        end
        local count = #selected
        if count == 0 then
                _headerCount.Text = ""
        elseif count == 1 then
                local item = selected[1]
                local meta = Config.TRACK_KINDS[item.Track.Kind]
                local kindLabel = (meta ~= nil) and meta.Label or item.Track.Kind
                _headerCount.Text = tostring(kindLabel) .. " · " .. tostring(item.Track.Name)
        else
                _headerCount.Text = _services.L.Get("MultiKeys", count)
        end
end

local function updateEmptyHint(selected)
        local empty = #selected == 0
        _emptyHint.Visible = empty
        _editorHost.Visible = not empty
        _previewHost.Visible = not empty
end

-- ============================================================== lifecycle

function M.Init(pluginRef, services)
        -- [Rule 1] The plugin reference arrives as an argument only; this module
        -- never touches the editor global and does not need to keep it.
        _services = services
        _maid = Maid.new("InspectorUI")
end

function M.Start()
        local engine = _services.Engine
        for _, signalName in ipairs({ "SelectionChanged", "KeysChanged", "ProjectChanged",
                "StateChanged", "RigsInvalidated" }) do
                _maid:GiveTask(engine[signalName]:Connect(queueRefresh))
        end
        -- Undo/Redo rewrites key state through paths that bypass KeysChanged;
        -- resync after every stack mutation so the fields match the model.
        _maid:GiveTask(engine.Undo.Changed:Connect(queueRefresh))
        -- Pause the preview loop while the whole dock window is closed.
        _maid:GiveTask(_services.Widget.VisibilityChanged:Connect(function(widgetVisible)
                if widgetVisible then
                        if _built then M:Refresh() end
                else
                        stopPreviewLoop()
                end
        end))
end

function M.Destroy()
        stopPreviewLoop()
        if _maid ~= nil then
                _maid:Clean()
        end
        if _root ~= nil then
                _root:Destroy()
                _root = nil
        end
        _built = false
        _widgets = {}
        _lastSignature = nil
end

-- ================================================================== build

function M:Build(parent)
        if _built and _root ~= nil then
                return _root
        end
        local UiLib = _services.UiLib
        local L = _services.L

        -- Nil-safety: the entry script may build panels without an explicit
        -- container — default to the widget root (same default ExportDialog
        -- documents) so the panel is never orphaned outside the dock.
        if parent == nil then
                local widget = _services.Widget
                parent = (widget ~= nil) and widget.Root or nil
        end

        _root = UiLib.Frame({
                Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = parent,
        })

        -- Header: "Inspector" + selection count (L.Get("MultiKeys", n)).
        local header = UiLib.Frame({
                Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = "SecondBackground",
                BorderSizePixel = 0, Parent = _root,
                Padding = { Left = UDim.new(0, 8), Right = UDim.new(0, 8) },
        })
        UiLib.Label(L.Get("Inspector"), {
                Size = UDim2.new(0, 92, 1, 0), TextSize = 14, FontWeight = "Bold",
                TextColor3 = "Text", TextXAlignment = Enum.TextXAlignment.Left, Parent = header,
        })
        _headerCount = UiLib.Label("", {
                Position = UDim2.new(0, 92, 0, 0), Size = UDim2.new(1, -100, 1, 0),
                TextSize = 12, TextColor3 = "SubText",
                TextXAlignment = Enum.TextXAlignment.Right, TextTruncate = Enum.TextTruncate.AtEnd,
                Parent = header,
        })

        -- Vertical scroll body hosting the empty hint, editors and preview.
        local scrollFrame = UiLib.ScrollList(_root, Enum.ScrollingDirection.Y).Frame
        scrollFrame.Size = UDim2.new(1, 0, 1, -30)
        scrollFrame.Position = UDim2.new(0, 0, 0, 30)

        -- Friendly empty state (visible when nothing is selected).
        _emptyHint = UiLib.Frame({
                Size = UDim2.new(1, 0, 1, -8), BackgroundTransparency = 1,
                Parent = scrollFrame, LayoutOrder = 1,
                List = {
                        Padding = UDim.new(0, 6),
                        HorizontalAlignment = Enum.HorizontalAlignment.Center,
                        VerticalAlignment = Enum.VerticalAlignment.Center,
                },
        })
        UiLib.Label(Icons.Get("KeyHollow"), {
                Size = UDim2.new(0, 64, 0, 46), TextSize = 34,
                TextColor3 = "DisabledText", Parent = _emptyHint,
        })
        UiLib.Label(L.Get("NothingSelected"), {
                Size = UDim2.new(1, -16, 0, 22), TextSize = 15, TextColor3 = "SubText",
                TextXAlignment = Enum.TextXAlignment.Center, Parent = _emptyHint,
        })

        -- Editor sections are rebuilt on layout-signature changes only.
        _editorHost = UiLib.Frame({
                Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
                BackgroundTransparency = 1, Parent = scrollFrame, LayoutOrder = 2,
                List = { Padding = UDim.new(0, 6) },
                Padding = { Left = UDim.new(0, 6), Right = UDim.new(0, 6), Top = UDim.new(0, 2) },
        })

        -- Persistent easing preview lives OUTSIDE the rebuilt editor host so
        -- Refresh only has to redraw its dots.
        local previewSection = UiLib.Section(scrollFrame, L.Get("EasingPreview"))
        previewSection.Parent.LayoutOrder = 3
        _previewHost = previewSection.Parent

        local canvasRow = UiLib.Frame({
                Size = UDim2.new(1, 0, 0, PREVIEW_HEIGHT + 8),
                BackgroundTransparency = 1, Parent = previewSection,
        })
        _previewCanvas = UiLib.Frame({
                AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 4),
                Size = UDim2.new(0, PREVIEW_WIDTH, 0, PREVIEW_HEIGHT),
                BackgroundColor3 = "ThirdBackground", CornerRadius = 4,
                Stroke = { Color = "Border" }, ClipsDescendants = true,
                BorderSizePixel = 0, Parent = canvasRow,
        })
        _previewDot = UiLib.Frame({
                Name = "PlayDot", AnchorPoint = Vector2.new(0.5, 0.5),
                Size = UDim2.new(0, 7, 0, 7),
                Position = UDim2.new(0, PREVIEW_PAD, 0, PREVIEW_HEIGHT - PREVIEW_PAD),
                BackgroundColor3 = "Accent", CornerRadius = 4,
                BorderSizePixel = 0, ZIndex = 6, Parent = _previewCanvas,
        })

        _built = true
        self:Refresh()
        return _root
end

-- ================================================================ refresh

--- Idempotent: safe with zero selection (shows the empty hint, mutates no
--- state) and safe to call from any signal. Fragile model/viewport reads are
--- wrapped so a bad selection can never break the panel.
function M:Refresh()
        if not _built or _services == nil then
                return
        end
        local ok, err = pcall(function()
                local selected = _services.Engine:GetSelectedKeys()
                local primary = selected[1]

                updateHeader(selected)
                updateEmptyHint(selected)

                local signature = buildSignature(selected)
                if signature ~= _lastSignature then
                        _lastSignature = signature
                        rebuildEditors(selected)
                        if primary ~= nil then
                                redrawPreview(primary)
                        end
                else
                        syncEditorValues(selected)
                end

                if primary ~= nil and _visible then
                        startPreviewLoop()
                else
                        stopPreviewLoop()
                end
        end)
        if not ok then
                warnFail("refresh", err)
        end
end

-- ============================================================= visibility

function M:SetVisible(visible)
        _visible = visible == true
        if _root ~= nil then
                _root.Visible = _visible
        end
        if not _visible then
                stopPreviewLoop()
        elseif _built then
                self:Refresh()
        end
end

return M
