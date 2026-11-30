--[[
    ExpAnimator Studio — WidgetManager
    ------------------------------------------------------------------
    Owner of Section 1, Rules 2 + 4.

    RULE 2 — input routing: UserInputService does NOT reliably capture
    keyboard/mouse inside a DockWidgetPluginGui, so every widget-surface
    event (timeline zoom/pan/scrub/marquee, shortcuts) is connected
    directly to the widget's root GuiObject (InputBegan / InputChanged /
    InputEnded / MouseWheelForward / MouseWheelBackward). Global Studio
    shortcuts live in MainPlugin via plugin:CreatePluginAction.

    RULE 4 — sound preview: Sounds under Workspace/SoundService are
    silent in Edit Mode and PlayLocalSound cannot be paused/scrubbed.
    Sounds parented inside the DockWidgetPluginGui CAN be played,
    paused, stopped, volume/speed-adjusted and seeked (TimePosition) in
    Edit Mode — so the AudioController clones every preview sound into
    the hidden SoundLayer frame owned here.
    License: MIT (see repository root)
]]

local Maid = require(script.Parent.Parent.Core.Maid)
local Signal = require(script.Parent.Parent.Core.Signal)
local Config = require(script.Parent.Parent.Core.Config)

local WidgetManager = {}
WidgetManager.Name = "Widget"

WidgetManager.Widget = nil
WidgetManager.Root = nil
WidgetManager.SoundLayer = nil

WidgetManager.ThemeChanged = Signal.new()
WidgetManager.VisibilityChanged = Signal.new()

local _maid = Maid.new("WidgetManager")
local _inputHandlers = {} -- ordered: {OnInputBegan?, OnInputChanged?, OnInputEnded?, OnWheelForward?, OnWheelBackward?}
local _closeCleanups = {}
local _services = nil
local _pluginRef = nil
local _widget = nil
local _root = nil

-- ============================================================== lifecycle

function WidgetManager.Init(pluginRef, services)
        _pluginRef = pluginRef
        _services = services
end

function WidgetManager.Start()
        local info = DockWidgetPluginGuiInfo.new(
                Enum.InitialDockState.Float,
                false,  -- initial enabled state (hidden until first Toggle)
                false,  -- don't override previous enabled state
                Config.WIDGET_DEFAULT.X,
                Config.WIDGET_DEFAULT.Y,
                Config.WIDGET_MIN.X,
                Config.WIDGET_MIN.Y
        )

        -- [Rule 2] Prefer the modern async creator; fall back to the deprecated
        -- sync call transparently on older Studio builds. pcall guards the yield.
        local widget
        local okAsync = pcall(function()
                if _pluginRef.CreateDockWidgetPluginGuiAsync then
                        widget = _pluginRef:CreateDockWidgetPluginGuiAsync(Config.WIDGET_ID, info)
                end
        end)
        if not okAsync or widget == nil then
                widget = _pluginRef:CreateDockWidgetPluginGui(Config.WIDGET_ID, info)
        end

        widget.Name = "ExpAnimatorStudio"
        widget.Title = Config.WIDGET_TITLE
        widget:BindToClose(function()
                for _, fn in ipairs(_closeCleanups) do
                        pcall(fn)
                end
        end)

        _widget = widget
        WidgetManager.Widget = widget

        -- Root GuiObject — ALL widget-surface input connects here (Rule 2).
        local root = Instance.new("Frame")
        root.Name = "Root"
        root.Size = UDim2.fromScale(1, 1)
        root.BackgroundTransparency = 1
        root.ClipsDescendants = true
        root.Parent = widget
        _root = root
        WidgetManager.Root = root

        -- [Rule 4] Hidden container for Edit-Mode preview sound clones.
        local soundLayer = Instance.new("Frame")
        soundLayer.Name = Config.SOUND_LAYER_NAME
        soundLayer.Visible = false
        soundLayer.Size = UDim2.fromScale(0, 0)
        soundLayer.BackgroundTransparency = 1
        soundLayer.Parent = root
        WidgetManager.SoundLayer = soundLayer

        _connectInput()

        _maid:GiveTask(widget:GetPropertyChangedSignal("Enabled"):Connect(function()
                WidgetManager.VisibilityChanged:Fire(widget.Enabled)
        end))
end

function WidgetManager.Destroy()
        for _, fn in ipairs(_closeCleanups) do
                pcall(fn)
        end
        table.clear(_closeCleanups)
        _maid:Clean()
        table.clear(_inputHandlers)
        if _widget ~= nil then
                pcall(function()
                        _widget:Destroy()
                end)
        end
        _widget = nil
        _root = nil
        WidgetManager.Widget = nil
        WidgetManager.Root = nil
        WidgetManager.SoundLayer = nil
        WidgetManager.ThemeChanged:Destroy()
        WidgetManager.VisibilityChanged:Destroy()
end

-- ============================================================== visibility

function WidgetManager.IsVisible()
        return _widget ~= nil and _widget.Enabled
end

function WidgetManager:Open()
        if _widget ~= nil then
                _widget.Enabled = true
        end
end

function WidgetManager:Close()
        if _widget ~= nil then
                _widget.Enabled = false
        end
end

function WidgetManager:Toggle()
        if _widget == nil then
                return
        end
        _widget.Enabled = not _widget.Enabled
end

--- Register cleanup run when the user closes the window (stop playback,
--- restore poses, silence preview sounds — Rule 3/4/6 hooks).
function WidgetManager:BindToCloseCleanup(fn)
        table.insert(_closeCleanups, fn)
end

-- ============================================================== input hub

local function dispatch(inputHandlers, methodName, ...)
        -- Snapshot: a handler may unregister itself or others mid-dispatch
        -- (popup dismissal unbinds through BindInput) — iterating the live
        -- table would skip the entry after a removal.
        local snapshot = table.clone(inputHandlers)
        for _, handlers in ipairs(snapshot) do
                local fn = handlers[methodName]
                if type(fn) == "function" then
                        local claimed = fn(...)
                        if claimed == true then
                                return true
                        end
                end
        end
        return false
end

--- GuiObject.MouseWheelForward/Backward fire with (x, y) numbers, NOT an
--- InputObject. Downstream handlers (Timeline/Graph zoom, over-pane tests)
--- are written against the InputObject shape, so wheel notifications are
--- normalized into a minimal InputObject-like table here at the hub.
function WidgetManager.WheelInput(x, y)
        -- Defensive: some Studio builds deliver a real InputObject instead of
        -- (x, y) numbers — pass it straight through in that case.
        if typeof(x) == "InputObject" then
                return x
        end
        return {
                Position = Vector3.new(x or 0, y or 0, 0),
                UserInputType = Enum.UserInputType.MouseWheel,
                KeyCode = Enum.KeyCode.Unknown,
        }
end

local function isTextInputActive()
        local ok, focused = pcall(function()
                return game:GetService("UserInputService"):GetFocusedTextBox()
        end)
        return ok and focused ~= nil
end

function _connectInput()
        if _root == nil then
                return
        end

        -- [Rule 2] Everything routes through the root GuiObject of the widget.
        _maid:GiveTask(_root.InputBegan:Connect(function(input)
                -- Ignore widget shortcuts while the user is typing in a field.
                if isTextInputActive() then
                        return
                end
                dispatch(_inputHandlers, "OnInputBegan", input)
        end))

        _maid:GiveTask(_root.InputChanged:Connect(function(input)
                dispatch(_inputHandlers, "OnInputChanged", input)
        end))

        _maid:GiveTask(_root.InputEnded:Connect(function(input)
                dispatch(_inputHandlers, "OnInputEnded", input)
        end))

        _maid:GiveTask(_root.MouseWheelForward:Connect(function(x, y)
                local input = WidgetManager.WheelInput(x, y)
                if not dispatch(_inputHandlers, "OnWheelForward", input) then
                        dispatch(_inputHandlers, "OnInputBegan", input)
                end
        end))

        _maid:GiveTask(_root.MouseWheelBackward:Connect(function(x, y)
                local input = WidgetManager.WheelInput(x, y)
                if not dispatch(_inputHandlers, "OnWheelBackward", input) then
                        dispatch(_inputHandlers, "OnInputBegan", input)
                end
        end))
end

--- handlers = {
---   OnInputBegan = (input) -> claimed? -- return true to stop the chain
---   OnInputChanged?, OnInputEnded?,
---   OnWheelForward?, OnWheelBackward?,
--- }
--- Returns a cleanup function that unregisters the handler.
function WidgetManager:BindInput(handlers)
        table.insert(_inputHandlers, handlers)
        return function()
                local index = nil
                for i, entry in ipairs(_inputHandlers) do
                        if entry == handlers then
                                index = i
                                break
                        end
                end
                if index ~= nil then
                        table.remove(_inputHandlers, index)
                end
        end
end

--- Convenience: widget-wide keyboard shortcut table { [Enum.KeyCode.X] = fn }.
--- Modifier-aware: fn receives (input, ctrlDown, shiftDown). Typing in a
--- TextBox never triggers shortcuts (Rule 2 friendliness).
function WidgetManager:BindShortcuts(shortcuts)
        return self:BindInput({
                OnInputBegan = function(input)
                        if input.UserInputType ~= Enum.UserInputType.Keyboard then
                                return false
                        end
                        if isTextInputActive() then
                                return false
                        end
                        local fn = shortcuts[input.KeyCode]
                        if fn ~= nil then
                                local ctrl = game:GetService("UserInputService"):IsKeyDown(Enum.KeyCode.LeftControl)
                                        or game:GetService("UserInputService"):IsKeyDown(Enum.KeyCode.RightControl)
                                local shift = game:GetService("UserInputService"):IsKeyDown(Enum.KeyCode.LeftShift)
                                        or game:GetService("UserInputService"):IsKeyDown(Enum.KeyCode.RightShift)
                                task.spawn(fn, input, ctrl, shift)
                                return true
                        end
                        return false
                end,
        })
end

function WidgetManager:CreatePluginMenu(id, title, icon)
        return _pluginRef:CreatePluginMenu(id, title, icon)
end

return WidgetManager
