--!strict
-- ExpAnimator Studio — UIBuilder: programmatic UI primitives (zero image assets)
local Constants = require(script.Parent.Constants)

local UIBuilder = {}
local Theme = Constants.Theme

-- Find the top-level GUI container (the plugin widget / ScreenGui). Floating
-- menus must be parented here, NOT to a scrolling tab page, otherwise the
-- ScrollingFrame clips them and they become invisible / unclickable.
local function TopRoot(inst: Instance): Instance
	local node: Instance? = inst
	local top: Instance = inst
	while node do
		if node:IsA("LayerCollector") then
			return node
		end
		top = node
		node = node.Parent
	end
	return top
end

function UIBuilder.New(className: string, props: {[string]: any}?, children: {Instance}?): Instance
	local inst = Instance.new(className)
	if props then
		for k, v in pairs(props) do
			if k ~= "Parent" then
				(inst :: any)[k] = v
			end
		end
	end
	if children then
		for _, child in ipairs(children) do
			child.Parent = inst
		end
	end
	if props and props.Parent then
		inst.Parent = props.Parent
	end
	return inst
end

function UIBuilder.Corner(radius: number): UICorner
	return UIBuilder.New("UICorner", { CornerRadius = UDim.new(0, radius) }) :: UICorner
end

function UIBuilder.Stroke(color: Color3?, thickness: number?): UIStroke
	return UIBuilder.New("UIStroke", {
		Color = color or Theme.Border,
		Thickness = thickness or 1,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		LineJoinMode = Enum.LineJoinMode.Round,
	}) :: UIStroke
end

function UIBuilder.Gradient(c1: Color3, c2: Color3?, rotation: number?): UIGradient
	return UIBuilder.New("UIGradient", {
		Color = ColorSequence.new(c1, c2 or c1),
		Rotation = rotation or 90,
	}) :: UIGradient
end

function UIBuilder.ListLayout(direction: Enum.FillDirection?, padding: number?): UIListLayout
	return UIBuilder.New("UIListLayout", {
		FillDirection = direction or Enum.FillDirection.Vertical,
		Padding = UDim.new(0, padding or 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}) :: UIListLayout
end

function UIBuilder.Padding(x: number, y: number?): UIPadding
	return UIBuilder.New("UIPadding", {
		PaddingLeft = UDim.new(0, x),
		PaddingRight = UDim.new(0, x),
		PaddingTop = UDim.new(0, y or x),
		PaddingBottom = UDim.new(0, y or x),
	}) :: UIPadding
end

function UIBuilder.Label(parent: Instance, text: string, opts: {[string]: any}?): TextLabel
	local o = opts or {}
	local lbl = UIBuilder.New("TextLabel", {
		Parent = parent,
		Size = o.Size or UDim2.new(1, 0, 1, 0),
		Position = o.Position or UDim2.new(0, 0, 0, 0),
		BackgroundTransparency = if o.Background ~= nil then 1 - o.Background else 1,
		BackgroundColor3 = o.Color or Theme.Card,
		TextColor3 = o.TextColor or Theme.Text,
		Font = o.Font or Theme.FontMain,
		TextSize = o.TextSize or 13,
		Text = text,
		TextXAlignment = o.Align or Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		TextWrapped = if o.Wrapped ~= nil then o.Wrapped else false,
		TextTruncate = if o.Truncate then Enum.TextTruncate.AtEnd else Enum.TextTruncate.None,
		BorderSizePixel = 0,
		ZIndex = o.ZIndex or 1,
		RichText = if o.RichText ~= nil then o.RichText else false,
	}) :: TextLabel
	if o.Background then
		UIBuilder.Corner(o.Corner or 6).Parent = lbl
		UIBuilder.Stroke(Theme.Border, 1).Parent = lbl
	end
	return lbl
end

function UIBuilder.Button(parent: Instance, text: string, opts: {[string]: any}?): TextButton
	local o = opts or {}
	local btn = UIBuilder.New("TextButton", {
		Parent = parent,
		Size = o.Size or UDim2.new(1, 0, 0, 24),
		Position = o.Position or UDim2.new(0, 0, 0, 0),
		BackgroundColor3 = o.Color or Theme.Card,
		TextColor3 = o.TextColor or Theme.Text,
		Font = o.Font or Theme.FontMain,
		TextSize = o.TextSize or 13,
		Text = text,
		AutoButtonColor = true,
		BorderSizePixel = 0,
		ZIndex = o.ZIndex or 1,
		LayoutOrder = o.LayoutOrder or 0,
	}) :: TextButton
	UIBuilder.Corner(o.Corner or 6).Parent = btn
	UIBuilder.Stroke(o.StrokeColor or Theme.Border, 1).Parent = btn
	if o.OnClick then
		btn.MouseButton1Click:Connect(function()
			o.OnClick(btn)
		end)
	end
	return btn
end

function UIBuilder.IconButton(parent: Instance, glyph: string, opts: {[string]: any}?): TextButton
	local o = opts or {}
	return UIBuilder.Button(parent, glyph, {
		Size = o.Size or UDim2.new(0, 26, 0, 24),
		Position = o.Position,
		Color = o.Color or Theme.Card,
		TextColor = o.TextColor or Theme.Text,
		TextSize = o.TextSize or 13,
		Font = Theme.FontBold,
		OnClick = o.OnClick,
		Corner = 5,
		ZIndex = o.ZIndex or 1,
		LayoutOrder = o.LayoutOrder or 0,
	})
end

-- ToggleButton: returns button with :SetState(bool) — accent/red glow when active
function UIBuilder.ToggleButton(parent: Instance, text: string, opts: {[string]: any}?): (TextButton, (boolean) -> ())
	local o = opts or {}
	local activeColor = o.ActiveColor or Theme.Accent
	local state = false
	local btn = nil :: any
	local function apply(on: boolean)
		-- keep the internal state in sync so an external apply() (e.g. playback
		-- stopping on its own) doesn't desync the next click.
		state = on
		btn.BackgroundColor3 = on and activeColor or Theme.Card
		btn.TextColor3 = on and (o.ActiveText or Theme.Base) or Theme.TextDim
		local stroke = btn:FindFirstChildOfClass("UIStroke")
		if stroke then
			stroke.Color = on and activeColor or Theme.Border
			stroke.Thickness = on and 2 or 1
		end
		if o.OnState then
			o.OnState(on)
		end
	end
	btn = UIBuilder.Button(parent, text, {
		Size = o.Size or UDim2.new(0, 90, 0, 24),
		Position = o.Position,
		Color = Theme.Card,
		TextColor = o.TextColor or Theme.TextDim,
		TextSize = o.TextSize or 12,
		OnClick = function()
			state = not state
			apply(state)
			if o.OnToggle then
				o.OnToggle(state)
			end
		end,
		Corner = 10,
		ZIndex = o.ZIndex or 1,
	})
	return btn, apply
end

function UIBuilder.TextInput(parent: Instance, placeholder: string, opts: {[string]: any}?): (TextBox, () -> string, (string) -> ())
	local o = opts or {}
	local box = UIBuilder.New("TextBox", {
		Parent = parent,
		Size = o.Size or UDim2.new(1, 0, 0, 22),
		Position = o.Position or UDim2.new(0, 0, 0, 0),
		BackgroundColor3 = Theme.Base,
		TextColor3 = Theme.Text,
		PlaceholderText = placeholder or "",
		PlaceholderColor3 = Theme.TextDim,
		Font = Theme.FontCode,
		TextSize = o.TextSize or 12,
		Text = "",
		ClearTextOnFocus = if o.ClearOnFocus ~= nil then o.ClearOnFocus else false,
		TextXAlignment = o.Align or Enum.TextXAlignment.Left,
		BorderSizePixel = 0,
		ZIndex = o.ZIndex or 1,
	}) :: TextBox
	UIBuilder.Corner(4).Parent = box
	UIBuilder.Stroke(Theme.Border, 1).Parent = box
	local function getValue(): string
		return box.Text
	end
	local function setValue(v: string)
		box.Text = tostring(v)
	end
	if o.OnCommit then
		box.FocusLost:Connect(function(enterPressed)
			if enterPressed then
				o.OnCommit(box.Text)
			end
		end)
	end
	return box, getValue, setValue
end

-- NumberScrub: type a number or drag horizontally to scrub the value
function UIBuilder.NumberScrub(parent: Instance, value: number, opts: {[string]: any}?): (Frame, (number) -> (), () -> number)
	local o = opts or {}
	local step = o.Step or 1
	local min = o.Min or -math.huge
	local max = o.Max or math.huge
	local current = value
	local frame = UIBuilder.New("Frame", {
		Parent = parent,
		Size = o.Size or UDim2.new(1, 0, 0, 22),
		BackgroundColor3 = Theme.Base,
		BorderSizePixel = 0,
		ZIndex = o.ZIndex or 1,
	})
	UIBuilder.Corner(4).Parent = frame
	UIBuilder.Stroke(Theme.Border, 1).Parent = frame
	local box = UIBuilder.New("TextBox", {
		Parent = frame,
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
		TextColor3 = Theme.Text,
		Font = Theme.FontCode,
		TextSize = 12,
		Text = string.format("%g", value) .. (o.Suffix or ""),
		BorderSizePixel = 0,
		ZIndex = (o.ZIndex or 1) + 1,
	}) :: TextBox
	local dragging = false
	local dragStartX = 0
	local dragStartVal = 0
	local function set(v: number)
		current = math.clamp(v, min, max)
		box.Text = string.format("%g", math.floor(current * 1000 + 0.5) / 1000) .. (o.Suffix or "")
		if o.OnChanged then
			o.OnChanged(current)
		end
	end
	local function get(): number
		return current
	end
	box.FocusLost:Connect(function(enterPressed)
		if enterPressed then
			local parsed = tonumber((box.Text:gsub("[^%-%d%.]", "")))
			if parsed then
				set(parsed)
			else
				set(current)
			end
		end
	end)
	box.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			dragStartX = input.Position.X
			dragStartVal = current
		end
	end)
	box.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = false
		end
	end)
	box.InputChanged:Connect(function(input)
		if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
			set(dragStartVal + (input.Position.X - dragStartX) * step)
		end
	end)
	return frame, set, get
end

-- Dropdown: button that opens a floating item list
function UIBuilder.Dropdown(parent: Instance, items: {string}, opts: {[string]: any}?): (TextButton, (string?) -> ())
	local o = opts or {}
	local selected: string? = o.Default or nil
	local btn = UIBuilder.Button(parent, tostring(selected or o.Placeholder or (items[1] or "—")), {
		Size = o.Size or UDim2.new(1, 0, 0, 22),
		Position = o.Position,
		Color = Theme.Card,
		Corner = 5,
		ZIndex = o.ZIndex or 1,
	})
	local listFrame: Frame? = nil
	local catcher: TextButton? = nil
	local function closeList()
		if listFrame then
			listFrame:Destroy()
			listFrame = nil
		end
		if catcher then
			catcher:Destroy()
			catcher = nil
		end
	end
	local function openList()
		if listFrame then
			closeList()
			return
		end
		local guiRoot = TopRoot(btn)
		local originX = guiRoot.AbsolutePosition.X
		local originY = guiRoot.AbsolutePosition.Y
		local listH = math.min(#items * 22 + 6, 240)
		-- invisible full-panel catcher: clicking anywhere closes the menu
		catcher = UIBuilder.New("TextButton", {
			Parent = guiRoot,
			Size = UDim2.new(1, 0, 1, 0),
			BackgroundTransparency = 1,
			Text = "",
			BorderSizePixel = 0,
			ZIndex = 9998,
		}) :: TextButton
		catcher.MouseButton1Click:Connect(closeList)
		listFrame = UIBuilder.New("Frame", {
			Parent = guiRoot,
			Position = UDim2.new(0, btn.AbsolutePosition.X - originX, 0, btn.AbsolutePosition.Y - originY + btn.AbsoluteSize.Y + 2),
			Size = UDim2.new(0, math.max(btn.AbsoluteSize.X, 120), 0, listH),
			BackgroundColor3 = Theme.Panel,
			BorderSizePixel = 0,
			ZIndex = 9999,
		}) :: Frame
		UIBuilder.Corner(6).Parent = listFrame
		UIBuilder.Stroke(Theme.Accent, 1).Parent = listFrame
		local scroll = UIBuilder.New("ScrollingFrame", {
			Parent = listFrame,
			Size = UDim2.new(1, 0, 1, 0),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ScrollBarThickness = 4,
			CanvasSize = UDim2.new(0, 0, 0, #items * 22),
			ZIndex = 10000,
		}) :: ScrollingFrame
		UIBuilder.ListLayout(nil, 2).Parent = scroll
		for _, item in ipairs(items) do
			UIBuilder.Button(scroll, item, {
				Size = UDim2.new(1, -4, 0, 20),
				Color = Theme.Card,
				Corner = 4,
				ZIndex = 10001,
				OnClick = function()
					selected = item
					btn.Text = item
					closeList()
					if o.OnChanged then
						o.OnChanged(item)
					end
				end,
			})
		end
	end
	btn.MouseButton1Click:Connect(openList)
	local function setSelected(item: string?)
		if item then
			selected = item
			btn.Text = item
		end
	end
	return btn, setSelected
end

-- Slider: track + draggable fill + knob
function UIBuilder.Slider(parent: Instance, min: number, max: number, value: number, opts: {[string]: any}?): (Frame, (number) -> (), () -> number)
	local o = opts or {}
	local current = math.clamp(value, min, max)
	local frame = UIBuilder.New("Frame", {
		Parent = parent,
		Size = o.Size or UDim2.new(1, 0, 0, 18),
		BackgroundTransparency = 1,
		ZIndex = o.ZIndex or 1,
	})
	local track = UIBuilder.New("Frame", {
		Parent = frame,
		Size = UDim2.new(1, 0, 0, 4),
		Position = UDim2.new(0, 0, 0.5, -2),
		BackgroundColor3 = Theme.Base,
		BorderSizePixel = 0,
		ZIndex = (o.ZIndex or 1) + 1,
	}) :: Frame
	UIBuilder.Corner(2).Parent = track
	local fill = UIBuilder.New("Frame", {
		Parent = track,
		Size = UDim2.new(0, 0, 1, 0),
		BackgroundColor3 = o.Color or Theme.Accent,
		BorderSizePixel = 0,
		ZIndex = (o.ZIndex or 1) + 2,
	}) :: Frame
	UIBuilder.Corner(2).Parent = fill
	local knob = UIBuilder.New("Frame", {
		Parent = frame,
		Size = UDim2.new(0, 12, 0, 12),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0, 0, 0.5, 0),
		BackgroundColor3 = Theme.Text,
		BorderSizePixel = 0,
		ZIndex = (o.ZIndex or 1) + 3,
	}) :: Frame
	UIBuilder.Corner(6).Parent = knob
	local function apply()
		local alpha = (current - min) / math.max(max - min, 1e-9)
		fill.Size = UDim2.new(alpha, 0, 1, 0)
		knob.Position = UDim2.new(alpha, 0, 0.5, 0)
	end
	local function set(v: number)
		current = math.clamp(v, min, max)
		apply()
		if o.OnChanged then
			o.OnChanged(current)
		end
	end
	apply()
	local dragging = false
	track.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			local alpha = math.clamp(input.Position.X - track.AbsolutePosition.X, 0, track.AbsoluteSize.X) / math.max(track.AbsoluteSize.X, 1)
			set(min + alpha * (max - min))
		end
	end)
	track.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = false
		end
	end)
	track.InputChanged:Connect(function(input)
		if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
			local alpha = math.clamp(input.Position.X - track.AbsolutePosition.X, 0, track.AbsoluteSize.X) / math.max(track.AbsoluteSize.X, 1)
			set(min + alpha * (max - min))
		end
	end)
	return frame, set, function()
		return current
	end
end

function UIBuilder.Checkbox(parent: Instance, label: string, checked: boolean, opts: {[string]: any}?): (Frame, (boolean) -> ())
	local o = opts or {}
	local state = checked
	local frame = UIBuilder.New("Frame", {
		Parent = parent,
		Size = o.Size or UDim2.new(1, 0, 0, 22),
		Position = o.Position or UDim2.new(0, 0, 0, 0),
		BackgroundTransparency = 1,
		ZIndex = o.ZIndex or 1,
	})
	local box = UIBuilder.New("TextButton", {
		Parent = frame,
		Size = UDim2.new(0, 16, 0, 16),
		Position = UDim2.new(0, 0, 0.5, -8),
		BackgroundColor3 = Theme.Base,
		Text = "",
		BorderSizePixel = 0,
		ZIndex = (o.ZIndex or 1) + 1,
	}) :: TextButton
	UIBuilder.Corner(3).Parent = box
	UIBuilder.Stroke(Theme.Border, 1).Parent = box
	local check = UIBuilder.New("TextLabel", {
		Parent = box,
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
		Text = "✓",
		TextColor3 = Theme.Accent,
		TextSize = 12,
		Font = Theme.FontBold,
		Visible = state,
		ZIndex = (o.ZIndex or 1) + 2,
	})
	UIBuilder.Label(frame, label, {
		Position = UDim2.new(0, 22, 0, 0),
		Size = UDim2.new(1, -22, 1, 0),
		TextSize = 12,
		ZIndex = (o.ZIndex or 1) + 1,
	})
	local function apply()
		check.Visible = state
	end
	box.MouseButton1Click:Connect(function()
		state = not state
		apply()
		if o.OnChanged then
			o.OnChanged(state)
		end
	end)
	local function set(v: boolean)
		state = v
		apply()
	end
	return frame, set
end

function UIBuilder.Color3Picker(parent: Instance, initial: Color3, opts: {[string]: any}?): (Frame, (Color3) -> ())
	local o = opts or {}
	local current = initial
	local frame = UIBuilder.New("Frame", {
		Parent = parent,
		Size = o.Size or UDim2.new(1, 0, 0, 22),
		BackgroundColor3 = Theme.Base,
		BorderSizePixel = 0,
		ZIndex = o.ZIndex or 1,
	})
	UIBuilder.Corner(4).Parent = frame
	UIBuilder.Stroke(Theme.Border, 1).Parent = frame
	local swatch = UIBuilder.New("TextButton", {
		Parent = frame,
		Size = UDim2.new(0, 40, 1, -6),
		Position = UDim2.new(0, 3, 0, 3),
		BackgroundColor3 = current,
		Text = "",
		BorderSizePixel = 0,
		ZIndex = (o.ZIndex or 1) + 1,
	}) :: TextButton
	UIBuilder.Corner(3).Parent = swatch
	local hexLabel = UIBuilder.New("TextLabel", {
		Parent = frame,
		Size = UDim2.new(1, -50, 1, 0),
		Position = UDim2.new(0, 48, 0, 0),
		BackgroundTransparency = 1,
		Text = ("%02X%02X%02X"):format(math.floor(current.R * 255), math.floor(current.G * 255), math.floor(current.B * 255)),
		TextColor3 = Theme.TextDim,
		Font = Theme.FontCode,
		TextSize = 11,
		ZIndex = (o.ZIndex or 1) + 1,
	})
	local panel: Frame? = nil
	local catcher: TextButton? = nil
	local function closePanel()
		if panel then
			panel:Destroy()
			panel = nil
		end
		if catcher then
			catcher:Destroy()
			catcher = nil
		end
	end
	swatch.MouseButton1Click:Connect(function()
		if panel then
			closePanel()
			return
		end
		local guiRoot = TopRoot(swatch)
		local originX = guiRoot.AbsolutePosition.X
		local originY = guiRoot.AbsolutePosition.Y
		catcher = UIBuilder.New("TextButton", {
			Parent = guiRoot,
			Size = UDim2.new(1, 0, 1, 0),
			BackgroundTransparency = 1,
			Text = "",
			BorderSizePixel = 0,
			ZIndex = 9998,
		}) :: TextButton
		catcher.MouseButton1Click:Connect(closePanel)
		panel = UIBuilder.New("Frame", {
			Parent = guiRoot,
			Position = UDim2.new(0, frame.AbsolutePosition.X - originX, 0, frame.AbsolutePosition.Y - originY + 24),
			Size = UDim2.new(0, 170, 0, 90),
			BackgroundColor3 = Theme.Panel,
			BorderSizePixel = 0,
			ZIndex = 9999,
		}) :: Frame
		UIBuilder.Corner(6).Parent = panel
		UIBuilder.Stroke(Theme.Accent, 1).Parent = panel
		UIBuilder.ListLayout(nil, 2).Parent = panel
		local labels = { "R", "G", "B" }
		for i, label in ipairs(labels) do
			local row = UIBuilder.New("Frame", {
				Parent = panel,
				Size = UDim2.new(1, -8, 0, 24),
				BackgroundTransparency = 1,
				ZIndex = 10000,
			})
			UIBuilder.ListLayout(Enum.FillDirection.Horizontal, 4).Parent = row
			UIBuilder.Label(row, label, { Size = UDim2.new(0, 14, 1, 0), TextSize = 12, ZIndex = 10001 })
			local comp = (i == 1 and current.R or (i == 2 and current.G or current.B)) * 255
			UIBuilder.Slider(row, 0, 255, comp, {
				Size = UDim2.new(1, -18, 0, 18),
				Color = (i == 1 and Color3.fromRGB(255, 80, 80)) or (i == 2 and Color3.fromRGB(80, 255, 80)) or Color3.fromRGB(80, 120, 255),
				ZIndex = 10001,
				OnChanged = function(v)
					local c = Color3.fromRGB(
						i == 1 and v or current.R * 255,
						i == 2 and v or current.G * 255,
						i == 3 and v or current.B * 255
					)
					current = c
					swatch.BackgroundColor3 = c
					hexLabel.Text = ("%02X%02X%02X"):format(math.floor(c.R * 255), math.floor(c.G * 255), math.floor(c.B * 255))
					if o.OnChanged then
						o.OnChanged(c)
					end
				end,
			})
		end
	end)
	return frame, function(c)
		current = c
		swatch.BackgroundColor3 = c
		hexLabel.Text = ("%02X%02X%02X"):format(math.floor(c.R * 255), math.floor(c.G * 255), math.floor(c.B * 255))
	end
end

function UIBuilder.SectionHeader(parent: Instance, text: string): TextLabel
	local row = UIBuilder.New("Frame", {
		Parent = parent,
		Size = UDim2.new(1, 0, 0, 22),
		BackgroundColor3 = Theme.Panel,
		BorderSizePixel = 0,
	}) :: Frame
	UIBuilder.ListLayout(Enum.FillDirection.Horizontal, 6).Parent = row
	local lbl = UIBuilder.Label(row, text, {
		Size = UDim2.new(0, 200, 1, 0),
		TextColor3 = Theme.TextDim,
		TextSize = 12,
		Font = Theme.FontBold,
	})
	UIBuilder.New("Frame", { Parent = row, Size = UDim2.new(1, -200, 0, 1), BackgroundColor3 = Theme.Border, BorderSizePixel = 0 })
	return lbl
end

function UIBuilder.Divider(parent: Instance, thickness: number?): Frame
	return UIBuilder.New("Frame", {
		Parent = parent,
		Size = UDim2.new(1, 0, 0, thickness or 1),
		BackgroundColor3 = Theme.Border,
		BorderSizePixel = 0,
	}) :: Frame
end

-- The plugin widget uses GLOBAL z-ordering, so a child with the default
-- ZIndex (1) draws BEHIND a parent at ZIndex 200. Lift() shifts every
-- descendant (now and later) above `base` — this is why the help text and the
-- Load list used to be invisible inside popups.
function UIBuilder.Lift(root: Instance, base: number)
	local function lift(d: Instance)
		if d:IsA("GuiObject") and not d:GetAttribute("_lifted") then
			d:SetAttribute("_lifted", true)
			d.ZIndex = base + math.min(d.ZIndex, 50)
		end
	end
	for _, d in ipairs(root:GetDescendants()) do
		lift(d)
	end
	return root.DescendantAdded:Connect(lift)
end

function UIBuilder.Modal(parent: Instance, title: string, bodyBuilder: ((Frame) -> ()), buttons: {{Text: string, OnClick: ((Frame) -> any)?, Primary: boolean?, Danger: boolean?}}?, opts: {[string]: any}?): Frame
	local o = opts or {}
	local zb = o.ZBase or 200
	local w, h = o.Width or 400, o.Height or 280
	local backdrop = UIBuilder.New("TextButton", {
		Parent = parent,
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.35,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = "",
		ZIndex = zb,
	}) :: any
	local card = UIBuilder.New("Frame", {
		Parent = backdrop,
		Size = UDim2.new(0, w, 0, h),
		Position = UDim2.new(0.5, -w / 2, 0.5, -h / 2),
		BackgroundColor3 = Theme.Panel,
		BorderSizePixel = 0,
		ZIndex = zb + 1,
	}) :: Frame
	-- never taller / wider than the panel
	local sizeLimit = Instance.new("UISizeConstraint")
	sizeLimit.MaxSize = Vector2.new(w, h)
	sizeLimit.Parent = card
	card.Size = UDim2.new(1, -24, 1, -24)
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.new(0.5, 0, 0.5, 0)
	UIBuilder.Corner(8).Parent = card
	UIBuilder.Stroke(Theme.Accent, 1).Parent = card
	UIBuilder.Label(card, title, {
		Size = UDim2.new(1, -16, 0, 28),
		Position = UDim2.new(0, 12, 0, 6),
		Font = Theme.FontBold,
		TextSize = 15,
	})
	local content = UIBuilder.New("ScrollingFrame", {
		Parent = card,
		Size = UDim2.new(1, -24, 1, if buttons and #buttons > 0 then -82 else -46),
		Position = UDim2.new(0, 12, 0, 38),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 4,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
	}) :: ScrollingFrame
	UIBuilder.ListLayout(nil, 6).Parent = content
	local liftConn = UIBuilder.Lift(card, zb + 2)
	local function close()
		liftConn:Disconnect()
		backdrop:Destroy()
	end
	if bodyBuilder then
		bodyBuilder(content)
	end
	if buttons then
		for i, def in ipairs(buttons) do
			local bw = def.Width or 110
			UIBuilder.Button(card, def.Text, {
				Size = UDim2.new(0, bw, 0, 28),
				Position = UDim2.new(1, -(#buttons - i + 1) * (bw + 8) - 4, 1, -38),
				Color = if def.Primary then Theme.Accent elseif def.Danger then Theme.Danger else Theme.Card,
				TextColor = if def.Primary or def.Danger then Theme.Base else Theme.Text,
				Font = Theme.FontBold,
				TextSize = 12,
				Corner = 6,
				OnClick = function()
					local keepOpen = false
					if def.OnClick then
						keepOpen = def.OnClick(card) == false
					end
					if not keepOpen then
						close()
					end
				end,
			})
		end
	end
	return backdrop
end

function UIBuilder.Toast(parent: Instance, message: string, kind: string?)
	local color = if kind == "danger" then Theme.Danger elseif kind == "ok" then Theme.OK else Theme.Accent
	local toast = UIBuilder.New("TextLabel", {
		Parent = parent,
		Size = UDim2.new(0, 260, 0, 28),
		Position = UDim2.new(1, -270, 1, 0),
		BackgroundColor3 = Theme.Panel,
		BackgroundTransparency = 0.1,
		Text = message,
		TextColor3 = color,
		Font = Theme.FontMain,
		TextSize = 12,
		BorderSizePixel = 0,
		ZIndex = 500,
	}) :: TextLabel
	UIBuilder.Corner(6).Parent = toast
	UIBuilder.Stroke(color, 1).Parent = toast
	local tween = game:GetService("TweenService")
	tween:Create(toast, TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Position = UDim2.new(1, -270, 1, -36),
	}):Play()
	task.delay(2.5, function()
		if toast.Parent then
			local out = tween:Create(toast, TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
				Position = UDim2.new(1, -270, 1, 0),
				TextTransparency = 1,
				BackgroundTransparency = 1,
			})
			out:Play()
			out.Completed:Wait()
			toast:Destroy()
		end
	end)
end

-- DrawLineSeq: connected segments as rotated thin Frames (polyline/curve rendering)
function UIBuilder.DrawLineSeq(parent: Instance, points: {Vector2}, thickness: number?, color: Color3?)
	local th = thickness or 2
	local col = color or Theme.Accent
	for i = 1, #points - 1 do
		local a = points[i]
		local b = points[i + 1]
		local dx = b.X - a.X
		local dy = b.Y - a.Y
		local len = math.sqrt(dx * dx + dy * dy)
		if len > 0.5 then
			local seg = UIBuilder.New("Frame", {
				Parent = parent,
				Size = UDim2.new(0, len, 0, th),
				Position = UDim2.new(0, (a.X + b.X) / 2 - len / 2, 0, (a.Y + b.Y) / 2 - th / 2),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Rotation = math.deg(math.atan2(dy, dx)),
				BackgroundColor3 = col,
				BorderSizePixel = 0,
				ZIndex = 10,
			})
			UIBuilder.Corner(math.floor(th / 2)).Parent = seg
		end
	end
end

-- MakeScroll: ScrollingFrame with auto canvas from a vertical list
function UIBuilder.MakeScroll(parent: Instance, opts: {[string]: any}?): ScrollingFrame
	local o = opts or {}
	local scroll = UIBuilder.New("ScrollingFrame", {
		Parent = parent,
		Size = o.Size or UDim2.new(1, 0, 1, 0),
		Position = o.Position or UDim2.new(0, 0, 0, 0),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = Theme.Border,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ZIndex = o.ZIndex or 1,
	}) :: ScrollingFrame
	UIBuilder.ListLayout(nil, o.Padding or 3).Parent = scroll
	if o.HPad then
		UIBuilder.Padding(o.HPad, 2).Parent = scroll
	end
	return scroll
end

return UIBuilder


