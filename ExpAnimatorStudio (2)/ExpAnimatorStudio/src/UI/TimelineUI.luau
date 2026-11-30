--[[
    ExpAnimator Studio — TimelineUI
    ------------------------------------------------------------------
    The dope sheet: grouped track list, adaptive time grid, keyframe
    diamonds, playhead scrubbing, marquee box-select, cursor-anchored
    wheel zoom and middle-mouse panning. EVERY one of those gestures is
    connected to widget/root GuiObject events per Section 1, Rule 2 —
    UserInputService is never used on this surface.
    License: MIT (see repository root)
]]

local Config = require(script.Parent.Parent.Core.Config)
local Icons = require(script.Parent.Parent.Core.Icons)
local Util = require(script.Parent.Parent.Core.Util)

local Timeline = {}
Timeline.Name = "Timeline"

local _services = nil
local _maid = nil

local _root = nil
local _leftScroll = nil
local _scroll = nil            -- ScrollingFrame (right pane)
local _content = nil           -- canvas inside the scroll (grid + rows + keys)
local _ruler = nil
local _playhead = nil
local _marquee = nil

local _pxPerSec = Config.DEFAULT_PX_PER_SEC
local _rowY = {}               -- [trackId] -> {Y0 = , Y1 = } content-local
local _keyFrames = {}          -- [keyFrame] -> {Track =, Key =}
local _pressConsumed = false

local _clip = nil              -- {Time0 =, Keys = {serialized,...}}

-- transient gesture state
local _scrub = nil
local _marqueeDrag = nil
local _keyDrag = nil
local _pan = nil

-- ============================================================== lifecycle

function Timeline.Init(pluginRef, services)
        _services = services
        local Maid = require(script.Parent.Parent.Core.Maid)
        _maid = Maid.new("TimelineUI")
end

function Timeline.Start()
        local engine = _services.Engine
        -- NOTE: Build() runs AFTER Start() (MainPlugin startAll → Build), so no
        -- UI references may be touched here; canvas bindings live in Build.
        -- Every connection is maid'd so plugin.Unloading severs them (Rule 6).
        _maid:GiveTask(engine.TrackAdded:Connect(function() Timeline:RefreshTracks() end))
        _maid:GiveTask(engine.TrackRemoved:Connect(function() Timeline:RefreshTracks() end))
        _maid:GiveTask(engine.TrackReordered:Connect(function() Timeline:RefreshTracks() end))
        _maid:GiveTask(engine.ProjectChanged:Connect(function() Timeline:RefreshTracks() end))
        _maid:GiveTask(engine.RigsInvalidated:Connect(function() Timeline:RefreshTracks() end))
        _maid:GiveTask(engine.StateChanged:Connect(function() Timeline:_repaintRuler() end))
        _maid:GiveTask(engine.KeysChanged:Connect(function(track)
                Timeline:_repaintTrackKeys(track)
        end))
        _maid:GiveTask(engine.SelectionChanged:Connect(function()
                Timeline:_repaintSelection()
        end))
        _maid:GiveTask(engine.MarkersChanged:Connect(function()
                Timeline:_repaintRuler()
        end))
        _maid:GiveTask(engine.PlayheadChanged:Connect(function()
                Timeline:_paintPlayhead()
        end))
        -- Closing the widget mid-gesture must never strand a drag state.
        _maid:GiveTask(_services.Widget.VisibilityChanged:Connect(function(visible)
                if not visible then
                        Timeline._resetGestures()
                end
        end))
end

function Timeline:Destroy()
        _maid:Clean()
end

-- ================================================================== build

function Timeline:Build(parent)
        -- MainPlugin builds panels without an explicit parent; the widget root
        -- created by WidgetManager.Start is the contract location.
        if parent == nil and _services.Widget ~= nil then
                parent = _services.Widget.Root
        end
        local UiLib = _services.UiLib
        _root = UiLib.Frame({
                Size = UDim2.fromScale(1, 1),
                BackgroundTransparency = 1,
                Parent = parent,
        })

        -- ------------------------------------------------------------ left panel
        local leftPane = UiLib.Frame({
                Size = UDim2.new(0, Config.TRACK_PANEL_WIDTH, 1, -Config.RULER_HEIGHT),
                Position = UDim2.new(0, 0, 0, Config.RULER_HEIGHT),
                BackgroundColor3 = "MainBackground",
                BorderSizePixel = 0,
                Parent = _root,
        })

        _leftScroll = Instance.new("ScrollingFrame")
        _leftScroll.Size = UDim2.fromScale(1, 1)
        _leftScroll.BackgroundTransparency = 1
        _leftScroll.BorderSizePixel = 0
        _leftScroll.ScrollBarThickness = 4
        _leftScroll.ScrollingDirection = Enum.ScrollingDirection.Y
        _leftScroll.ScrollBarImageColor3 = _services.Theme:Get("GridStrong")
        _leftScroll.Parent = leftPane
        -- NOTE: deliberately NO UIListLayout here — left rows carry explicit
        -- positions mirrored from the right-pane y bookkeeping (group headers
        -- shift the offsets), a layout would discard them.

        -- ------------------------------------------------------------ right pane
        local rightPane = UiLib.Frame({
                Size = UDim2.new(1, -Config.TRACK_PANEL_WIDTH, 1, 0),
                Position = UDim2.new(0, Config.TRACK_PANEL_WIDTH, 0, 0),
                BackgroundTransparency = 1,
                Parent = _root,
        })

        _ruler = UiLib.Frame({
                Size = UDim2.new(1, -8, 0, Config.RULER_HEIGHT),
                BackgroundColor3 = "SecondBackground",
                BorderSizePixel = 0,
                ClipsDescendants = true,
                Parent = rightPane,
        })

        _scroll = Instance.new("ScrollingFrame")
        _scroll.Size = UDim2.new(1, -8, 1, -Config.RULER_HEIGHT)
        _scroll.Position = UDim2.new(0, 0, 0, Config.RULER_HEIGHT)
        _scroll.BackgroundTransparency = 1
        _scroll.BorderSizePixel = 0
        _scroll.ScrollingDirection = Enum.ScrollingDirection.XY
        _scroll.ScrollBarThickness = 8
        _scroll.ScrollBarImageColor3 = _services.Theme:Get("GridStrong")
        _scroll.ClipsDescendants = true
        _scroll.Parent = rightPane

        _content = UiLib.Frame({
                Size = UDim2.fromOffset(self:_contentWidth(), 400),
                BackgroundTransparency = 1,
                Parent = _scroll,
        })

        -- Playhead overlay spans ruler + canvas (parented above scroll).
        _playhead = UiLib.Frame({
                Size = UDim2.new(0, 2, 1, 0),
                BackgroundColor3 = "Playhead",
                BorderSizePixel = 0,
                ZIndex = 20,
                Parent = rightPane,
        })
        local headCap = UiLib.Frame({
                Size = UDim2.new(0, 11, 0, 8),
                AnchorPoint = Vector2.new(0.5, 0),
                Position = UDim2.new(0, 0, 0, 0),
                BackgroundColor3 = "Playhead",
                BorderSizePixel = 0,
                ZIndex = 21,
                Parent = _playhead,
                CornerRadius = 2,
        })
        _ = headCap

        -- Marquee overlay
        _marquee = UiLib.Frame({
                Size = UDim2.fromOffset(0, 0),
                BackgroundColor3 = "SelectionSoft",
                BackgroundTransparency = 0.6,
                BorderSizePixel = 0,
                ZIndex = 30,
                Visible = false,
                Parent = _content,
        })

        self:RefreshTracks()
        Timeline._connectInput()
        Timeline:_paintRulerTicks()
        Timeline:_paintPlayhead()

        -- Canvas scroll drives both ruler ticks and playhead visibility.
        _maid:GiveTask(_scroll:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
                Timeline:_paintRulerTicks()
                Timeline:_paintPlayhead()
        end))
        -- Escape hatch for gestures whose release happened outside the widget
        -- window (no InputEnded is delivered there): reset when the pointer
        -- leaves the widget surface or the dock closes.
        local widgetRoot = _services.Widget ~= nil and _services.Widget.Root or nil
        if widgetRoot ~= nil then
                _maid:GiveTask(widgetRoot.MouseLeave:Connect(function()
                        Timeline._resetGestures()
                end))
        end
end

-- ============================================================ coordinates

function Timeline:GetView()
        local span = math.max(0.1, _scroll.AbsoluteSize.X / _pxPerSec)
        return { Start = _scroll.CanvasPosition.X / _pxPerSec, Span = span }
end

function Timeline:TimeToPixel(t)
        return t * _pxPerSec
end

function Timeline:PixelToTime(contentX)
        return math.clamp(contentX / _pxPerSec, 0, _services.Engine.Length)
end

--- Cursor-anchored zoom (Rule 2): keep the time under the cursor fixed.
function Timeline:SetZoom(newPxPerSec, anchorContentX)
        newPxPerSec = math.clamp(newPxPerSec, Config.MIN_PX_PER_SEC, Config.MAX_PX_PER_SEC)
        if newPxPerSec == _pxPerSec then
                return
        end
        local anchorTime = (anchorContentX or 0) / _pxPerSec
        _pxPerSec = newPxPerSec

        _content.Size = UDim2.fromOffset(self:_contentWidth(), math.max(400, _content.AbsoluteSize.Y))
        Timeline._repaintAll()

        -- Anchor: cursor content x stays at the same absolute viewport x.
        local viewportX = anchorContentX - _scroll.CanvasPosition.X
        _scroll.CanvasPosition = Vector2.new(
                math.max(0, anchorTime * _pxPerSec - viewportX),
                _scroll.CanvasPosition.Y
        )
end

function Timeline:_contentWidth()
        local engine = _services.Engine
        local width = engine.Length * _pxPerSec + 400
        return math.max(width, 800)
end

function Timeline:GetCanvas()
        return _content
end

-- ============================================================= rendering

function Timeline:RefreshTracks()
        Timeline._repaintAll()
end

function Timeline._repaintAll()
        if _content == nil or _services == nil then
                return
        end
        for _, child in ipairs(_content:GetChildren()) do
                if child ~= _marquee and child.Name ~= "ExpGridLayer" then
                        child:Destroy()
                end
        end
        -- left-panel rows mirror the right-pane layout 1:1; stale rows would
        -- accumulate after every add/remove/reorder, so clear them too.
        if _leftScroll ~= nil then
                for _, child in ipairs(_leftScroll:GetChildren()) do
                        child:Destroy()
                end
        end
        -- grid layer is rebuilt by _repaintRuler
        table.clear(_rowY)
        table.clear(_keyFrames)

        local UiLib = _services.UiLib
        local engine = _services.Engine
        local y = 0
        local rowIndex = 0

        local groups = engine:GetGroupedTracks()
        local gridLayer = _content:FindFirstChild("ExpGridLayer")

        for _, group in ipairs(groups) do
                -- group header
                local collapsed = Timeline._isCollapsed(group.Name)
                local headerRow = UiLib.Frame({
                        Name = "GroupHeader",
                        Size = UDim2.new(1, 0, 0, Config.GROUP_HEADER_HEIGHT),
                        Position = UDim2.new(0, 0, 0, y),
                        BackgroundColor3 = "GroupHeader",
                        BorderSizePixel = 0,
                        Parent = _content,
                        LayoutOrder = y,
                })
                local chevron = UiLib.Label(collapsed and Icons.Get("Chevron") or Icons.Get("ChevronDown"), {
                        Size = UDim2.new(0, 14, 1, 0),
                        TextSize = 10,
                        TextColor3 = "SubText",
                        Parent = headerRow,
                })
                _ = chevron
                UiLib.Label(group.Name .. " (" .. tostring(#group.Tracks) .. ")", {
                        Position = UDim2.new(0, 18, 0, 0),
                        Size = UDim2.new(1, -18, 1, 0),
                        TextSize = 11,
                        FontWeight = "Bold",
                        TextColor3 = "SubText",
                        TextXAlignment = Enum.TextXAlignment.Left,
                        Parent = headerRow,
                })
                headerRow.InputBegan:Connect(function(input)
                        if input.UserInputType == Enum.UserInputType.MouseButton1 then
                                Timeline._toggleCollapse(group.Name)
                                Timeline._repaintAll()
                        end
                end)
                y += Config.GROUP_HEADER_HEIGHT

                if not collapsed then
                        for _, track in ipairs(group.Tracks) do
                                rowIndex += 1
                                local bgColor = (rowIndex % 2 == 0) and "TrackRow" or "TrackRowAlt"
                                local rowBg = UiLib.Frame({
                                        Name = "Row",
                                        Size = UDim2.new(1, 0, 0, Config.ROW_HEIGHT),
                                        Position = UDim2.new(0, 0, 0, y),
                                        BackgroundColor3 = bgColor,
                                        BorderSizePixel = 0,
                                        Parent = _content,
                                        LayoutOrder = y,
                                })
                                _rowY[track.Id] = { Y0 = y, Y1 = y + Config.ROW_HEIGHT }

                                -- key diamonds
                                Timeline._paintTrackKeys(track, rowBg, y)

                                rowBg.InputBegan:Connect(function(input)
                                        if input.UserInputType == Enum.UserInputType.MouseButton1 and not _pressConsumed then
                                                Timeline._selectTrackRow(track)
                                        end
                                end)

                                y += Config.ROW_HEIGHT
                                -- left panel row (parallel y-sync)
                                Timeline._paintLeftRow(track, group, rowIndex)
                        end
                end
        end

        if #groups == 0 then
                UiLib.Label(_services.L.Get("NoTracks"), {
                        Position = UDim2.new(0, 8, 0, 8),
                        Size = UDim2.new(1, -16, 0, 40),
                        TextSize = 13,
                        TextColor3 = "SubText",
                        TextXAlignment = Enum.TextXAlignment.Left,
                        TextWrapped = true,
                        Parent = _content,
                })
        end

        _content.Size = UDim2.fromOffset(Timeline:_contentWidth(), math.max(400, y + 60))
        _scroll.CanvasSize = UDim2.fromOffset(Timeline:_contentWidth(), math.max(400, y + 60))
        _leftScroll.CanvasSize = UDim2.fromOffset(0, math.max(400, y + 60))
        _ = gridLayer

        Timeline._repaintSelection()
        Timeline._paintRulerTicks()
        Timeline._paintPlayhead()
end

function Timeline._isCollapsed(name)
        return Timeline._collapsed == nil and false or Timeline._collapsed[name] == true
end

Timeline._collapsed = {}

function Timeline._toggleCollapse(name)
        Timeline._collapsed[name] = not Timeline._collapsed[name]
end

-- left panel rows: name, kind chip, eye toggle
function Timeline._paintLeftRow(track, group, rowIndex)
        local UiLib = _services.UiLib
        local y0 = _rowY[track.Id] ~= nil and _rowY[track.Id].Y0 or (rowIndex * Config.ROW_HEIGHT)

        local row = UiLib.Frame({
                Name = "LeftRow",
                Size = UDim2.new(1, -4, 0, Config.ROW_HEIGHT),
                Position = UDim2.new(0, 2, 0, y0),
                BackgroundTransparency = 1,
                Parent = _leftScroll,
                LayoutOrder = rowIndex,
        })

        local kindMeta = Config.TRACK_KINDS[track.Kind]
        UiLib.Frame({
                Size = UDim2.new(0, 3, 1, 0),
                BackgroundColor3 = track.Color or (kindMeta and kindMeta.Color) or Color3.new(1, 1, 1),
                BorderSizePixel = 0,
                Parent = row,
        })

        local nameLabel = UiLib.Label(track.RigTarget or track.Name, {
                Position = UDim2.new(0, 8, 0, 0),
                Size = UDim2.new(1, -40, 1, 0),
                TextSize = 12,
                TextColor3 = track.Enabled and "Text" or "DisabledText",
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
                Parent = row,
        })
        _ = nameLabel

        local eye = UiLib.IconButton(track.Enabled and "Eye" or "EyeOff", {
                Size = UDim2.new(0, 18, 1, 0),
                Position = UDim2.new(1, -20, 0, 0),
                BackgroundColorTransparency = 1,
                TextSize = 12,
                TextColor3 = "SubText",
                Parent = row,
        })
        eye.Activated:Connect(function()
                track:SetEnabled(not track.Enabled)
                eye.Text = Icons.Get(track.Enabled and "Eye" or "EyeOff")
                _services.Engine.KeysChanged:Fire(track)
        end)

        row.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 then
                        Timeline._selectTrackRow(track)
                elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
                        Timeline._trackContextMenu(track, input)
                end
        end)
end

-- draw the keyframe diamonds of one track into its canvas row
function Timeline._paintTrackKeys(track, rowBg, y0)
        local UiLib = _services.UiLib
        for _, key in ipairs(track:GetKeys()) do
                local x = key.Time * _pxPerSec
                local diamond = UiLib.Frame({
                        Name = "Key",
                        Size = UDim2.fromOffset(9, 9),
                        AnchorPoint = Vector2.new(0.5, 0.5),
                        Position = UDim2.new(0, x, 0, Config.ROW_HEIGHT / 2),
                        BackgroundColor3 = "Keyframe",
                        Rotation = 45,
                        BorderSizePixel = 0,
                        ZIndex = 5,
                        Parent = rowBg,
                })
                _keyFrames[diamond] = { Track = track, Key = key }
                Timeline._bindKeyInput(diamond, track, key, rowBg)
                _ = y0
        end
end

function Timeline:_repaintTrackKeys(track)
        if track == nil or track.Id == nil then
                Timeline._repaintAll()
                return
        end
        local trackId = track.Id
        local bounds = _rowY[trackId]
        if bounds == nil then
                Timeline._repaintAll()
                return
        end
        -- find existing row frame for the track (Row positioned at bounds.Y0)
        for _, child in ipairs(_content:GetChildren()) do
                if child.Name == "Row" and math.abs(child.Position.Y.Offset - bounds.Y0) < 1 then
                        for _, grandchild in ipairs(child:GetChildren()) do
                                if grandchild.Name == "Key" then
                                        _keyFrames[grandchild] = nil
                                        grandchild:Destroy()
                                end
                        end
                        Timeline._paintTrackKeys(track, child, bounds.Y0)
                        Timeline._repaintSelection()
                        return
                end
        end
        Timeline._repaintAll()
end

function Timeline:_repaintSelection()
        for frame, data in pairs(_keyFrames) do
                local selected = _services.Engine:IsSelected(data.Track.Id, data.Key.Id)
                frame.BackgroundColor3 = selected and _services.Theme:Get("KeyframeSelected") or _services.Theme:Get("Keyframe")
                local stroke = frame:FindFirstChildOfClass("UIStroke")
                if selected then
                        if stroke == nil then
                                stroke = Instance.new("UIStroke")
                                stroke.Color = _services.Theme:Get("Text")
                                stroke.Thickness = 1
                                stroke.Parent = frame
                        end
                        stroke.Transparency = 0
                elseif stroke ~= nil then
                        stroke.Transparency = 1
                end
        end
end

-- paint time ruler ticks (adaptive density)
local TICK_STEPS = { 1 / 30, 0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300 }

function Timeline:_pickTickStep()
        for _, step in ipairs(TICK_STEPS) do
                if step * _pxPerSec >= 80 then
                        return step
                end
        end
        return TICK_STEPS[#TICK_STEPS]
end

function Timeline:_paintRulerTicks()
        if _ruler == nil then
                return
        end
        for _, child in ipairs(_ruler:GetChildren()) do
                child:Destroy()
        end
        local step = Timeline._pickTickStep()
        local minor = step / 4
        local viewStart = _scroll.CanvasPosition.X / _pxPerSec
        local viewEnd = viewStart + _scroll.AbsoluteSize.X / _pxPerSec
        local length = _services.Engine.Length

        -- grid layer inside content
        local gridLayer = _content:FindFirstChild("ExpGridLayer")
        if gridLayer == nil then
                gridLayer = Instance.new("Frame")
                gridLayer.Name = "ExpGridLayer"
                gridLayer.BackgroundTransparency = 1
                gridLayer.Size = UDim2.new(1, 0, 1, 0)
                gridLayer.Parent = _content
        else
                for _, child in ipairs(gridLayer:GetChildren()) do
                        child:Destroy()
                end
        end

        local t = math.floor(viewStart / minor) * minor
        while t <= math.min(viewEnd + minor, length + minor) do
                local x = t * _pxPerSec - _scroll.CanvasPosition.X
                local isMajor = math.abs(t / step - math.floor(t / step)) < 1e-6
                if x >= -1 then
                        local line = Instance.new("Frame")
                        line.Size = UDim2.new(0, 1, 0, isMajor and Config.RULER_HEIGHT or 8)
                        line.Position = UDim2.new(0, x, 0, isMajor and 0 or Config.RULER_HEIGHT - 8)
                        line.BackgroundColor3 = _services.Theme:Get("GridStrong")
                        line.BackgroundTransparency = isMajor and 0.35 or 0.8
                        line.BorderSizePixel = 0
                        line.Parent = _ruler

                        if isMajor then
                                local label = Instance.new("TextLabel")
                                label.Size = UDim2.new(0, 64, 0, 12)
                                label.Position = UDim2.new(0, x + 3, 0, 1)
                                label.BackgroundTransparency = 1
                                label.Text = Util.FormatTime(t)
                                label.TextColor3 = _services.Theme:Get("SubText")
                                label.TextSize = 10
                                label.TextXAlignment = Enum.TextXAlignment.Left
                                label.Parent = _ruler
                        end

                        -- canvas vertical grid line
                        local gridLine = Instance.new("Frame")
                        gridLine.Size = UDim2.new(0, 1, 1, 0)
                        gridLine.Position = UDim2.new(0, t * _pxPerSec, 0, 0)
                        gridLine.BackgroundColor3 = _services.Theme:Get("Grid")
                        gridLine.BackgroundTransparency = isMajor and 0.92 or 0.965
                        gridLine.BorderSizePixel = 0
                        gridLine.ZIndex = 1
                        gridLine.Parent = gridLayer
                end
                t += minor
                if minor <= 0 then
                        break
                end
        end

        -- markers row
        for index, marker in ipairs(_services.Engine:GetMarkers()) do
                local x = marker.Time * _pxPerSec - _scroll.CanvasPosition.X
                if x >= -10 and x <= _ruler.AbsoluteSize.X + 10 then
                        local flag = Instance.new("Frame")
                        flag.Size = UDim2.new(0, 3, 0, Config.RULER_HEIGHT)
                        flag.Position = UDim2.new(0, x, 0, 0)
                        flag.BackgroundColor3 = _services.Theme:Get("Marker")
                        flag.BorderSizePixel = 0
                        flag.Parent = _ruler
                        local markerLabel = Instance.new("TextLabel")
                        markerLabel.Size = UDim2.new(0, 120, 0, 12)
                        markerLabel.Position = UDim2.new(0, x + 5, 0, 12)
                        markerLabel.BackgroundTransparency = 1
                        markerLabel.Text = marker.Name
                        markerLabel.TextColor3 = _services.Theme:Get("Marker")
                        markerLabel.TextSize = 9
                        markerLabel.TextXAlignment = Enum.TextXAlignment.Left
                        markerLabel.Parent = flag
                        _ = markerLabel
                end
                _ = index
        end
end

Timeline._repaintRuler = Timeline._paintRulerTicks

function Timeline:_paintPlayhead()
        if _playhead == nil or _services == nil then
                return
        end
        local x = _services.Engine.Playhead * _pxPerSec - _scroll.CanvasPosition.X
        _playhead.Position = UDim2.new(0, x, 0, 0)
        local visible = x >= -12 and x <= (_scroll.AbsoluteSize.X + _scroll.Parent.AbsoluteSize.X)
        _playhead.Visible = visible
end

function Timeline._selectTrackRow(track)
        if track.Kind == "Motor" or track.Kind == "Bone" then
                if _services.RigPanel ~= nil then
                        _services.RigPanel:SelectJoint(track.RigTarget and ((track.Kind == "Motor" and "M:" or "B:") .. track.RigTarget) or nil)
                end
        end
end

-- ================================================================ input
-- [Rule 2] all gestures claim through the widget input hub.

--- Drop every transient gesture. Needed when the release happens outside
--- the widget window (no InputEnded is delivered there) or when the dock
--- closes mid-drag; otherwise scrub/marquee/key-drag state would strand.
function Timeline._resetGestures()
        _scrub = nil
        _pan = nil
        _keyDrag = nil
        _marqueeDrag = nil
        _pressConsumed = false
        if _marquee ~= nil then
                _marquee.Visible = false
        end
end

function Timeline._inputPositionToContentX(input)
        return input.Position.X - _content.AbsolutePosition.X
end

function Timeline._inputPositionToContentY(input)
        return input.Position.Y - _content.AbsolutePosition.Y
end

-- NOTE: dot-defined on purpose — the call sites pass all four arguments
-- positionally (a colon definition would shift diamond into self).
function Timeline._bindKeyInput(diamond, track, key, rowBg)
        diamond.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 then
                        _pressConsumed = true
                        local engine = _services.Engine
                        local ctrl = input:IsModifierKeyDown(Enum.ModifierKey.Ctrl)
                        engine:SelectKey(track.Id, key.Id, ctrl)
                        _keyDrag = {
                                Track = track,
                                Key = key,
                                StartX = input.Position.X,
                                LastX = input.Position.X,
                        }
                elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
                        _pressConsumed = true
                        local ctrl = input:IsModifierKeyDown(Enum.ModifierKey.Ctrl)
                        if not _services.Engine:IsSelected(track.Id, key.Id) then
                                _services.Engine:SelectKey(track.Id, key.Id, ctrl)
                        end
                        Timeline._keyContextMenu(track, key, input)
                end
        end)
        _ = rowBg
end

function Timeline:_connectInput()
        local unbind = _services.Widget:BindInput({
                OnInputBegan = function(input)
                        return Timeline._onInputBegan(input)
                end,
                OnInputChanged = function(input)
                        return Timeline._onInputChanged(input)
                end,
                OnInputEnded = function(input)
                        return Timeline._onInputEnded(input)
                end,
                OnWheelForward = function(input)
                        -- Only claim when the cursor is over the timeline's
                        -- own pane; otherwise later panels (Graph) get the hub
                        -- wheel event (dispatch order = registration order).
                        return Timeline._wheelZoom(input, 1)
                end,
                OnWheelBackward = function(input)
                        return Timeline._wheelZoom(input, -1)
                end,
        })
        _maid:GiveTask(unbind)
end

local function overRightPane(input)
        if _scroll == nil then
                return false
        end
        local pos = input.Position
        local pane = _scroll.Parent
        -- rightPane.AbsolutePosition already includes TRACK_PANEL_WIDTH;
        -- adding it again would dead-zone the left strip of the right pane.
        return pos.X >= pane.AbsolutePosition.X
                and pos.X <= pane.AbsolutePosition.X + pane.AbsoluteSize.X
                and pos.Y >= pane.AbsolutePosition.Y
                and pos.Y <= pane.AbsolutePosition.Y + pane.AbsoluteSize.Y
end

function Timeline._onInputBegan(input)
        local t = input.UserInputType
        if not overRightPane(input) then
                return false
        end

        if t == Enum.UserInputType.MouseButton1 then
                _pressConsumed = false
                local withinRuler = input.Position.Y <= _ruler.AbsolutePosition.Y + _ruler.AbsoluteSize.Y
                        and input.Position.Y >= _ruler.AbsolutePosition.Y
                if withinRuler then
                        _scrub = true
                        _services.Engine:SetPlayhead(Timeline._cursorTime(input))
                        return true
                end
                -- canvas press: begin marquee unless a key claimed the press
                task.defer(function()
                        if not _pressConsumed and _marqueeDrag == nil and _keyDrag == nil then
                                _marqueeDrag = {
                                        StartX = Timeline._inputPositionToContentX(input),
                                        StartY = Timeline._inputPositionToContentY(input),
                                }
                                _marquee.Visible = true
                                _marquee.Position = UDim2.new(0, _marqueeDrag.StartX, 0, _marqueeDrag.StartY)
                                _marquee.Size = UDim2.fromOffset(0, 0)
                        end
                end)
                return true
        elseif t == Enum.UserInputType.MouseButton3 then
                _pan = { StartPos = Vector2.new(input.Position.X, input.Position.Y), StartCanvas = _scroll.CanvasPosition }
                return true
        end
        return false
end

function Timeline._onInputChanged(input)
        if _scrub and input.UserInputType == Enum.UserInputType.MouseMovement then
                _services.Engine:SetPlayhead(Timeline._cursorTime(input))
                return true
        end

        if _pan ~= nil and input.UserInputType == Enum.UserInputType.MouseMovement then
                local dx = input.Position.X - _pan.StartPos.X
                local dy = input.Position.Y - _pan.StartPos.Y
                _scroll.CanvasPosition = Vector2.new(
                        math.max(0, _pan.StartCanvas.X - dx),
                        math.max(0, _pan.StartCanvas.Y - dy)
                )
                return true
        end

        if _keyDrag ~= nil and input.UserInputType == Enum.UserInputType.MouseMovement then
                local dx = input.Position.X - _keyDrag.LastX
                _keyDrag.LastX = input.Position.X
                if math.abs(dx) >= 1 then
                        _services.Engine:MoveSelectedKeysWithUndo(dx / _pxPerSec)
                end
                return true
        end

        if _marqueeDrag ~= nil and input.UserInputType == Enum.UserInputType.MouseMovement then
                local x = Timeline._inputPositionToContentX(input)
                local y = Timeline._inputPositionToContentY(input)
                local x0 = math.min(x, _marqueeDrag.StartX)
                local y0 = math.min(y, _marqueeDrag.StartY)
                _marquee.Position = UDim2.new(0, x0, 0, y0)
                _marquee.Size = UDim2.new(0, math.abs(x - _marqueeDrag.StartX), 0, math.abs(y - _marqueeDrag.StartY))
                return true
        end

        return false
end

function Timeline._onInputEnded(input)
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 then
                if _scrub then
                        _scrub = nil
                        return true
                end
                if _keyDrag ~= nil then
                        _keyDrag = nil
                        _pressConsumed = false
                        return true
                end
                if _marqueeDrag ~= nil then
                        Timeline._finishMarquee()
                        return true
                end
                _pressConsumed = false
        elseif t == Enum.UserInputType.MouseButton2 then
                -- Right-clicking a key sets _pressConsumed too; release must
                -- clear it or the next left-click on a row would be swallowed
                -- (row handlers run before this hub resets the flag).
                _pressConsumed = false
        elseif t == Enum.UserInputType.MouseButton3 and _pan ~= nil then
                _pan = nil
                return true
        end
        return false
end

function Timeline._wheelZoom(input, direction)
        if not overRightPane(input) then
                return false
        end
        local contentX = Timeline._inputPositionToContentX(input)
        local factor = direction > 0 and Config.ZOOM_STEP or 1 / Config.ZOOM_STEP
        Timeline:SetZoom(_pxPerSec * factor, contentX)
        return true
end

function Timeline._cursorTime(input)
        local contentX = Timeline._inputPositionToContentX(input)
        return Timeline.PixelToTime(Timeline, contentX)
end

function Timeline._finishMarquee()
        _marquee.Visible = false
        local engine = _services.Engine
        local x0 = math.min(_marqueeDrag.StartX, _marquee.Position.X.Offset)
        local x1 = x0 + _marquee.Size.X.Offset
        local y0 = math.min(_marqueeDrag.StartY, _marquee.Position.Y.Offset)
        local y1 = y0 + _marquee.Size.Y.Offset
        _marqueeDrag = nil

        local t0 = Timeline.PixelToTime(Timeline, x0)
        local t1 = Timeline.PixelToTime(Timeline, x1)
        local additive = false

        for trackId, bounds in pairs(_rowY) do
                if bounds.Y1 > y0 and bounds.Y0 < y1 then
                        local track = engine:TrackById(trackId)
                        if track ~= nil then
                                for _, key in ipairs(track:KeysInWindow(math.min(t0, t1), math.max(t0, t1))) do
                                        if not engine:IsSelected(track.Id, key.Id) then
                                                table.insert(engine.Selected, { TrackId = track.Id, KeyId = key.Id })
                                                additive = true
                                        end
                                end
                        end
                end
        end
        if additive then
                engine.SelectionChanged:Fire()
        end
end

-- ========================================================== context menus

--- transient anchor for context popups at cursor position
local function popupAt(input, items)
        local anchor = Instance.new("Frame")
        anchor.BackgroundTransparency = 1
        anchor.Size = UDim2.fromOffset(2, 2)
        anchor.Position = UDim2.fromOffset(
                input.Position.X - _services.Widget.Root.AbsolutePosition.X,
                input.Position.Y - _services.Widget.Root.AbsolutePosition.Y
        )
        anchor.Parent = _services.Widget.Root
        local popup = _services.UiLib.Popup(_services.Widget.Root, anchor, items)
        task.delay(0.1, function()
                if anchor.Parent ~= nil then
                        anchor:Destroy()
                end
        end)
        return popup
end

function Timeline._keyContextMenu(track, key, input)
        local L = _services.L
        local items = {
                { Text = L.Get("SetKeyTime") .. " = " .. Util.FormatTime(_services.Engine.Playhead), OnClick = function()
                        _services.Engine:SetKeyTimeWithUndo(key, _services.Engine.Playhead)
                end },
                { Text = L.Get("DuplicateKey"), OnClick = function()
                        _services.Engine:DuplicateSelectedWithUndo()
                end },
                { Text = L.Get("ContextMenuCopy"), OnClick = function()
                        Timeline._copySelection()
                end },
                { Text = L.Get("ContextMenuDelete"), OnClick = function()
                        _services.Engine:DeleteSelectedWithUndo()
                end, Danger = true },
        }
        popupAt(input, items)
end

function Timeline._trackContextMenu(track, input)
        local L = _services.L
        local items = {
                { Text = L.Get("ContextMenuAddMarker"), OnClick = function()
                        _services.Engine:AddMarker(_services.Engine.Playhead, track.Name)
                end },
                { Text = L.Get("DeleteTrack"), OnClick = function()
                        _services.Engine:RemoveTrackWithUndo(track)
                end, Danger = true },
        }
        popupAt(input, items)
end

-- keep deserialization local (avoid a module cycle with KeyframeModel)
local function KeyframeValue(serialized)
        local KeyframeModel = require(script.Parent.Parent.Animation.KeyframeModel)
        return KeyframeModel.DeserializeValue(serialized.Value)
end

function Timeline._copySelection()
        local selected = _services.Engine:GetSelectedKeys()
        if #selected == 0 then
                return
        end
        local minTime = math.huge
        local entries = {}
        for _, item in ipairs(selected) do
                minTime = math.min(minTime, item.Key.Time)
                table.insert(entries, {
                        Kind = item.Track.Kind,
                        TargetPath = item.Track.TargetPath,
                        Property = item.Track.Property,
                        RigTarget = item.Track.RigTarget,
                        Serialized = item.Key:Serialize(),
                })
        end
        _clip = { Time0 = minTime, Keys = entries }
end

function Timeline:PasteKeys()
        if _clip == nil or #_clip.Keys == 0 then
                return
        end
        local engine = _services.Engine
        local playhead = engine.Playhead
        for _, entry in ipairs(_clip.Keys) do
                local track = engine:FindTrack(function(t)
                        return t.Kind == entry.Kind
                                and t.TargetPath == entry.TargetPath
                                and t.Property == entry.Property
                                and t.RigTarget == entry.RigTarget
                end)
                if track ~= nil then
                        local newTime = math.clamp(playhead + (entry.Serialized.Time - _clip.Time0), 0, engine.Length)
                        engine:AddKeyWithUndo(track, newTime, KeyframeValue(entry.Serialized), entry.Serialized)
                end
        end
end

Timeline.AddMarkerAtPlayhead = function(name)
        _services.Engine:AddMarker(_services.Engine.Playhead, name)
end

Timeline.CopySelection = Timeline._copySelection

return Timeline
