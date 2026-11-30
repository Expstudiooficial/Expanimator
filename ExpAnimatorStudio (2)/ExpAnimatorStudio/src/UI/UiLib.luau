--[[
    ExpAnimator Studio — UiLib
    ------------------------------------------------------------------
    Zero-dependency GUI factory. Every panel is built from these calls;
    theme tokens are bound automatically so Studio dark/light switches
    restyle the whole editor live. Continuous gestures (slider drags,
    popups) claim events through the WidgetManager input hub, honoring
    Section 1, Rule 2 (widget-surface input never touches UserInputService).
    License: MIT (see repository root)
]]

local Config = require(script.Parent.Parent.Core.Config)
local Icons = require(script.Parent.Parent.Core.Icons)
local Util = require(script.Parent.Parent.Core.Util)

local UiLib = {}
UiLib.Name = "UiLib"

local _services = nil
local _pluginRef = nil
local _maid = nil
local _fontRegular = Font.new(Enum.Font.SourceSans, Enum.FontWeight.Regular)
local _fontMedium = Font.new(Enum.Font.SourceSansSemibold, Enum.FontWeight.Medium)
local _fontBold = Font.new(Enum.Font.SourceSansBold, Enum.FontWeight.Bold)
local _fontMono = Font.new(Enum.Font.Code, Enum.FontWeight.Medium)

-- ============================================================== lifecycle

function UiLib.Init(pluginRef, services)
        _pluginRef = pluginRef
        _services = services
        local Maid = require(script.Parent.Parent.Core.Maid)
        _maid = Maid.new("UiLib")
end

function UiLib.Start() end

function UiLib.Destroy()
        if _maid ~= nil then
                _maid:Clean()
        end
end

-- ============================================================== primitives

--- Theme-aware property applier: a STRING value for a *Color3 property is
--- interpreted as a theme token and live-bound.
local THEME_PROPS = {
        BackgroundColor3 = true,
        TextColor3 = true,
        ImageColor3 = true,
        BorderColor3 = true,
        SelectionImageObjectColor = true,
}

function UiLib.applyProps(inst, props)
        for key, value in pairs(props) do
                if key ~= "Parent" and key ~= "CornerRadius" and key ~= "Stroke"
                        and key ~= "List" and key ~= "Padding" and key ~= "FontWeight" then
                        if THEME_PROPS[key] and type(value) == "string" then
                                _services.Theme:Bind(inst, key, value)
                        else
                                inst[key] = value
                        end
                end
        end

        if props.CornerRadius ~= nil then
                local corner = Instance.new("UICorner")
                corner.CornerRadius = typeof(props.CornerRadius) == "UDim"
                        and props.CornerRadius
                        or UDim.new(0, props.CornerRadius)
                corner.Parent = inst
        end

        if type(props.Stroke) == "table" then
                local stroke = Instance.new("UIStroke")
                if type(props.Stroke.Color) == "string" then
                        _services.Theme:Bind(stroke, "Color", props.Stroke.Color)
                elseif props.Stroke.Color ~= nil then
                        stroke.Color = props.Stroke.Color
                end
                stroke.Thickness = props.Stroke.Thickness or 1
                stroke.Transparency = props.Stroke.Transparency or 0
                stroke.ApplyStrokeMode = props.Stroke.Mode or Enum.ApplyStrokeMode.Border
                stroke.Parent = inst
        end

        if type(props.List) == "table" then
                local layout = Instance.new("UIListLayout")
                layout.FillDirection = props.List.FillDirection or Enum.FillDirection.Vertical
                layout.Padding = props.List.Padding or UDim.new(0, 2)
                layout.SortOrder = props.List.SortOrder or Enum.SortOrder.LayoutOrder
                layout.HorizontalAlignment = props.List.HorizontalAlignment or Enum.HorizontalAlignment.Left
                layout.VerticalAlignment = props.List.VerticalAlignment or Enum.VerticalAlignment.Top
                layout.Wraps = props.List.Wraps or false
                layout.Parent = inst
        end

        if type(props.Padding) == "table" then
                local padding = Instance.new("UIPadding")
                padding.PaddingTop = props.Padding.Top or UDim.new(0, 0)
                padding.PaddingBottom = props.Padding.Bottom or UDim.new(0, 0)
                padding.PaddingLeft = props.Padding.Left or UDim.new(0, 0)
                padding.PaddingRight = props.Padding.Right or UDim.new(0, 0)
                padding.Parent = inst
        elseif type(props.Padding) == "number" then
                local padding = Instance.new("UIPadding")
                padding.PaddingTop = UDim.new(0, props.Padding)
                padding.PaddingBottom = UDim.new(0, props.Padding)
                padding.PaddingLeft = UDim.new(0, props.Padding)
                padding.PaddingRight = UDim.new(0, props.Padding)
                padding.Parent = inst
        end

        if props.FontWeight == "Bold" then
                inst.FontFace = _fontBold
        elseif props.FontWeight == "Medium" then
                inst.FontFace = _fontMedium
        elseif props.FontWeight == "Mono" then
                inst.FontFace = _fontMono
        end

        if props.Parent ~= nil then
                inst.Parent = props.Parent
        end
        return inst
end

function UiLib.make(className, props, children)
        local inst = Instance.new(className)
        if children ~= nil then
                for _, child in ipairs(children) do
                        child.Parent = inst
                end
        end
        return UiLib.applyProps(inst, props or {})
end

function UiLib.Frame(props)
        return UiLib.make("Frame", props)
end

function UiLib.Label(text, props)
        props = props or {}
        props.Text = text
        props.FontWeight = props.FontWeight or "Medium"
        props.BackgroundTransparency = props.BackgroundTransparency or 1
        props.TextColor3 = props.TextColor3 or "Text"
        props.TextSize = props.TextSize or 14
        props.Font = nil
        local label = Instance.new("TextLabel")
        label.FontFace = _fontRegular
        return UiLib.applyProps(label, props)
end

function UiLib.Button(text, props)
        props = props or {}
        local button = Instance.new("TextButton")
        button.AutoButtonColor = true
        button.Text = text
        button.FontFace = _fontMedium
        button.TextSize = props.TextSize or 14
        props.Text = text
        props.FontWeight = props.FontWeight or "Medium"
        if props.Primary ~= nil then
                -- Meta key: consumed here, never forwarded to applyProps
                -- (it would be assigned as an Instance property and error).
                local primary = props.Primary
                props.Primary = nil
                if primary then
                        props.BackgroundColor3 = props.BackgroundColor3 or "Accent"
                        props.TextColor3 = props.TextColor3 or "AccentText"
                else
                        props.BackgroundColor3 = props.BackgroundColor3 or "Button"
                        props.TextColor3 = props.TextColor3 or "ButtonText"
                end
        else
                props.BackgroundColor3 = props.BackgroundColor3 or "Button"
                props.TextColor3 = props.TextColor3 or "ButtonText"
        end
        if props.OnClick ~= nil then
                local onClick = props.OnClick
                props.OnClick = nil
                button.Activated:Connect(onClick)
        end
        return UiLib.applyProps(button, props)
end

function UiLib.IconButton(iconName, props)
        props = props or {}
        props.Text = Icons.Get(iconName)
        props.FontWeight = props.FontWeight or "Bold"
        props.TextSize = props.TextSize or 14
        local button = Instance.new("TextButton")
        button.AutoButtonColor = true
        button.FontFace = _fontBold
        if props.OnClick ~= nil then
                local onClick = props.OnClick
                props.OnClick = nil
                button.Activated:Connect(onClick)
        end
        return UiLib.applyProps(button, props)
end

function UiLib.TextBox(props)
        props = props or {}
        -- Meta/callback keys must be stripped before applyProps: it assigns
        -- every remaining key as an Instance property, and TextBox has no
        -- Placeholder / OnChanged / OnCommit / ClearTextOnFocus members.
        local placeholder = props.Placeholder
        local clearOnFocus = props.ClearTextOnFocus ~= false
        local onChanged = props.OnChanged
        local onCommit = props.OnCommit
        props.Placeholder = nil
        props.ClearTextOnFocus = nil
        props.OnChanged = nil
        props.OnCommit = nil
        local box = Instance.new("TextBox")
        box.ClearTextOnFocus = clearOnFocus
        box.PlaceholderText = placeholder or ""
        box.PlaceholderColor3 = _services.Theme:Get("SubText")
        box.Text = props.Text or ""
        box.FontFace = _fontRegular
        box.TextSize = props.TextSize or 14
        box.TextXAlignment = props.TextXAlignment or Enum.TextXAlignment.Left
        box.BackgroundColor3 = _services.Theme:Get("InputBackground")
        box.TextColor3 = _services.Theme:Get("Text")
        box.Size = props.Size or UDim2.new(1, 0, 0, 24)
        _services.Theme:Bind(box, "BackgroundColor3", "InputBackground")
        _services.Theme:Bind(box, "TextColor3", "Text")

        if onChanged ~= nil then
                box:GetPropertyChangedSignal("Text"):Connect(function()
                        onChanged(box.Text)
                end)
        end
        if onCommit ~= nil then
                box.FocusLost:Connect(function(enterPressed)
                        if enterPressed then
                                onCommit(box.Text)
                        end
                end)
        end
        return UiLib.applyProps(box, props)
end

--- Numeric field with steppers on wheel (coalesced undo via UndoTag) and
--- typed commit on Enter.
function UiLib.NumberBox(props)
        props = props or {}
        local frame = UiLib.Frame({
                Size = props.Size or UDim2.new(1, 0, 0, 24),
                BackgroundColor3 = "InputBackground",
                CornerRadius = 3,
                Parent = props.Parent,
                LayoutOrder = props.LayoutOrder or 0,
        })

        local state = { Value = props.Value or 0 }
        local box = Instance.new("TextBox")
        box.Size = UDim2.new(1, -24, 1, 0)
        box.Position = UDim2.new(0, 22, 0, 0)
        box.BackgroundTransparency = 1
        box.FontFace = _fontMono
        box.TextSize = 14
        box.Text = Util.FormatNumber(state.Value, props.Precision or 2)
        box.TextXAlignment = Enum.TextXAlignment.Right
        box.ClearTextOnFocus = true
        box.TextColor3 = _services.Theme:Get("Text")
        box.Parent = frame
        _services.Theme:Bind(box, "TextColor3", "Text")

        local step = props.Step or 1
        local min = props.Min
        local max = props.Max

        local function clampValue(v)
                if min ~= nil then
                        v = math.max(min, v)
                end
                if max ~= nil then
                        v = math.min(max, v)
                end
                return v
        end

        local function commit(v, pushUndo)
                v = clampValue(v)
                if v == state.Value then
                        return
                end
                state.Value = v
                box.Text = Util.FormatNumber(v, props.Precision or 2)
                if props.OnCommit ~= nil then
                        props.OnCommit(v, pushUndo == true)
                end
        end

        local minus = UiLib.IconButton("Remove", {
                Size = UDim2.new(0, 20, 1, 0),
                Position = UDim2.new(0, 1, 0, 0),
                BackgroundColorTransparency = 1,
                TextColor3 = "SubText",
                TextSize = 12,
                Parent = frame,
        })
        minus.Activated:Connect(function()
                commit(state.Value - step, true)
        end)

        local plus = UiLib.IconButton("Add", {
                Size = UDim2.new(0, 20, 1, 0),
                Position = UDim2.new(1, -21, 0, 0),
                BackgroundColorTransparency = 1,
                TextColor3 = "SubText",
                TextSize = 12,
                Parent = frame,
        })
        plus.Activated:Connect(function()
                commit(state.Value + step, true)
        end)

        box.FocusLost:Connect(function(enterPressed)
                if not enterPressed then
                        box.Text = Util.FormatNumber(state.Value, props.Precision or 2)
                        return
                end
                local parsed = tonumber(box.Text)
                if parsed == nil then
                        box.Text = Util.FormatNumber(state.Value, props.Precision or 2)
                        return
                end
                commit(parsed, true)
        end)

        -- Wheel nudges while hovered (widget-surface event per Rule 2).
        _maid:GiveTask(frame.MouseWheelForward:Connect(function()
                commit(state.Value + step, true)
        end))
        _maid:GiveTask(frame.MouseWheelBackward:Connect(function()
                commit(state.Value - step, true)
        end))

        local api = { Frame = frame }
        function api.SetValue(v, silent)
                state.Value = clampValue(v)
                box.Text = Util.FormatNumber(state.Value, props.Precision or 2)
                if not silent and props.OnCommit ~= nil then
                        props.OnCommit(state.Value)
                end
        end
        function api.GetValue()
                return state.Value
        end
        frame:SetAttribute("ExpNumberBox", true)
        return api
end

--- Horizontal slider with a fill bar; drags claim events via the widget
--- input hub (Rule 2). UndoTag produces one coalesced command per gesture.
function UiLib.Slider(props)
        props = props or {}
        local height = props.Height or 18
        local frame = UiLib.Frame({
                Size = props.Size or UDim2.new(1, 0, 0, height),
                BackgroundTransparency = 1,
                Parent = props.Parent,
                LayoutOrder = props.LayoutOrder or 0,
        })

        local track = UiLib.Frame({
                Size = UDim2.new(1, 0, 0, 6),
                Position = UDim2.new(0, 0, 0.5, -3),
                BackgroundColor3 = "InputBackground",
                CornerRadius = 3,
                Parent = frame,
        })

        local fill = UiLib.Frame({
                Size = UDim2.new(0, 0, 1, 0),
                BackgroundColor3 = "Accent",
                CornerRadius = 3,
                Parent = track,
        })

        local handle = UiLib.Frame({
                Size = UDim2.new(0, 12, 0, 12),
                AnchorPoint = Vector2.new(0.5, 0.5),
                Position = UDim2.new(0, 0, 0.5, 0),
                BackgroundColor3 = "Text",
                CornerRadius = 6,
                Parent = frame,
        })

        local state = { Value = props.Value or props.Min or 0, Dragging = false, StartValue = 0 }
        local min = props.Min or 0
        local max = props.Max or 1

        local function alphaFromValue(v)
                return (v - min) / math.max(1e-6, max - min)
        end

        local function valueFromAlpha(a)
                local v = min + a * (max - min)
                if props.Step ~= nil then
                        v = Util.Round(v, props.Step)
                end
                return math.clamp(v, min, max)
        end

        local function paint()
                local a = alphaFromValue(state.Value)
                fill.Size = UDim2.new(a, 0, 1, 0)
                handle.Position = UDim2.new(a, 0, 0.5, 0)
        end

        local function setValue(v, fireChanged)
                state.Value = math.clamp(v, min, max)
                paint()
                if fireChanged and props.OnChanged ~= nil then
                        props.OnChanged(state.Value)
                end
        end

        paint()

        track.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 then
                        state.Dragging = true
                        state.StartValue = state.Value
                        local alpha = math.clamp((input.Position.X - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X), 0, 1)
                        setValue(valueFromAlpha(alpha), true)
                end
        end)

        frame.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 then
                        state.Dragging = true
                        state.StartValue = state.Value
                end
        end)

        -- While a drag is active, claim widget-wide movement so the slider
        -- keeps tracking even when the cursor leaves the element (Rule 2).
        local function dragMove(input)
                if not state.Dragging or input.UserInputType ~= Enum.UserInputType.MouseMovement then
                        return false
                end
                local alpha = math.clamp((input.Position.X - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X), 0, 1)
                setValue(valueFromAlpha(alpha), true)
                return true
        end

        local unbindMove = _services.Widget:BindInput({
                OnInputChanged = dragMove,
                OnInputEnded = function(input)
                        if state.Dragging and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
                                state.Dragging = false
                                if props.OnCommit ~= nil then
                                        props.OnCommit(state.Value)
                                end
                                if props.UndoTag ~= nil and props.OnUndoPair ~= nil then
                                        props.OnUndoPair(state.StartValue, state.Value)
                                end
                                return true
                        end
                        return false
                end,
        })
        _maid:GiveTask(unbindMove)

        local api = { Frame = frame }
        function api.SetValue(v)
                setValue(v, false)
        end
        function api.GetValue()
                return state.Value
        end
        return api
end

function UiLib.Checkbox(props)
        props = props or {}
        local row = UiLib.Frame({
                Size = props.Size or UDim2.new(0, 120, 0, 20),
                BackgroundTransparency = 1,
                Parent = props.Parent,
                LayoutOrder = props.LayoutOrder or 0,
        })

        local box = UiLib.Frame({
                Size = UDim2.new(0, 16, 0, 16),
                Position = UDim2.new(0, 0, 0.5, -8),
                BackgroundColor3 = "InputBackground",
                CornerRadius = 3,
                Stroke = { Color = "Border" },
                Parent = row,
        })

        local mark = UiLib.Label("✓", {
                Size = UDim2.fromScale(1, 1),
                TextSize = 14,
                TextColor3 = "AccentText",
                Visible = props.Checked == true,
                Parent = box,
        })

        if props.Label ~= nil then
                UiLib.Label(props.Label, {
                        Position = UDim2.new(0, 22, 0, 0),
                        Size = UDim2.new(1, -22, 1, 0),
                        TextXAlignment = Enum.TextXAlignment.Left,
                        TextSize = 13,
                        TextColor3 = "Text",
                        Parent = row,
                })
        end

        local state = { Checked = props.Checked == true }
        local button = Instance.new("TextButton")
        button.BackgroundTransparency = 1
        button.Size = UDim2.fromScale(1, 1)
        button.Text = ""
        button.Parent = row

        button.Activated:Connect(function()
                state.Checked = not state.Checked
                mark.Visible = state.Checked
                if props.OnChanged ~= nil then
                        props.OnChanged(state.Checked)
                end
        end)

        local api = { Frame = row }
        function api.SetChecked(v)
                state.Checked = v
                mark.Visible = v
        end
        function api.IsChecked()
                return state.Checked
        end
        return api
end

function UiLib.Dropdown(props)
        props = props or {}
        local width = props.Width or 130
        local button = UiLib.Button(props.Value ~= nil and tostring(props.Value) or (props.Placeholder or "Select…"), {
                Size = UDim2.new(0, width, 0, 22),
                TextSize = 13,
                Parent = props.Parent,
                LayoutOrder = props.LayoutOrder or 0,
        })
        local api = { Button = button, Value = props.Value }

        local function labelText()
                for _, option in ipairs(props.Options or {}) do
                        if option.Value == api.Value then
                                return option.Text or tostring(option.Value)
                        end
                end
                return api.Value ~= nil and tostring(api.Value) or (props.Placeholder or "Select…")
        end

        function api.SetValue(value)
                api.Value = value
                button.Text = labelText()
        end

        button.Activated:Connect(function()
                local items = {}
                for _, option in ipairs(props.Options or {}) do
                        table.insert(items, {
                                Text = option.Text or tostring(option.Value),
                                OnClick = function()
                                        api.SetValue(option.Value)
                                        if props.OnChanged ~= nil then
                                                props.OnChanged(option.Value)
                                        end
                                end,
                        })
                end
                UiLib.Popup(_services.Widget.Root, button, items)
        end)

        return api
end

function UiLib.Row(parent, props)
        props = props or {}
        return UiLib.Frame({
                Size = props.Size or UDim2.new(1, 0, 0, props.Height or 24),
                BackgroundTransparency = 1,
                Parent = parent,
                LayoutOrder = props.LayoutOrder or 0,
                List = { FillDirection = Enum.FillDirection.Horizontal, Padding = props.Padding or UDim.new(0, 4) },
                Padding = props.InnerPadding,
        })
end

function UiLib.Section(parent, title)
        local container = UiLib.Frame({
                Size = UDim2.new(1, 0, 0, 0),
                AutomaticSize = Enum.AutomaticSize.Y,
                BackgroundTransparency = 1,
                Parent = parent,
                List = { Padding = UDim.new(0, 4) },
        })

        local header = UiLib.Label(title:upper(), {
                Size = UDim2.new(1, 0, 0, 18),
                TextColor3 = "SubText",
                TextSize = 11,
                FontWeight = "Bold",
                TextXAlignment = Enum.TextXAlignment.Left,
                Parent = container,
        })
        _ = header

        local content = UiLib.Frame({
                Size = UDim2.new(1, 0, 0, 0),
                AutomaticSize = Enum.AutomaticSize.Y,
                BackgroundTransparency = 1,
                Parent = container,
                List = { Padding = UDim.new(0, 4) },
        })

        return content
end

--- Auto-canvas scrolling list.
function UiLib.ScrollList(parent, direction)
        local scroll = Instance.new("ScrollingFrame")
        scroll.Size = UDim2.fromScale(1, 1)
        scroll.BackgroundTransparency = 1
        scroll.BackgroundColor3 = _services.Theme:Get("MainBackground")
        scroll.BorderSizePixel = 0
        scroll.ScrollingDirection = direction or Enum.ScrollingDirection.Y
        scroll.ScrollBarThickness = 6
        scroll.ScrollBarImageColor3 = _services.Theme:Get("GridStrong")
        scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
        scroll.Parent = parent

        local layout = Instance.new("UIListLayout")
        layout.Padding = UDim.new(0, 2)
        layout.SortOrder = Enum.SortOrder.LayoutOrder
        layout.Parent = scroll

        layout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
                local size = layout.AbsoluteContentSize
                scroll.CanvasSize = UDim2.new(0, size.X, 0, size.Y + 8)
        end)

        return { Frame = scroll, Layout = layout }
end

function UiLib.Separator(parent)
        return UiLib.Frame({
                Size = UDim2.new(1, 0, 0, 1),
                BackgroundColor3 = "Border",
                BorderSizePixel = 0,
                Parent = parent,
        })
end

function UiLib.Spacer(parent, size)
        return UiLib.Frame({
                Size = size or UDim2.new(0, 4, 0, 4),
                BackgroundTransparency = 1,
                Parent = parent,
        })
end

--- Transient popup menu anchored to a button; dismisses on outside clicks
--- via the widget input hub (Rule 2: widget-surface events only).
function UiLib.Popup(rootFrame, anchorButton, items)
        if rootFrame == nil then
                return
        end

        local popup = UiLib.Frame({
                Size = UDim2.new(0, 170, 0, 0),
                AutomaticSize = Enum.AutomaticSize.Y,
                BackgroundColor3 = "SecondBackground",
                CornerRadius = 6,
                Stroke = { Color = "Border" },
                ZIndex = 50,
                Parent = rootFrame,
                List = { Padding = UDim.new(0, 2) },
                Padding = 4,
        })

        local anchorPos = anchorButton.AbsolutePosition
        local anchorSize = anchorButton.AbsoluteSize
        popup.Position = UDim2.fromOffset(
                math.min(anchorPos.X, rootFrame.AbsoluteSize.X - 180),
                math.min(anchorPos.Y + anchorSize.Y + 2, rootFrame.AbsoluteSize.Y - 200)
        )

        for index, item in ipairs(items) do
                if item.Divider then
                        UiLib.Separator(popup).ZIndex = 50
                else
                        local entry = UiLib.Button(item.Text, {
                                Size = UDim2.new(1, 0, 0, 22),
                                TextSize = 13,
                                TextXAlignment = Enum.TextXAlignment.Left,
                                BackgroundColorTransparency = 1,
                                TextColor3 = item.Danger and "Error" or "Text",
                                ZIndex = 50,
                                Parent = popup,
                                LayoutOrder = index,
                        })
                        entry.Activated:Connect(function()
                                popup:Destroy()
                                if item.OnClick ~= nil then
                                        item.OnClick()
                                end
                        end)
                end
        end

        local unbind = _services.Widget:BindInput({
                OnInputBegan = function(input)
                        local t = input.UserInputType
                        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.MouseButton2 then
                                local pos = input.Position
                                local within = pos.X >= popup.AbsolutePosition.X
                                        and pos.X <= popup.AbsolutePosition.X + popup.AbsoluteSize.X
                                        and pos.Y >= popup.AbsolutePosition.Y
                                        and pos.Y <= popup.AbsolutePosition.Y + popup.AbsoluteSize.Y
                                if not within then
                                        popup:Destroy()
                                        return true
                                end
                        end
                        return false
                end,
        })
        popup.Destroying:Connect(function()
                unbind()
        end)

        return popup
end

return UiLib
