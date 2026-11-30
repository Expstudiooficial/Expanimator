--[[
    ExpAnimator Studio — ToolbarUI
    ------------------------------------------------------------------
    The editor top bar: project IO, transport, loop/speed/length/fps,
    snap, graph toggle, viewport preview toggles and the Export dialog
    launcher. Pure view layer — every mutation goes through Engine /
    service APIs so undo coverage stays centralized (Section 1, Rule 6).
    License: MIT (see repository root)
]]

local Config = require(script.Parent.Parent.Core.Config)
local Icons = require(script.Parent.Parent.Core.Icons)
local Util = require(script.Parent.Parent.Core.Util)

local Toolbar = {}
Toolbar.Name = "Toolbar"

local _services = nil
local _root = nil
local _playButton = nil
local _undoButton = nil
local _redoButton = nil
local _loopButton = nil
local _timeLabel = nil
local _snapToggle = nil
local _graphButton = nil
local _previewButton = nil
local _frustumButton = nil
local _pathButton = nil
local _connections = {}

-- ============================================================== lifecycle

function Toolbar.Init(pluginRef, services)
        _services = services
end

function Toolbar.Start()
        -- Connections are tracked so :Destroy() can sever them (Rule 6).
        table.insert(_connections, _services.Engine.PlayingChanged:Connect(function(playing)
                Toolbar._paintPlayState(playing)
        end))
        table.insert(_connections, _services.Engine.PlayheadChanged:Connect(function(time)
                if _timeLabel ~= nil then
                        _timeLabel.Text = Util.FormatTime(time) .. " / " .. Util.FormatTime(_services.Engine.Length)
                end
        end))
        table.insert(_connections, _services.Engine.StateChanged:Connect(function()
                Toolbar._paintState()
        end))
        table.insert(_connections, _services.Engine.Undo.Changed:Connect(function(canUndo, canRedo)
                if _undoButton ~= nil then
                        _undoButton.TextTransparency = canUndo and 0 or 0.55
                end
                if _redoButton ~= nil then
                        _redoButton.TextTransparency = canRedo and 0 or 0.55
                end
        end))
end

function Toolbar:Build(parent)
        -- MainPlugin builds panels without an explicit parent; the widget root
        -- created by WidgetManager.Start is the contract location.
        if parent == nil and _services.Widget ~= nil then
                parent = _services.Widget.Root
        end
        _root = _services.UiLib.Frame({
                Size = UDim2.new(1, 0, 0, 34),
                BackgroundColor3 = "SecondBackground",
                Parent = parent,
                Padding = { Left = UDim.new(0, 6), Right = UDim.new(0, 6) },
                List = { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), VerticalAlignment = Enum.VerticalAlignment.Center },
        })

        -- ------------------------------------------------------- project IO
        _services.UiLib.IconButton("Open", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "Text",
                TextSize = 16,
                Parent = _root,
                OnClick = function()
                        _services.Projects.Load()
                end,
        })
        _services.UiLib.IconButton("Save", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "Text",
                TextSize = 16,
                Parent = _root,
                OnClick = function()
                        _services.Projects.Save()
                end,
        })
        _services.UiLib.IconButton("Export", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "Text",
                TextSize = 16,
                Parent = _root,
                OnClick = function()
                        _services.ExportDialog:Open()
                end,
        })
        _services.UiLib.Separator(_root)

        -- ------------------------------------------------------------ transport
        _undoButton = _services.UiLib.IconButton("Undo", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "Text",
                TextSize = 16,
                Parent = _root,
                OnClick = function()
                        if not _services.Engine.Undo:Undo() then
                                _services.ExportDialog:Toast(_services.L.Get("NothingToUndo"), "info")
                        end
                end,
        })
        _redoButton = _services.UiLib.IconButton("Redo", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "Text",
                TextSize = 16,
                Parent = _root,
                OnClick = function()
                        if not _services.Engine.Undo:Redo() then
                                _services.ExportDialog:Toast(_services.L.Get("NothingToRedo"), "info")
                        end
                end,
        })

        _playButton = _services.UiLib.IconButton("Play", {
                Size = UDim2.new(0, 30, 0, 26),
                BackgroundColor3 = "Accent",
                CornerRadius = 4,
                TextColor3 = "AccentText",
                TextSize = 14,
                Parent = _root,
                OnClick = function()
                        _services.Engine:TogglePlay()
                end,
        })
        _services.UiLib.IconButton("Stop", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "Text",
                TextSize = 15,
                Parent = _root,
                OnClick = function()
                        _services.Engine:Stop()
                end,
        })
        _loopButton = _services.UiLib.IconButton("Loop", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "Text",
                TextSize = 16,
                Parent = _root,
                OnClick = function()
                        _services.Engine:SetLoop(not _services.Engine.Loop)
                end,
        })

        local speedDropdown = _services.UiLib.Dropdown({
                Parent = _root,
                Width = 62,
                Value = "1x",
                Options = (function()
                        local out = {}
                        for _, speed in ipairs(Config.SPEED_CHOICES) do
                                table.insert(out, { Value = tostring(speed) .. "x", Text = tostring(speed) .. "x" })
                        end
                        return out
                end)(),
                OnChanged = function(value)
                        _services.Engine:SetSpeed(tonumber(string.match(value, "^(%d+%.?%d*)x") or 1))
                end,
        })

        -- ----------------------------------------------------------- time readout
        _timeLabel = _services.UiLib.Label("0:00.00 / " .. Util.FormatTime(_services.Engine.Length), {
                Size = UDim2.new(0, 120, 0, 26),
                TextSize = 14,
                FontWeight = "Mono",
                TextColor3 = "Text",
                Parent = _root,
        })

        _services.UiLib.Label(_services.L.Get("Length"), {
                Size = UDim2.new(0, 42, 0, 26),
                TextSize = 13,
                TextColor3 = "SubText",
                Parent = _root,
        })
        local lengthBox = _services.UiLib.NumberBox({
                Parent = _root,
                Value = _services.Engine.Length,
                Min = Config.MIN_LENGTH,
                Max = Config.MAX_LENGTH,
                Step = 0.5,
                Size = UDim2.new(0, 72, 0, 24),
                OnCommit = function(value)
                        _services.Engine:SetLength(value)
                end,
        })
        table.insert(_connections, _services.Engine.StateChanged:Connect(function()
                lengthBox.SetValue(_services.Engine.Length, true)
        end))

        _services.UiLib.Label(_services.L.Get("FPS"), {
                Size = UDim2.new(0, 28, 0, 26),
                TextSize = 13,
                TextColor3 = "SubText",
                Parent = _root,
        })
        _services.UiLib.NumberBox({
                Parent = _root,
                Value = _services.Engine.Fps,
                Min = 1,
                Max = 240,
                Step = 1,
                Precision = 0,
                Size = UDim2.new(0, 52, 0, 24),
                OnCommit = function(value)
                        _services.Engine:SetFps(value)
                end,
        })

        _snapToggle = _services.UiLib.Checkbox({
                Parent = _root,
                Checked = _services.Engine.Snap,
                Label = _services.L.Get("Snap"),
                OnChanged = function(checked)
                        _services.Engine:SetSnap(checked)
                end,
        })

        -- ------------------------------------------------------- viewport toggles
        _graphButton = _services.UiLib.Button(_services.L.Get("Graph"), {
                Size = UDim2.new(0, 56, 0, 24),
                TextSize = 13,
                Parent = _root,
                OnClick = function()
                        _services.Graph:SetVisible(not _services.Graph:IsVisible())
                end,
        })

        _previewButton = _services.UiLib.Button(_services.L.Get("CameraPreview"), {
                Size = UDim2.new(0, 104, 0, 24),
                TextSize = 13,
                Parent = _root,
                OnClick = function()
                        _services.Camera:EnablePreview(not _services.Camera:IsPreviewEnabled())
                end,
        })

        _frustumButton = _services.UiLib.IconButton("Frustum", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "Text",
                TextSize = 16,
                Parent = _root,
                OnClick = function()
                        _services.Frustum:SetVisible(not _services.Frustum:IsVisible())
                        Toolbar._paintState()
                end,
        })
        _pathButton = _services.UiLib.IconButton("Path", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "Text",
                TextSize = 16,
                Parent = _root,
                OnClick = function()
                        _services.MotionPath:SetVisible(not _services.MotionPath:IsVisible())
                        Toolbar._paintState()
                end,
        })

        local helpButton = _services.UiLib.IconButton("Info", {
                Size = UDim2.new(0, 26, 0, 26),
                BackgroundColorTransparency = 1,
                TextColor3 = "SubText",
                TextSize = 16,
                Parent = _root,
        })
        helpButton.Activated:Connect(function()
                _services.UiLib.Popup(_services.Widget.Root, helpButton, {
                        { Text = "Space — Play / Pause", Divider = false },
                        { Text = "K — Add Key To All Tracks" },
                        { Text = "← → — Step 1 Frame" },
                        { Text = "Ctrl+Z / Ctrl+Y — Undo / Redo" },
                        { Text = "Delete — Remove Selected Keys" },
                        { Text = "Home — Rewind" },
                })
        end)

        Toolbar._paintPlayState(_services.Engine.Playing)
        Toolbar._paintState()
        return _root
end

-- ============================================================== painting

function Toolbar._paintPlayState(playing)
        if _playButton == nil then
                return
        end
        _playButton.Text = Icons.Get(playing and "Pause" or "Play")
end

function Toolbar._paintState()
        local engine = _services.Engine
        if _loopButton ~= nil then
                _loopButton.TextColor3 = engine.Loop and _services.Theme:Get("Accent") or _services.Theme:Get("Text")
        end
        if _snapToggle ~= nil then
                _snapToggle.SetChecked(engine.Snap)
        end
        if _graphButton ~= nil then
                _graphButton.BackgroundColor3 = _services.Graph ~= nil and _services.Graph:IsVisible()
                        and _services.Theme:Get("Accent") or _services.Theme:Get("Button")
                _graphButton.TextColor3 = _services.Graph ~= nil and _services.Graph:IsVisible()
                        and _services.Theme:Get("AccentText") or _services.Theme:Get("ButtonText")
        end
        if _previewButton ~= nil then
                local active = _services.Camera ~= nil and _services.Camera:IsPreviewEnabled()
                _previewButton.BackgroundColor3 = active and _services.Theme:Get("Accent") or _services.Theme:Get("Button")
                _previewButton.TextColor3 = active and _services.Theme:Get("AccentText") or _services.Theme:Get("ButtonText")
        end
        if _frustumButton ~= nil then
                _frustumButton.TextColor3 = _services.Frustum ~= nil and _services.Frustum:IsVisible()
                        and _services.Theme:Get("Accent") or _services.Theme:Get("Text")
        end
        if _pathButton ~= nil then
                _pathButton.TextColor3 = _services.MotionPath ~= nil and _services.MotionPath:IsVisible()
                        and _services.Theme:Get("Accent") or _services.Theme:Get("Text")
        end
end

function Toolbar:Destroy()
        for _, conn in ipairs(_connections) do
                pcall(function()
                        conn:Disconnect()
                end)
        end
        table.clear(_connections)
        if _root ~= nil then
                _root:Destroy()
                _root = nil
        end
end

return Toolbar
