--!strict
-- ExpAnimator Studio v2 — TimelineUI: the whole panel.
--
-- Layout:
--   Header    : brand + the 3-step quick-animate workflow + save/load/help
--   Transport : play / step / loop / frame / timecode / fit
--   Track bar : expand / collapse / select all / delete / zoom + FPS / length
--   Ruler     : frame ticks, click + drag to scrub
--   Dope sheet: scrollable track + channel rows with key dots
--   Tools     : right-hand tabbed drawer (scrollable pages)
--
-- Everything scrolls vertically. No control is positioned outside its parent.
local UIBuilder = require(script.Parent.UIBuilder)
local Constants = require(script.Parent.Constants)
local RigController = require(script.Parent.RigController)

local TimelineUI = {}
local Ctx = nil
local Plugin = nil
local TimelineEngine = nil
local ProjectManager = nil
local CurveEditorUI = nil
local ToolsDrawerUI = nil
local ViewportGizmos = nil
local Exporter = nil
local ProjectHubUI = nil

local Theme = Constants.Theme

-- layout constants -----------------------------------------------------
local HEADER_H = 78
local TRANSPORT_H = 38
local TRACKBAR_H = 30
local RULER_H = 20
local HSCROLL_H = 14
local LABEL_W = 190
local TOOLS_W = 300

local view = { startFrame = 0, pxPerFrame = 6 }

local root = nil
local widgetRef = nil
local bodyHost = nil
local headerHost = nil
local timelineHost = nil
local dopeHost = nil
local rulerHost = nil
local toolsHost = nil
local curveHost = nil
local frameBox = nil
local timecodeLabel = nil
local playBtn = nil
local playSetState = nil
local autoKeyBtn = nil
local autoKeyApply = nil
local loopBtn = nil
local connections = {}
local scrubbing = false
local lastDotClick = 0
local lastDotClickId = ""
local refreshing = false
local cinemaHide = false

local SelectionService = game:GetService("Selection")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")

local statusLabel = nil
local statusDot = nil
local toolButtons = {}
local axisButton = nil
local shiftDown = false
local ctrlDown = false
local keyDrag = nil
local scrubConn = nil
local lastKeyTime = {}
local projectLabel = nil
local lenBoxRef = nil
local fpsSetRef = nil
local stepSetRef = nil
local hScroll = nil
local hThumb = nil
local hDrag = nil

-- =====================================================================
-- Helpers
-- =====================================================================
local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

local function FrameToX(frame)
	return LABEL_W + (frame - view.startFrame) * view.pxPerFrame
end

local function XToFrame(x)
	return view.startFrame + (x - LABEL_W) / view.pxPerFrame
end

local function Timecode(frame)
	if not TimelineEngine then
		return "0:00:00"
	end
	local fps = TimelineEngine:GetProject().FPS or 30
	local totalSec = frame / fps
	local mm = math.floor(totalSec / 60)
	local ss = math.floor(totalSec % 60)
	local ff = math.floor(frame % fps)
	return string.format("%d:%02d:%02d", mm, ss, ff)
end

local function UpdatePlayButton()
	if playSetState then
		playSetState(TimelineEngine ~= nil and TimelineEngine:IsPlaying() or false)
	end
end

-- Studio's selection. (The old code called plugin:GetSelectedInstances(),
-- which does not exist, so the plugin ALWAYS thought nothing was selected.)
local function GetSelection()
	local ok, sel = pcall(function()
		return SelectionService:Get()
	end)
	if ok and type(sel) == "table" then
		return sel
	end
	return {}
end

local function SetStudioSelection(list)
	pcall(function()
		SelectionService:Set(list)
	end)
end

local function FindTrackForTarget(target)
	if not (target and TimelineEngine) then
		return nil
	end
	for _, t in ipairs(TimelineEngine:GetTracks()) do
		if t.Target == target and not t.ParentId then
			return t
		end
	end
	return nil
end

-- What does clicking/selecting `inst` mean for the animator?
-- returns (track, jointName) — jointName only for rig limbs.
local function ResolvePick(inst, hitPos)
	if not (inst and TimelineEngine) then
		return nil, nil
	end
	local rigModel = RigController.FindRigModel(inst)
	if rigModel then
		local track = FindTrackForTarget(rigModel)
		if track then
			local rig = TimelineEngine:EnsureRig(rigModel)
			local joint = rig and RigController.FindJointForInstance(rig, inst, hitPos) or nil
			return track, joint
		end
	end
	local track = FindTrackForTarget(inst)
	if track then
		return track, nil
	end
	local m = inst.Parent
	while m and m ~= game do
		local t = FindTrackForTarget(m)
		if t then
			return t, nil
		end
		m = m.Parent
	end
	return nil, nil
end

local function Describe(inst)
	local rigModel = RigController.FindRigModel(inst)
	if rigModel then
		return "rig '" .. rigModel.Name .. "'"
	end
	return "'" .. inst.Name .. "' (" .. inst.ClassName .. ")"
end

function TimelineUI:Init(pluginRef, ctx, deps)
	Plugin = pluginRef
	Ctx = ctx
	TimelineEngine = deps and deps.TimelineEngine or nil
	ProjectManager = deps and deps.ProjectManager or nil
	CurveEditorUI = deps and deps.CurveEditorUI or nil
	ToolsDrawerUI = deps and deps.ToolsDrawerUI or nil
	ViewportGizmos = deps and deps.ViewportGizmos or nil
	Exporter = deps and deps.Exporter or nil
	ProjectHubUI = deps and deps.ProjectHubUI or nil
end

-- =====================================================================
-- Build
-- =====================================================================
function TimelineUI:Build(widget)
	if not (widget and TimelineEngine and TimelineEngine:GetProject()) then
		return
	end

	widgetRef = widget
	-- if a previous build failed halfway, clear it so a retry is clean
	local existing = widget:FindFirstChild("Root")
	if existing then
		existing:Destroy()
	end

	-- root -------------------------------------------------------------
	root = Instance.new("Frame")
	root.Name = "Root"
	root.Size = UDim2.new(1, 0, 1, 0)
	root.BackgroundColor3 = Theme.Bg
	root.BorderSizePixel = 0
	root.ClipsDescendants = true
	root.Parent = widget

	-- header -----------------------------------------------------------
	headerHost = Instance.new("Frame")
	headerHost.Name = "Header"
	headerHost.Size = UDim2.new(1, 0, 0, HEADER_H)
	headerHost.BackgroundColor3 = Theme.Panel
	headerHost.BorderSizePixel = 0
	headerHost.Parent = root
	UIBuilder.Gradient(Theme.Panel, Theme.PanelDark, 90).Parent = headerHost
	local hline = Instance.new("Frame")
	hline.Size = UDim2.new(1, 0, 0, 1)
	hline.Position = UDim2.new(0, 0, 0, HEADER_H - 1)
	hline.BackgroundColor3 = Theme.Border
	hline.BorderSizePixel = 0
	hline.Parent = headerHost

	-- body -------------------------------------------------------------
	local body = Instance.new("Frame")
	body.Name = "Body"
	body.Size = UDim2.new(1, 0, 1, -HEADER_H)
	body.Position = UDim2.new(0, 0, 0, HEADER_H)
	body.BackgroundTransparency = 1
	body.BorderSizePixel = 0
	body.Parent = root
	bodyHost = body

	-- tools drawer (right) --------------------------------------------
	toolsHost = Instance.new("Frame")
	toolsHost.Name = "Tools"
	toolsHost.Size = UDim2.new(0, TOOLS_W, 1, 0)
	toolsHost.Position = UDim2.new(1, -TOOLS_W, 0, 0)
	toolsHost.BackgroundColor3 = Theme.Panel
	toolsHost.BorderSizePixel = 0
	toolsHost.Parent = body

	-- timeline area (left) --------------------------------------------
	timelineHost = Instance.new("Frame")
	timelineHost.Name = "Timeline"
	timelineHost.Size = UDim2.new(1, -TOOLS_W, 1, 0)
	timelineHost.BackgroundColor3 = Theme.Bg
	timelineHost.BorderSizePixel = 0
	timelineHost.Parent = body

	-- transport
	local transport = Instance.new("Frame")
	transport.Name = "Transport"
	transport.Size = UDim2.new(1, 0, 0, TRANSPORT_H)
	transport.BackgroundColor3 = Theme.PanelDark
	transport.BorderSizePixel = 0
	transport.Parent = timelineHost
	TimelineUI._BuildTransport(transport)

	-- track bar
	local trackBar = Instance.new("Frame")
	trackBar.Name = "TrackBar"
	trackBar.Size = UDim2.new(1, 0, 0, TRACKBAR_H)
	trackBar.Position = UDim2.new(0, 0, 0, TRANSPORT_H)
	trackBar.BackgroundColor3 = Theme.Bg
	trackBar.BorderSizePixel = 0
	trackBar.Parent = timelineHost
	TimelineUI._BuildTrackBar(trackBar)

	-- ruler
	rulerHost = Instance.new("Frame")
	rulerHost.Name = "Ruler"
	rulerHost.Size = UDim2.new(1, 0, 0, RULER_H)
	rulerHost.Position = UDim2.new(0, 0, 0, TRANSPORT_H + TRACKBAR_H)
	rulerHost.BackgroundColor3 = Theme.Panel
	rulerHost.BorderSizePixel = 0
	rulerHost.ClipsDescendants = true
	rulerHost.Parent = timelineHost
	local labelArea = Instance.new("Frame")
	labelArea.Name = "LabelArea"
	labelArea.Size = UDim2.new(0, LABEL_W, 1, 0)
	labelArea.BackgroundColor3 = Theme.PanelDark
	labelArea.BorderSizePixel = 0
	labelArea.ZIndex = 2
	labelArea.Parent = rulerHost
	UIBuilder.Label(labelArea, "TRACK / CHANNEL", {
		Position = UDim2.new(0, 10, 0, 0),
		Size = UDim2.new(1, -14, 1, 0),
		TextSize = 10,
		TextColor = Theme.TextDim,
		Font = Theme.FontBold,
		ZIndex = 3,
	})

	-- dope sheet
	dopeHost = Instance.new("ScrollingFrame")
	dopeHost.Name = "DopeSheet"
	dopeHost.Size = UDim2.new(1, 0, 1, -(TRANSPORT_H + TRACKBAR_H + RULER_H + HSCROLL_H))
	dopeHost.Position = UDim2.new(0, 0, 0, TRANSPORT_H + TRACKBAR_H + RULER_H)
	dopeHost.BackgroundColor3 = Theme.Bg
	dopeHost.BorderSizePixel = 0
	dopeHost.ScrollBarThickness = 8
	dopeHost.ScrollBarImageColor3 = Theme.Border
	dopeHost.CanvasSize = UDim2.new(0, 0, 0, 0)
	dopeHost.AutomaticCanvasSize = Enum.AutomaticSize.Y
	dopeHost.ScrollingDirection = Enum.ScrollingDirection.Y
	dopeHost.Parent = timelineHost

	-- horizontal scrollbar: scroll through long animations
	hScroll = Instance.new("TextButton")
	hScroll.Name = "HScroll"
	hScroll.Text = ""
	hScroll.AutoButtonColor = false
	hScroll.Size = UDim2.new(1, -LABEL_W, 0, HSCROLL_H)
	hScroll.Position = UDim2.new(0, LABEL_W, 1, -HSCROLL_H)
	hScroll.BackgroundColor3 = Theme.PanelDark
	hScroll.BorderSizePixel = 0
	hScroll.ZIndex = 41
	hScroll.Parent = timelineHost
	hThumb = Instance.new("TextButton")
	hThumb.Name = "Thumb"
	hThumb.Text = ""
	hThumb.AutoButtonColor = true
	hThumb.BackgroundColor3 = Theme.Border
	hThumb.BorderSizePixel = 0
	hThumb.ZIndex = 42
	hThumb.Parent = hScroll
	UIBuilder.Corner(5).Parent = hThumb
	hThumb.MouseButton1Down:Connect(function()
		if not widgetRef then
			return
		end
		if hDrag and hDrag.Conn then
			hDrag.Conn:Disconnect()
		end
		hDrag = { X = widgetRef:GetRelativeMousePosition().X, Start = view.startFrame }
		hDrag.Conn = RunService.RenderStepped:Connect(function()
			local range = TimelineUI._ScrollRange()
			local w = math.max(hScroll.AbsoluteSize.X, 1)
			local dx = widgetRef:GetRelativeMousePosition().X - hDrag.X
			TimelineUI._SetStart(hDrag.Start + dx / w * range)
		end)
	end)
	local function endH(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 and hDrag then
			hDrag.Conn:Disconnect()
			hDrag = nil
		end
	end
	table.insert(connections, hThumb.InputEnded:Connect(endH))
	table.insert(connections, hScroll.InputEnded:Connect(endH))
	table.insert(connections, root.InputEnded:Connect(endH))
	table.insert(connections, UserInputService.InputEnded:Connect(endH))
	hScroll.MouseButton1Down:Connect(function(x)
		-- click on the track: page left / right
		local visible = (timelineHost.AbsoluteSize.X - LABEL_W) / view.pxPerFrame
		local tx = hThumb.AbsolutePosition.X
		TimelineUI._SetStart(view.startFrame + (x < tx and -visible or visible) * 0.9)
	end)

	-- curve editor overlay (covers the dope area only) -----------------
	if CurveEditorUI then
		curveHost = Instance.new("Frame")
		curveHost.Name = "CurveHost"
		curveHost.Size = UDim2.new(1, 0, 1, -(TRANSPORT_H + TRACKBAR_H))
		curveHost.Position = UDim2.new(0, 0, 0, TRANSPORT_H + TRACKBAR_H)
		curveHost.BackgroundColor3 = Theme.Bg
		curveHost.BorderSizePixel = 0
		curveHost.ZIndex = 50
		curveHost.Visible = false
		curveHost.Parent = timelineHost
		CurveEditorUI:SetParentFrame(curveHost)
		CurveEditorUI:BuildToolbar()
		CurveEditorUI.OnHide = function()
			if dopeHost then
				dopeHost.Visible = true
			end
			if rulerHost then
				rulerHost.Visible = true
			end
		end
	end

	-- tools drawer
	if ToolsDrawerUI then
		ToolsDrawerUI:SetParentFrame(toolsHost)
		ToolsDrawerUI:Build()
	end
	local tline = Instance.new("Frame")
	tline.Size = UDim2.new(0, 1, 1, 0)
	tline.BackgroundColor3 = Theme.Border
	tline.BorderSizePixel = 0
	tline.Parent = toolsHost

	-- header content
	TimelineUI._BuildHeader(headerHost)

	TimelineUI._RefreshAll()
	TimelineUI:_BindScrub()
	TimelineUI:_BindShortcuts()

	-- listeners
	table.insert(connections, Ctx.Core.Changed.Event:Connect(function()
		TimelineUI._RefreshAll()
	end))
	table.insert(connections, Ctx.Core.FrameChanged.Event:Connect(function(frame)
		if frameBox and not frameBox:IsFocused() then
			frameBox.Text = tostring(math.floor(frame))
		end
		if timecodeLabel then
			timecodeLabel.Text = Timecode(frame) .. " / " .. Timecode(TimelineEngine:GetProject().TotalFrames)
		end
		-- page the view while playing so the playhead never runs off-screen
		if TimelineEngine:IsPlaying() and dopeHost then
			local width = dopeHost.AbsoluteSize.X
			local x = FrameToX(frame)
			if x > width - 12 or x < LABEL_W then
				view.startFrame = math.max(0, math.floor(frame - 2))
				TimelineUI._RefreshRuler()
				TimelineUI._RefreshDope()
			end
		end
		TimelineUI._UpdatePlayhead(frame)
	end))

	-- Studio selection -> bind the gizmo / update the status line
	table.insert(connections, SelectionService.SelectionChanged:Connect(function()
		TimelineUI._OnStudioSelection()
	end))
	if ViewportGizmos then
		ViewportGizmos.OnBindChanged(function()
			TimelineUI._RefreshStatus()
			TimelineUI._RefreshDope()
			if ToolsDrawerUI then
				task.defer(function()
					pcall(function()
						ToolsDrawerUI:Refresh()
					end)
				end)
			end
		end)
		ViewportGizmos.SetPickResolver(function(part, hitPos)
			local track, joint = ResolvePick(part, hitPos)
			if track and (track.Kind ~= "Rig" or joint) then
				return track, joint
			end
			return nil, nil
		end)
		ViewportGizmos.OnPick(function(target, track, joint)
			if track then
				SetStudioSelection({ target })
				ViewportGizmos.BindTrack(track, joint)
			elseif target then
				-- not animated yet: select it like Studio would (whole rig for characters)
				SetStudioSelection({ RigController.FindRigModel(target) or target })
			else
				SetStudioSelection({})
			end
		end)
	end
	TimelineUI._OnStudioSelection()
	if ProjectHubUI then
		ProjectHubUI.OnStateChanged(function()
			TimelineUI._RefreshProjectLabel()
		end)
	end

	-- re-render when the panel is docked / resized so nothing gets clipped and
	-- key dots stay aligned with the ruler
	local sizeToken = 0
	table.insert(connections, dopeHost:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		sizeToken += 1
		local mine = sizeToken
		task.defer(function()
			if mine ~= sizeToken then
				return
			end
			TimelineUI._RefreshRuler()
			TimelineUI._RefreshDope()
			TimelineUI._UpdatePlayhead(TimelineEngine:GetFrame())
		end)
	end))

	-- widget sizes settle one frame after it becomes visible
	task.defer(function()
		TimelineUI._RefreshAll()
	end)
	task.delay(0.2, function()
		TimelineUI._RefreshAll()
	end)
end

-- =====================================================================
-- Header: brand + quick-animate workflow + project actions
-- =====================================================================
function TimelineUI._BuildHeader(parent)
	-- row 1: brand | workflow buttons | project buttons ------------------
	UIBuilder.Label(parent, "ExpAnimator", {
		Position = UDim2.new(0, 12, 0, 4),
		Size = UDim2.new(0, 120, 0, 22),
		TextSize = 17,
		Font = Theme.FontBold,
		TextColor = Theme.Accent,
	})
	UIBuilder.Label(parent, "STUDIO  v" .. tostring(Constants.VERSION), {
		Position = UDim2.new(0, 13, 0, 24),
		Size = UDim2.new(0, 120, 0, 12),
		TextSize = 9,
		TextColor = Theme.TextDim,
		Font = Theme.FontBold,
	})
	local x = 132
	local function action(text, w, color, textColor, fn, tip)
		local b = UIBuilder.Button(parent, text, {
			Position = UDim2.new(0, x, 0, 6),
			Size = UDim2.new(0, w, 0, 30),
			Color = color or Theme.Card,
			TextColor = textColor or Theme.Text,
			Font = Theme.FontBold,
			TextSize = 12,
			OnClick = fn,
		})
		x += w + 6
		return b
	end
	action("＋ Add Selected", 122, Theme.Accent, Theme.Base, function()
		TimelineUI._AddSelected()
	end)
	action("◆ Key Pose", 96, Theme.Card, Theme.Text, function()
		TimelineUI._CapturePose()
	end)
	action("◆ Key Joint", 96, Theme.Card, Theme.Text, function()
		TimelineUI._KeyBound()
	end)
	autoKeyBtn, autoKeyApply = UIBuilder.ToggleButton(parent, "● AUTO-KEY", {
		Position = UDim2.new(0, x, 0, 6),
		Size = UDim2.new(0, 96, 0, 30),
		ActiveColor = Theme.AutoKeyGlow,
		OnToggle = function(state)
			TimelineEngine:SetAutoKey(state)
			Notify("Auto-Key " .. (state and "ON — every gizmo drag adds a key" or "OFF"), state and "ok" or nil)
		end,
	})
	-- project actions (right)
	local rx = -6
	local function right(text, w, fn)
		rx -= w
		UIBuilder.Button(parent, text, {
			Position = UDim2.new(1, rx, 0, 6),
			Size = UDim2.new(0, w, 0, 30),
			TextSize = 12,
			OnClick = fn,
		})
		rx -= 4
	end
	right("?", 30, function()
		TimelineUI.ShowHotkeys()
	end)
	right("⚙", 30, function()
		TimelineUI.ShowSettings()
	end)
	right("Save", 54, function()
		TimelineUI.SaveProject()
	end)
	right("☰ Projects", 92, function()
		if ProjectHubUI then
			ProjectHubUI.Show()
		end
	end)
	-- project name (click to rename) + unsaved dot
	projectLabel = Instance.new("TextButton")
	projectLabel.Name = "ProjectName"
	projectLabel.Position = UDim2.new(0, x + 6, 0, 6)
	projectLabel.Size = UDim2.new(1, -(x + 6) + rx - 6, 0, 30)
	projectLabel.BackgroundColor3 = Theme.Base
	projectLabel.AutoButtonColor = true
	projectLabel.BorderSizePixel = 0
	projectLabel.Font = Theme.FontBold
	projectLabel.TextSize = 12
	projectLabel.TextColor3 = Theme.Text
	projectLabel.TextXAlignment = Enum.TextXAlignment.Left
	projectLabel.TextTruncate = Enum.TextTruncate.AtEnd
	projectLabel.Text = ""
	projectLabel.Parent = parent
	UIBuilder.Corner(6).Parent = projectLabel
	UIBuilder.Padding(10, 0).Parent = projectLabel
	projectLabel.MouseButton1Click:Connect(function()
		if ProjectHubUI then
			ProjectHubUI.RenameCurrent()
		end
	end)
	TimelineUI._RefreshProjectLabel()

	-- row 2: tools | axis | snapping | live status -----------------------
	local y = 42
	UIBuilder.Label(parent, "TOOL", {
		Position = UDim2.new(0, 12, 0, y),
		Size = UDim2.new(0, 34, 0, 28),
		TextSize = 10,
		Font = Theme.FontBold,
		TextColor = Theme.TextDim,
	})
	local tx = 46
	toolButtons = {}
	local function tool(mode, text, w)
		local b = UIBuilder.Button(parent, text, {
			Position = UDim2.new(0, tx, 0, y),
			Size = UDim2.new(0, w, 0, 28),
			TextSize = 11,
			Font = Theme.FontBold,
			OnClick = function()
				TimelineUI.SetTool(mode)
			end,
		})
		toolButtons[mode] = b
		tx += w + 3
	end
	tool("Select", "Studio", 56)
	tool("Rotate", "⟳ Rotate", 70)
	tool("Move", "✥ Move", 62)
	tool("IK", "IK", 34)
	tx += 6
	axisButton = UIBuilder.Button(parent, "Local", {
		Position = UDim2.new(0, tx, 0, y),
		Size = UDim2.new(0, 52, 0, 28),
		TextSize = 11,
		OnClick = function()
			if ViewportGizmos then
				ViewportGizmos.SetAxisSpace(not ViewportGizmos.GetAxisSpace())
			end
		end,
	})
	tx += 56
	UIBuilder.Dropdown(parent, { "Rot snap: off", "Rot snap: 5°", "Rot snap: 15°", "Rot snap: 45°" }, {
		Position = UDim2.new(0, tx, 0, y + 2),
		Size = UDim2.new(0, 98, 0, 24),
		Placeholder = "Rot snap: off",
		OnChanged = function(v)
			local n = tonumber(string.match(v, "(%d+)")) or 0
			if ViewportGizmos then
				ViewportGizmos.SetSnapping({ Rot = n })
			end
		end,
	})
	tx += 102
	UIBuilder.Dropdown(parent, { "Move snap: off", "Move snap: 0.1", "Move snap: 0.25", "Move snap: 0.5", "Move snap: 1" }, {
		Position = UDim2.new(0, tx, 0, y + 2),
		Size = UDim2.new(0, 108, 0, 24),
		Placeholder = "Move snap: off",
		OnChanged = function(v)
			local n = tonumber(string.match(v, "([%d%.]+)$")) or 0
			if ViewportGizmos then
				ViewportGizmos.SetSnapping({ Move = n })
			end
		end,
	})
	tx += 114
	-- after keying, jump forward N frames (pose-to-pose blocking)
	local stepItems = { "Step: off", "Step: +1", "Step: +2", "Step: +3", "Step: +5", "Step: +10", "Step: +15", "Step: +30" }
	local cur = TimelineEngine.Settings.AdvanceFrames or 0
	local _, stepSet = UIBuilder.Dropdown(parent, stepItems, {
		Position = UDim2.new(0, tx, 0, y + 2),
		Size = UDim2.new(0, 86, 0, 24),
		Placeholder = cur > 0 and ("Step: +" .. tostring(cur)) or "Step: off",
		OnChanged = function(v)
			local n = tonumber(string.match(v, "%+(%d+)")) or 0
			TimelineEngine:SetSetting("AdvanceFrames", n)
			Notify(n > 0 and ("After each key the playhead jumps +" .. n .. " frames" .. (TimelineEngine.Settings.AdvanceOnAutoKey and " (Auto-Key too)" or " (⚙ to include Auto-Key)")) or "Step after key: off", "ok")
		end,
	})
	stepSetRef = stepSet
	tx += 92
	-- live status pill: tells you what is selected / what the gizmo is posing
	local pill = Instance.new("Frame")
	pill.Name = "Status"
	pill.Position = UDim2.new(0, tx, 0, y)
	pill.Size = UDim2.new(1, -(tx + 8), 0, 28)
	pill.BackgroundColor3 = Theme.Base
	pill.BorderSizePixel = 0
	pill.Parent = parent
	UIBuilder.Corner(6).Parent = pill
	UIBuilder.Stroke(Theme.Border, 1).Parent = pill
	statusDot = Instance.new("Frame")
	statusDot.Size = UDim2.new(0, 8, 0, 8)
	statusDot.Position = UDim2.new(0, 9, 0.5, -4)
	statusDot.BackgroundColor3 = Theme.TextDim
	statusDot.BorderSizePixel = 0
	statusDot.Parent = pill
	UIBuilder.Corner(4).Parent = statusDot
	statusLabel = UIBuilder.Label(pill, "", {
		Position = UDim2.new(0, 24, 0, 0),
		Size = UDim2.new(1, -30, 1, 0),
		TextSize = 11,
		TextColor = Theme.Text,
		Truncate = true,
	})
	TimelineUI._RefreshStatus()
end

-- =====================================================================
-- Project label / save / settings
-- =====================================================================
function TimelineUI._RefreshProjectLabel()
	if not (projectLabel and TimelineEngine) then
		return
	end
	local p = TimelineEngine:GetProject()
	local dirty = ProjectHubUI and ProjectHubUI.IsDirty() or false
	local saved = ProjectHubUI and ProjectHubUI.IsSaved() or false
	projectLabel.Text = "📁  " .. tostring(p.Name) .. (dirty and "   ●  unsaved" or (saved and "   ✓ saved" or ""))
	projectLabel.TextColor3 = dirty and Theme.Warn or Theme.Text
end

function TimelineUI.SaveProject()
	if not ProjectHubUI then
		return
	end
	if not ProjectHubUI.IsSaved() and TimelineEngine:GetProject().Name == "Untitled" then
		ProjectHubUI.RenameCurrent()
		return
	end
	ProjectHubUI.Save()
	TimelineUI._RefreshProjectLabel()
end

function TimelineUI.ShowSettings()
	local S = TimelineEngine.Settings
	UIBuilder.Modal(root, "Settings", function(body)
		local function section(t)
			UIBuilder.Label(body, t, { Size = UDim2.new(1, 0, 0, 18), TextSize = 11, Font = Theme.FontBold, TextColor = Theme.Accent })
		end
		local function hint(t)
			local l = UIBuilder.Label(body, t, { Size = UDim2.new(1, 0, 0, 28), TextSize = 10, TextColor = Theme.TextDim, Wrapped = true })
			l.TextYAlignment = Enum.TextYAlignment.Top
		end
		section("KEYING")
		UIBuilder.Checkbox(body, "Snap keys + playhead to whole frames", S.SnapKeys, {
			OnChanged = function(v)
				TimelineEngine:SetSetting("SnapKeys", v)
			end,
		})
		hint("Keying near an existing key (within half a frame) updates that key instead of adding a second one.")
		UIBuilder.Checkbox(body, "New joints start from their rest pose at frame 0", S.HoldFirstKey, {
			OnChanged = function(v)
				TimelineEngine:SetSetting("HoldFirstKey", v)
			end,
		})
		hint("The first key of a joint after frame 0 also keys frame 0, so the move animates in instead of popping.")
		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, 0, 0, 26)
		row.BackgroundTransparency = 1
		row.Parent = body
		UIBuilder.Label(row, "After a key, jump forward", { Size = UDim2.new(0, 180, 1, 0), TextSize = 12 })
		local stepBox = UIBuilder.TextInput(row, "0", { Position = UDim2.new(0, 184, 0, 1), Size = UDim2.new(0, 60, 0, 24), TextSize = 12 })
		stepBox.Text = tostring(S.AdvanceFrames or 0)
		UIBuilder.Label(row, "frames (0 = off)", { Position = UDim2.new(0, 252, 0, 0), Size = UDim2.new(0, 120, 1, 0), TextSize = 11, TextColor = Theme.TextDim })
		stepBox.FocusLost:Connect(function()
			local n = math.clamp(math.floor(tonumber(stepBox.Text) or 0), 0, 1000)
			stepBox.Text = tostring(n)
			TimelineEngine:SetSetting("AdvanceFrames", n)
			if stepSetRef then
				stepSetRef(n > 0 and ("Step: +" .. n) or "Step: off")
			end
		end)
		UIBuilder.Checkbox(body, "…also jump after every Auto-Key", S.AdvanceOnAutoKey, {
			OnChanged = function(v)
				TimelineEngine:SetSetting("AdvanceOnAutoKey", v)
			end,
		})
		local erow = Instance.new("Frame")
		erow.Size = UDim2.new(1, 0, 0, 26)
		erow.BackgroundTransparency = 1
		erow.Parent = body
		UIBuilder.Label(erow, "Easing of new keys", { Size = UDim2.new(0, 180, 1, 0), TextSize = 12 })
		UIBuilder.Dropdown(erow, { "Auto", "Linear", "Sine", "Cubic", "Constant" }, {
			Position = UDim2.new(0, 184, 0, 1),
			Size = UDim2.new(0, 120, 0, 24),
			Placeholder = S.DefaultEasing or "Auto",
			OnChanged = function(v)
				TimelineEngine:SetSetting("DefaultEasing", v)
			end,
		})
		section("PROJECT")
		local arow = Instance.new("Frame")
		arow.Size = UDim2.new(1, 0, 0, 26)
		arow.BackgroundTransparency = 1
		arow.Parent = body
		UIBuilder.Label(arow, "Auto-save", { Size = UDim2.new(0, 180, 1, 0), TextSize = 12 })
		local labels = { [0] = "Off", [30] = "Every 30 s", [60] = "Every minute", [300] = "Every 5 min" }
		UIBuilder.Dropdown(arow, { "Off", "Every 30 s", "Every minute", "Every 5 min" }, {
			Position = UDim2.new(0, 184, 0, 1),
			Size = UDim2.new(0, 140, 0, 24),
			Placeholder = labels[S.AutosaveSeconds or 60] or "Every minute",
			OnChanged = function(v)
				local map = { ["Off"] = 0, ["Every 30 s"] = 30, ["Every minute"] = 60, ["Every 5 min"] = 300 }
				TimelineEngine:SetSetting("AutosaveSeconds", map[v] or 60)
			end,
		})
		hint("Auto-save only writes when something changed; recover it from ☰ Projects.")
	end, { { Text = "Done", Primary = true } }, { Width = 480, Height = 470 })
end

-- =====================================================================
-- Tools + status
-- =====================================================================
function TimelineUI.SetTool(mode)
	if not ViewportGizmos then
		return
	end
	ViewportGizmos.SetToolMode(mode)
	-- pose tools take over viewport clicks so you can pick single limbs
	ViewportGizmos.SetPicking(mode ~= "Select")
	if mode ~= "Select" then
		Notify(mode .. " tool — click a limb / object in the viewport, then drag the handles", "ok")
	end
	TimelineUI._RefreshStatus()
end

local function SetStatus(text, kind)
	if not statusLabel then
		return
	end
	statusLabel.Text = text
	local color = Theme.TextDim
	if kind == "bound" then
		color = Theme.OK
	elseif kind == "selected" then
		color = Theme.Accent
	elseif kind == "warn" then
		color = Theme.Warn
	end
	if statusDot then
		statusDot.BackgroundColor3 = color
	end
end

function TimelineUI._RefreshStatus()
	if not (ViewportGizmos and TimelineEngine) then
		return
	end
	local mode = ViewportGizmos.GetToolMode()
	local picking = ViewportGizmos.IsPicking()
	for m, b in pairs(toolButtons) do
		local on = m == mode
		b.BackgroundColor3 = on and (picking or m == "Select") and Theme.Accent or (on and Theme.AccentDim or Theme.Card)
		b.TextColor3 = on and Theme.Base or Theme.Text
	end
	if axisButton then
		axisButton.Text = ViewportGizmos.GetAxisSpace() and "World" or "Local"
	end
	local track, joint = ViewportGizmos.GetBound()
	if track then
		if track.Kind == "Rig" then
			if joint then
				local ch = track.Channels and track.Channels[joint]
				local keyed = ch and TimelineEngine:KeyAt(track.Id, joint, TimelineEngine:GetFrame()) ~= nil
				local hint = TimelineEngine:IsAutoKey() and "Auto-Key is ON — just drag" or (keyed and "keyed here ◆ — drag to change, Enter to re-key" or "drag the handles, then Enter / ◆ Key Joint")
				SetStatus(("Posing  %s › %s   —   %s"):format(track.Name, joint, mode == "Select" and "pick ⟳ Rotate to see handles" or hint), "bound")
			else
				SetStatus(("Rig  %s   —   %s"):format(track.Name, picking and "click a limb in the viewport to pose it" or "pick ⟳ Rotate, then click a limb (or click a joint row below)"), "selected")
			end
		else
			SetStatus(("Animating  %s   —   move it (gizmo or Studio tools), then ◆ Key Pose"):format(track.Name), "bound")
		end
		return
	end
	local sel = GetSelection()
	if #sel == 0 then
		if #TimelineEngine:GetTracks() == 0 then
			SetStatus("Nothing selected — select a rig, part or model in the viewport / Explorer, then press ＋ Add Selected", "idle")
		else
			SetStatus("Nothing selected — click a limb or object to pose it", "idle")
		end
		return
	end
	local extra = #sel > 1 and ("  (+" .. tostring(#sel - 1) .. " more)") or ""
	SetStatus("Selected " .. Describe(sel[1]) .. extra .. "   —   press ＋ Add Selected to animate it", "warn")
end

function TimelineUI._OnStudioSelection()
	if not (ViewportGizmos and TimelineEngine) then
		return
	end
	local sel = GetSelection()
	local first = sel[1]
	if first then
		local track, joint = ResolvePick(first)
		if track then
			local bt, bj = ViewportGizmos.GetBound()
			if bt ~= track or bj ~= joint then
				ViewportGizmos.BindTrack(track, joint)
			end
			TimelineUI._RefreshStatus()
			return
		end
	end
	-- selection is empty or not animated: drop the gizmo
	local bt = ViewportGizmos.GetBound()
	if bt then
		ViewportGizmos.Unbind()
	end
	TimelineUI._RefreshStatus()
end

-- =====================================================================
-- Transport
-- =====================================================================
function TimelineUI._BuildTransport(parent)
	local x = 6
	local function icon(glyph, w, fn)
		UIBuilder.IconButton(parent, glyph, {
			Position = UDim2.new(0, x, 0, 7),
			Size = UDim2.new(0, w, 0, 24),
			OnClick = fn,
		})
		x += w + 3
	end
	icon("⏮", 26, function()
		TimelineEngine:SetFrame(0)
	end)
	icon("◂", 26, function()
		TimelineEngine:SetFrame(TimelineEngine:GetFrame() - 1)
	end)
	icon("◂K", 30, function()
		TimelineUI._StepKey(-1)
	end)
	playBtn, playSetState = UIBuilder.ToggleButton(parent, "▶", {
		Position = UDim2.new(0, x, 0, 7),
		Size = UDim2.new(0, 38, 0, 24),
		ActiveColor = Theme.OK,
		OnToggle = function(state)
			if state then
				TimelineEngine:Play()
			else
				TimelineEngine:Pause()
			end
			UpdatePlayButton()
		end,
	})
	x += 41
	icon("K▸", 30, function()
		TimelineUI._StepKey(1)
	end)
	icon("▸", 26, function()
		TimelineEngine:SetFrame(TimelineEngine:GetFrame() + 1)
	end)
	icon("■", 26, function()
		TimelineEngine:Stop()
		UpdatePlayButton()
	end)
	loopBtn = UIBuilder.Button(parent, "LOOP", {
		Position = UDim2.new(0, x, 0, 7),
		Size = UDim2.new(0, 58, 0, 24),
		TextSize = 11,
		OnClick = function()
			local p = TimelineEngine:GetProject()
			TimelineEngine:SetLoop(p.LoopIn, p.LoopOut, not p.LoopEnabled)
			TimelineUI._RefreshLoopButton()
		end,
	})
	x += 62
	UIBuilder.Button(parent, "[In", {
		Position = UDim2.new(0, x, 0, 7),
		Size = UDim2.new(0, 34, 0, 24),
		TextSize = 11,
		OnClick = function()
			local p = TimelineEngine:GetProject()
			TimelineEngine:SetLoop(TimelineEngine:GetFrame(), p.LoopOut, p.LoopEnabled)
			Notify("Loop In = " .. tostring(math.floor(TimelineEngine:GetFrame())), "ok")
		end,
	})
	x += 37
	UIBuilder.Button(parent, "Out]", {
		Position = UDim2.new(0, x, 0, 7),
		Size = UDim2.new(0, 36, 0, 24),
		TextSize = 11,
		OnClick = function()
			local p = TimelineEngine:GetProject()
			TimelineEngine:SetLoop(p.LoopIn, TimelineEngine:GetFrame(), p.LoopEnabled)
			Notify("Loop Out = " .. tostring(math.floor(TimelineEngine:GetFrame())), "ok")
		end,
	})
	x += 40
	UIBuilder.Label(parent, "Frame", {
		Position = UDim2.new(0, x, 0, 7),
		Size = UDim2.new(0, 36, 0, 24),
		TextSize = 11,
		TextColor = Theme.TextDim,
	})
	x += 38
	frameBox = UIBuilder.New("TextBox", {
		Parent = parent,
		Position = UDim2.new(0, x, 0, 7),
		Size = UDim2.new(0, 54, 0, 24),
		BackgroundColor3 = Theme.Base,
		TextColor3 = Theme.Text,
		Font = Theme.FontCode,
		TextSize = 13,
		Text = "0",
		BorderSizePixel = 0,
	})
	UIBuilder.Corner(4).Parent = frameBox
	UIBuilder.Stroke(Theme.Border, 1).Parent = frameBox
	frameBox.FocusLost:Connect(function(enter)
		if enter then
			local f = tonumber(frameBox.Text)
			if f then
				TimelineEngine:SetFrame(f)
			end
		end
	end)
	x += 58
	timecodeLabel = UIBuilder.Label(parent, "0:00:00", {
		Position = UDim2.new(0, x, 0, 7),
		Size = UDim2.new(0, 72, 0, 24),
		TextSize = 12,
		Font = Theme.FontCode,
		TextColor = Theme.TextDim,
	})
	x += 76
	UIBuilder.Dropdown(parent, { "0.25x", "0.5x", "1x", "1.5x", "2x" }, {
		Position = UDim2.new(0, x, 0, 7),
		Size = UDim2.new(0, 52, 0, 24),
		Placeholder = "1x",
		OnChanged = function(v)
			TimelineEngine:SetSpeed(tonumber(string.match(v, "[%d%.]+")) or 1)
		end,
	})
	TimelineUI._RefreshLoopButton()
end

function TimelineUI._RefreshLoopButton()
	if not (loopBtn and TimelineEngine and TimelineEngine:GetProject()) then
		return
	end
	local p = TimelineEngine:GetProject()
	loopBtn.Text = p.LoopEnabled and "LOOP ON" or "LOOP"
	loopBtn.BackgroundColor3 = p.LoopEnabled and Theme.OK or Theme.Card
	loopBtn.TextColor3 = p.LoopEnabled and Theme.Base or Theme.TextDim
end

-- =====================================================================
-- Track bar
-- =====================================================================
function TimelineUI._BuildTrackBar(parent)
	UIBuilder.Label(parent, "TRACKS", {
		Position = UDim2.new(0, 10, 0, 0),
		Size = UDim2.new(0, 56, 1, 0),
		TextSize = 10,
		Font = Theme.FontBold,
		TextColor = Theme.TextDim,
	})
	local x = 64
	local function btn(text, w, fn)
		UIBuilder.Button(parent, text, {
			Position = UDim2.new(0, x, 0, 4),
			Size = UDim2.new(0, w, 0, 22),
			TextSize = 10,
			OnClick = fn,
		})
		x += w + 4
	end
	btn("Expand", 54, function()
		for _, t in ipairs(TimelineEngine:GetTracks()) do
			t.Collapsed = false
		end
		TimelineUI._RefreshDope()
	end)
	btn("Collapse", 62, function()
		for _, t in ipairs(TimelineEngine:GetTracks()) do
			t.Collapsed = true
		end
		TimelineUI._RefreshDope()
	end)
	btn("Select All", 68, function()
		TimelineEngine:SelectAll()
		TimelineUI._RefreshDope()
	end)
	btn("Delete", 54, function()
		TimelineEngine:DeleteSelected()
		TimelineUI._RefreshDope()
	end)
	btn("−", 30, function()
		view.pxPerFrame = math.clamp(view.pxPerFrame / 1.25, 0.5, 120)
		TimelineUI._RefreshAll()
	end)
	btn("+", 30, function()
		view.pxPerFrame = math.clamp(view.pxPerFrame * 1.25, 0.5, 120)
		TimelineUI._RefreshAll()
	end)
	btn("Fit", 36, function()
		TimelineUI.AutoFit()
	end)
	-- right: FPS + length
	UIBuilder.Label(parent, "FPS", {
		Position = UDim2.new(1, -150, 0, 0),
		Size = UDim2.new(0, 24, 1, 0),
		TextSize = 10,
		TextColor = Theme.TextDim,
	})
	local _, fpsSet = UIBuilder.Dropdown(parent, { "24", "30", "60", "120" }, {
		Position = UDim2.new(1, -152, 0, 4),
		Size = UDim2.new(0, 46, 0, 22),
		Placeholder = tostring(TimelineEngine:GetProject().FPS or 30),
		OnChanged = function(v)
			TimelineEngine:SetFps(tonumber(v) or 30)
		end,
	})
	fpsSetRef = fpsSet
	UIBuilder.Label(parent, "Length", {
		Position = UDim2.new(1, -102, 0, 0),
		Size = UDim2.new(0, 40, 1, 0),
		TextSize = 10,
		TextColor = Theme.TextDim,
	})
	local lenBox = UIBuilder.TextInput(parent, "120", {
		Position = UDim2.new(1, -62, 0, 4),
		Size = UDim2.new(0, 56, 0, 22),
		TextSize = 11,
	})
	lenBoxRef = lenBox
	lenBox.Text = tostring(TimelineEngine:GetProject().TotalFrames or 120)
	-- applies on Enter AND when you click away (it used to need Enter)
	lenBox.FocusLost:Connect(function()
		local n = tonumber(string.match(lenBox.Text, "[%d%.]+") or "")
		if n and string.find(lenBox.Text, "s$") then
			n = n * (TimelineEngine:GetProject().FPS or 30) -- "4s" = 4 seconds
		end
		if n and n >= 1 then
			TimelineEngine:SetTotalFrames(n)
			TimelineUI.AutoFit()
		end
		lenBox.Text = tostring(TimelineEngine:GetProject().TotalFrames)
	end)
end

-- =====================================================================
-- Quick-animate workflow
-- =====================================================================
function TimelineUI._AddSelected()
	if not TimelineEngine then
		return
	end
	local sel = GetSelection()
	if #sel == 0 then
		Notify("Nothing selected — click a rig / part / model in the viewport or Explorer first", "warn")
		return
	end
	-- a click on a limb selects the limb: animate the whole rig instead
	local targets, seen = {}, {}
	for _, inst in ipairs(sel) do
		local t = RigController.FindRigModel(inst) or inst
		if not seen[t] then
			seen[t] = true
			table.insert(targets, t)
		end
	end
	TimelineEngine:PushUndo("Add Selected")
	local added, rigAdded, already = 0, nil, 0
	for _, inst in ipairs(targets) do
		if FindTrackForTarget(inst) then
			already += 1
		else
			local ok, t = pcall(function()
				return TimelineEngine:AddTrack(inst)
			end)
			if ok and t then
				added += 1
				if t.Kind == "Rig" and not rigAdded then
					rigAdded = t
				end
			elseif not ok then
				warn("[ExpAnimator] AddTrack failed: " .. tostring(t))
			end
		end
	end
	if added > 0 then
		if rigAdded then
			-- jump straight into posing
			TimelineUI.SetTool("Rotate")
			ViewportGizmos.BindTrack(rigAdded, nil)
			Notify(("Added %s — click a limb in the viewport and drag the rings to pose"):format(rigAdded.Name), "ok")
		else
			Notify(("Added %d track(s). Move them, then ◆ Key Pose"):format(added), "ok")
		end
	elseif already > 0 then
		Notify("Already in the timeline", "warn")
	else
		Notify("Nothing could be added (see Output)", "warn")
	end
	TimelineUI._OnStudioSelection()
end

function TimelineUI._CapturePose()
	if not TimelineEngine then
		return
	end
	if #TimelineEngine:GetTracks() == 0 then
		Notify("Add objects first (＋ Add Selected)", "warn")
		return
	end
	if TimelineEngine:CapturePose(TimelineEngine:GetFrame()) > 0 then
		TimelineEngine:AdvanceAfterKey(false)
	end
end

-- Key just what the gizmo is bound to (one joint, or one object)
function TimelineUI._KeyBound()
	if not (TimelineEngine and ViewportGizmos) then
		return
	end
	local track, joint = ViewportGizmos.GetBound()
	if not track then
		Notify("Click a limb / object first (or use ◆ Key Pose to key everything)", "warn")
		return
	end
	if joint then
		local hadKey = TimelineEngine:KeyAt(track.Id, joint, TimelineEngine:KeyFrameNow(), 0.5) ~= nil
		if TimelineEngine:KeyChannel(track.Id, joint, TimelineEngine:GetFrame()) then
			Notify(("%s %s › %s @ %d"):format(hadKey and "Updated" or "Keyed", track.Name, joint, math.floor(TimelineEngine:KeyFrameNow())), "ok")
			TimelineEngine:AdvanceAfterKey(false)
		end
	else
		if TimelineEngine:KeyTrack(track.Id, TimelineEngine:GetFrame()) > 0 then
			TimelineEngine:AdvanceAfterKey(false)
		end
	end
end

function TimelineUI._ConfirmNew()
	if ProjectHubUI then
		ProjectHubUI.NewProjectDialog()
	end
end

function TimelineUI._ShowLoad()
	if ProjectHubUI then
		ProjectHubUI.Show()
	end
end

-- =====================================================================
-- Refresh
-- =====================================================================
function TimelineUI._RefreshAll()
	if not (dopeHost and TimelineEngine and TimelineEngine:GetProject()) then
		return
	end
	-- Undo / opening a project rebuilds the track tables: keep the gizmo on
	-- the CURRENT copy of its track (it used to keep keying a dead copy)
	if ViewportGizmos then
		local bt, bj = ViewportGizmos.GetBound()
		if bt and TimelineEngine:GetTrack(bt.Id) ~= bt then
			local fresh = TimelineEngine:GetTrack(bt.Id)
			if fresh and fresh.Target then
				ViewportGizmos.BindTrack(fresh, bj)
			else
				ViewportGizmos.Unbind()
			end
		end
	end
	TimelineUI._RefreshDope()
	TimelineUI._RefreshRuler()
	TimelineUI._UpdatePlayhead(TimelineEngine:GetFrame())
	TimelineUI._RefreshLoopButton()
	TimelineUI._RefreshProjectLabel()
	local project = TimelineEngine:GetProject()
	if lenBoxRef and not lenBoxRef:IsFocused() then
		lenBoxRef.Text = tostring(project.TotalFrames or 120)
	end
	if fpsSetRef then
		fpsSetRef(tostring(project.FPS or 30))
	end
	if autoKeyApply and TimelineEngine.IsAutoKey then
		autoKeyApply(TimelineEngine:IsAutoKey())
	end
	if ToolsDrawerUI then
		-- defer so a click handler that caused this refresh is not destroyed
		-- while it is still running
		task.defer(function()
			pcall(function()
				ToolsDrawerUI:Refresh()
			end)
		end)
	end
end

local function KeyDragStep()
	if not (keyDrag and widgetRef) then
		return
	end
	local mx = widgetRef:GetRelativeMousePosition().X
	local delta = math.floor((mx - keyDrag.StartX) / view.pxPerFrame + 0.5)
	if delta ~= keyDrag.Delta then
		keyDrag.Delta = delta
		if math.abs(mx - keyDrag.StartX) > 3 then
			keyDrag.Moved = true
		end
		for _, dot in ipairs(keyDrag.Dots) do
			if dot.Parent then
				dot.Position = UDim2.new(0, dot:GetAttribute("BaseX") + delta * view.pxPerFrame, 0.5, 0)
			end
		end
		if keyDrag.Moved then
			Notify(("Move keys %s%d frame(s)"):format(delta >= 0 and "+" or "", delta), nil)
		end
	end
end

local function EndKeyDrag()
	local drag = keyDrag
	keyDrag = nil
	if drag and drag.Conn then
		drag.Conn:Disconnect()
	end
	if not drag then
		return
	end
	if drag.Moved and drag.Delta ~= 0 then
		TimelineEngine:MoveSelected(drag.Delta)
	elseif drag.CollapseTo then
		-- plain click on an already-selected key: select just that key
		TimelineEngine:SetSelection({ [drag.CollapseTo] = true })
	else
		-- fire Changed so the Inspector shows the new selection
		TimelineEngine:SetSelection(TimelineEngine:GetSelection())
	end
end

local function RenderKey(row, track, channelName, key, width)
	local kx = FrameToX(key.Frame)
	if kx < LABEL_W - 8 or kx > width + 8 then
		return
	end
	local selected = TimelineEngine:IsSelected(track.Id, channelName, key.Id)
	local dot = Instance.new("TextButton")
	dot.Name = "Key_" .. tostring(key.Id)
	dot.Size = UDim2.new(0, selected and 12 or 10, 0, selected and 12 or 10)
	dot.AnchorPoint = Vector2.new(0.5, 0.5)
	dot.Position = UDim2.new(0, kx, 0.5, 0)
	dot.BackgroundColor3 = selected and Theme.Accent or (track.Color or Theme.Text)
	dot.BorderSizePixel = 0
	dot.AutoButtonColor = false
	dot.Text = ""
	dot.ZIndex = 5
	dot:SetAttribute("BaseX", kx)
	dot:SetAttribute("Sel", selected)
	local corner = Instance.new("UICorner")
	if key.Easing == "Constant" then
		corner.CornerRadius = UDim.new(0, 1)
	elseif key.Easing == "Linear" then
		corner.CornerRadius = UDim.new(1, 0)
	else
		corner.CornerRadius = UDim.new(0, 2)
		dot.Rotation = 45
	end
	corner.Parent = dot
	if selected then
		local stroke = Instance.new("UIStroke")
		stroke.Color = Color3.new(1, 1, 1)
		stroke.Thickness = 1
		stroke.Parent = dot
	end
	dot.Parent = row
	dot.MouseButton1Up:Connect(function()
		if keyDrag then
			EndKeyDrag()
		end
	end)
	dot.MouseButton1Down:Connect(function()
		local id = track.Id .. "|" .. channelName .. "|" .. tostring(key.Id)
		local now = os.clock()
		local isDouble = (now - lastDotClick < 0.35) and (lastDotClickId == key.Id)
		lastDotClick = now
		lastDotClickId = key.Id
		if isDouble then
			lastDotClickId = ""
			if CurveEditorUI then
				-- hide the dope list so the graph editor is the only thing in
				-- this area (avoids ZIndex fighting with the key dots)
				if dopeHost then
					dopeHost.Visible = false
				end
				if rulerHost then
					rulerHost.Visible = false
				end
				CurveEditorUI:Show(track.Id, channelName)
			end
			return
		end
		local collapseTo = nil
		local sel = TimelineEngine:GetSelection()
		if shiftDown or ctrlDown then
			-- additive toggle, no drag
			TimelineEngine:ToggleSelected(track.Id, channelName, key.Id, true)
			return
		elseif sel[id] then
			collapseTo = id
		else
			TimelineEngine.Selection = { [id] = true }
		end
		-- jump the playhead to the key you grabbed
		TimelineEngine:SetFrame(key.Frame)
		-- collect the dots that will move with the drag (all selected keys)
		local dots = {}
		if dopeHost then
			local selNow = TimelineEngine:GetSelection()
			for _, d in ipairs(dopeHost:GetDescendants()) do
				if d:IsA("TextButton") and string.sub(d.Name, 1, 4) == "Key_" then
					local r = d.Parent
					local rowTrack = r and r:GetAttribute("TrackId")
					local rowChannel = r and r:GetAttribute("Channel")
					if rowTrack and rowChannel and selNow[rowTrack .. "|" .. rowChannel .. "|" .. string.sub(d.Name, 5)] then
						d.BackgroundColor3 = Theme.Accent
						table.insert(dots, d)
					end
				end
			end
		end
		if keyDrag and keyDrag.Conn then
			keyDrag.Conn:Disconnect()
		end
		keyDrag = {
			StartX = widgetRef and widgetRef:GetRelativeMousePosition().X or 0,
			Delta = 0,
			Moved = false,
			Dots = dots,
			CollapseTo = collapseTo,
		}
		keyDrag.Conn = RunService.RenderStepped:Connect(KeyDragStep)
	end)
end

local function RenderChannelRow(track, channelName, channel, width, order)
	local bt, bj = nil, nil
	if ViewportGizmos then
		bt, bj = ViewportGizmos.GetBound()
	end
	local isBound = bt == track and bj == channelName
	local row = Instance.new("Frame")
	row.Name = "Ch_" .. tostring(track.Id) .. "_" .. tostring(channelName)
	row.Size = UDim2.new(1, 0, 0, 20)
	row.BackgroundColor3 = isBound and Theme.AccentDim or Theme.Bg
	row.BackgroundTransparency = isBound and 0.6 or 0.35
	row.BorderSizePixel = 0
	row.LayoutOrder = order
	row:SetAttribute("TrackId", track.Id)
	row:SetAttribute("Channel", channelName)
	row.Parent = dopeHost

	local labelBtn = Instance.new("TextButton")
	labelBtn.Size = UDim2.new(0, LABEL_W, 1, 0)
	labelBtn.BackgroundColor3 = isBound and Theme.AccentDim or Theme.PanelDark
	labelBtn.BackgroundTransparency = isBound and 0.1 or 0.45
	labelBtn.BorderSizePixel = 0
	labelBtn.AutoButtonColor = true
	labelBtn.Text = ""
	labelBtn.ZIndex = 2
	labelBtn.Parent = row
	labelBtn.MouseButton1Click:Connect(function()
		-- clicking a joint row binds the gizmo to it (and selects the limb)
		if not ViewportGizmos then
			return
		end
		if track.Kind == "Rig" and track.Target then
			local rig = TimelineEngine:EnsureRig(track.Target)
			local entry = rig and rig.Joints[channelName]
			if entry and entry.Motor and entry.Motor.Part1 then
				SetStudioSelection({ entry.Motor.Part1 })
			end
			ViewportGizmos.BindTrack(track, channelName)
			if ViewportGizmos.GetToolMode() == "Select" then
				TimelineUI.SetTool("Rotate")
			end
		elseif track.Target then
			SetStudioSelection({ track.Target })
			ViewportGizmos.BindTrack(track, nil)
		end
	end)

	UIBuilder.Label(row, "   " .. tostring(channelName), {
		Position = UDim2.new(0, 22, 0, 0),
		Size = UDim2.new(0, LABEL_W - 50, 1, 0),
		TextSize = 10,
		TextColor = isBound and Theme.Text or Theme.TextDim,
		Font = isBound and Theme.FontBold or Theme.FontMain,
		Truncate = true,
		ZIndex = 3,
	})

	-- ◆ : key this channel at the playhead with its current value
	local keyBtn = Instance.new("TextButton")
	keyBtn.Size = UDim2.new(0, 18, 0, 16)
	keyBtn.Position = UDim2.new(0, LABEL_W - 22, 0, 2)
	keyBtn.BackgroundColor3 = Theme.Base
	keyBtn.Text = "◆"
	keyBtn.TextColor3 = (TimelineEngine:KeyAt(track.Id, channelName, TimelineEngine:GetFrame()) and Theme.Accent) or Theme.TextDim
	keyBtn.TextSize = 10
	keyBtn.Font = Theme.FontBold
	keyBtn.BorderSizePixel = 0
	keyBtn.ZIndex = 4
	keyBtn.Parent = row
	UIBuilder.Corner(3).Parent = keyBtn
	keyBtn.MouseButton1Click:Connect(function()
		TimelineEngine:KeyChannel(track.Id, channelName, TimelineEngine:GetFrame())
	end)

	local sep = Instance.new("Frame")
	sep.Size = UDim2.new(0, 1, 1, 0)
	sep.Position = UDim2.new(0, LABEL_W, 0, 0)
	sep.BackgroundColor3 = Theme.Border
	sep.BorderSizePixel = 0
	sep.ZIndex = 2
	sep.Parent = row

	-- interpolation bars between keys (shows where the motion happens)
	local keys = channel.Keys or {}
	for i = 1, #keys - 1 do
		local x0, x1 = FrameToX(keys[i].Frame), FrameToX(keys[i + 1].Frame)
		x0 = math.max(x0, LABEL_W + 1)
		x1 = math.min(x1, width)
		if x1 > x0 and keys[i].Easing ~= "Constant" then
			local bar = Instance.new("Frame")
			bar.Size = UDim2.new(0, x1 - x0, 0, 2)
			bar.Position = UDim2.new(0, x0, 0.5, -1)
			bar.BackgroundColor3 = track.Color or Theme.Accent
			bar.BackgroundTransparency = 0.55
			bar.BorderSizePixel = 0
			bar.ZIndex = 3
			bar.Parent = row
		end
	end

	for _, key in ipairs(keys) do
		RenderKey(row, track, channelName, key, width)
	end
end

local function RenderTrackRow(track, width, order)
	local row = Instance.new("Frame")
	row.Name = "Track_" .. tostring(track.Id)
	row.Size = UDim2.new(1, 0, 0, 28)
	row.BackgroundColor3 = Theme.Card
	row.BorderSizePixel = 0
	row.LayoutOrder = order
	row.Parent = dopeHost
	UIBuilder.Corner(4).Parent = row

	local labelBg = Instance.new("Frame")
	labelBg.Size = UDim2.new(0, LABEL_W, 1, 0)
	labelBg.BackgroundColor3 = Theme.PanelDark
	labelBg.BorderSizePixel = 0
	labelBg.ZIndex = 2
	labelBg.Parent = row

	local badge = Instance.new("Frame")
	badge.Size = UDim2.new(0, 4, 1, 0)
	badge.BackgroundColor3 = track.Color or Theme.Accent
	badge.BorderSizePixel = 0
	badge.ZIndex = 3
	badge.Parent = row

	local chev = Instance.new("TextButton")
	chev.Size = UDim2.new(0, 16, 0, 16)
	chev.Position = UDim2.new(0, 8, 0, 6)
	chev.BackgroundTransparency = 1
	chev.Text = track.Collapsed and "▸" or "▾"
	chev.TextColor3 = Theme.TextDim
	chev.TextSize = 12
	chev.Font = Theme.FontBold
	chev.ZIndex = 4
	chev.Parent = row
	chev.MouseButton1Click:Connect(function()
		track.Collapsed = not track.Collapsed
		TimelineUI._RefreshDope()
	end)

	local nameBtn = Instance.new("TextButton")
	nameBtn.Position = UDim2.new(0, 28, 0, 0)
	nameBtn.Size = UDim2.new(0, LABEL_W - 28 - 78, 1, 0)
	nameBtn.BackgroundTransparency = 1
	local missing = TimelineEngine:IsTrackMissing(track)
	nameBtn.Text = (missing and "⚠ " or "") .. track.Name .. (track.Kind ~= "Part" and ("  ·  " .. track.Kind) or "")
	nameBtn.TextColor3 = Theme.Text
	nameBtn.TextSize = 12
	nameBtn.Font = Theme.FontBold
	nameBtn.TextXAlignment = Enum.TextXAlignment.Left
	nameBtn.TextTruncate = Enum.TextTruncate.AtEnd
	nameBtn.ZIndex = 4
	nameBtn.Parent = row
	if missing then
		nameBtn.TextColor3 = Theme.Warn
	end
	nameBtn.MouseButton1Click:Connect(function()
		if TimelineEngine:IsTrackMissing(track) then
			-- relink to whatever is selected in Studio
			local sel = GetSelection()
			local pick = sel[1]
			if pick and track.Kind == "Rig" then
				pick = RigController.FindRigModel(pick) or pick
			end
			if pick then
				TimelineEngine:RelinkTrack(track.Id, pick)
			else
				Notify(("“%s” lost its object. Select the right one in Studio, then click this name again to relink."):format(track.Name), "warn")
			end
			return
		end
		if track.Target and track.Target.Parent then
			SetStudioSelection({ track.Target })
		end
	end)

	local bx = LABEL_W - 76
	local function mini(glyph, on, color, fn)
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(0, 16, 0, 16)
		b.Position = UDim2.new(0, bx, 0, 6)
		b.BackgroundColor3 = on and color or Theme.Base
		b.Text = glyph
		b.TextColor3 = on and Theme.Base or Theme.TextDim
		b.TextSize = 10
		b.Font = Theme.FontBold
		b.BorderSizePixel = 0
		b.ZIndex = 4
		b.Parent = row
		UIBuilder.Corner(3).Parent = b
		b.MouseButton1Click:Connect(fn)
		bx += 18
	end
	mini("◆", false, Theme.Accent, function()
		TimelineEngine:KeyTrack(track.Id, TimelineEngine:GetFrame())
	end)
	mini("S", track.Solo, Theme.OK, function()
		TimelineEngine:SetTrackProps(track.Id, { Solo = not track.Solo })
	end)
	mini("M", track.Muted, Theme.Warn, function()
		TimelineEngine:SetTrackProps(track.Id, { Muted = not track.Muted })
	end)
	mini("×", false, Theme.Danger, function()
		TimelineEngine:PushUndo("Remove Track")
		if ViewportGizmos and ViewportGizmos.GetBound() == track then
			ViewportGizmos.Unbind()
		end
		TimelineEngine:RemoveTrack(track.Id)
	end)

	-- aggregated key ticks on the collapsed track row
	local frames = {}
	for _, channel in pairs(track.Channels or {}) do
		for _, key in ipairs(channel.Keys or {}) do
			frames[key.Frame] = true
		end
	end
	for frame in pairs(frames) do
		local kx = FrameToX(frame)
		if kx >= LABEL_W and kx <= width + 6 then
			local tick = Instance.new("TextButton")
			tick.Size = UDim2.new(0, 8, 0, 16)
			tick.AnchorPoint = Vector2.new(0.5, 0.5)
			tick.Position = UDim2.new(0, kx, 0.5, 0)
			tick.BackgroundColor3 = track.Color or Theme.Accent
			tick.BackgroundTransparency = 0.15
			tick.AutoButtonColor = true
			tick.Text = ""
			tick.BorderSizePixel = 0
			tick.ZIndex = 3
			tick.Parent = row
			UIBuilder.Corner(2).Parent = tick
			tick.MouseButton1Click:Connect(function()
				-- select the whole pose of this track at that frame
				TimelineEngine:SelectKeysAtFrame(frame, track.Id, shiftDown or ctrlDown)
				TimelineEngine:SetFrame(frame)
			end)
		end
	end
end

local function DoRefreshDope()
	local project = TimelineEngine:GetProject()
	dopeHost:ClearAllChildren()
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 1)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = dopeHost

	local tracks = project.Tracks or {}
	local width = math.max(dopeHost.AbsoluteSize.X, 420)

	if #tracks == 0 then
		local empty = UIBuilder.Label(dopeHost, "No tracks yet.\n\n1.  Click a character / part / model in the viewport (or Explorer)\n2.  Press  ＋ Add Selected\n3.  Click a limb and drag the rotate rings\n4.  Press  ◆ Key Joint  (or turn on AUTO-KEY), move the playhead, repeat\n5.  Space to play  ·  Characters tab can spawn a test rig", {
			Size = UDim2.new(1, 0, 0, 150),
			TextSize = 13,
			TextColor = Theme.TextDim,
			Wrapped = true,
			Align = Enum.TextXAlignment.Center,
		})
		empty.LayoutOrder = 1
		return
	end

	local order = 0
	for _, track in ipairs(tracks) do
		order += 1
		RenderTrackRow(track, width, order)
		if not track.Collapsed then
			local channelOrder = track.ChannelOrder
			if not channelOrder or #channelOrder == 0 then
				channelOrder = {}
				for name in pairs(track.Channels or {}) do
					table.insert(channelOrder, name)
				end
				table.sort(channelOrder)
			end
			for _, channelName in ipairs(channelOrder) do
				local channel = track.Channels and track.Channels[channelName]
				if channel then
					order += 1
					RenderChannelRow(track, channelName, channel, width, order)
				end
			end
		end
	end
end

function TimelineUI._RefreshDope()
	if not (dopeHost and TimelineEngine and TimelineEngine:GetProject()) then
		return
	end
	if refreshing then
		return
	end
	refreshing = true
	local ok, err = pcall(DoRefreshDope)
	refreshing = false
	if not ok then
		warn("[ExpAnimator] dope refresh error: " .. tostring(err))
	end
end

-- =====================================================================
-- Ruler + playhead
-- =====================================================================
-- frames the scrollbar spans: whole animation or last key, plus room
function TimelineUI._ScrollRange()
	local p = TimelineEngine:GetProject()
	return math.max(p.TotalFrames or 120, TimelineEngine:LastKeyFrame()) + 20
end

function TimelineUI._SetStart(f)
	local visible = timelineHost and (timelineHost.AbsoluteSize.X - LABEL_W) / view.pxPerFrame or 100
	local maxStart = math.max(0, TimelineUI._ScrollRange() - visible)
	f = math.clamp(f, 0, maxStart)
	if math.abs(f - view.startFrame) < 0.01 then
		return
	end
	view.startFrame = f
	TimelineUI._RefreshRuler()
	TimelineUI._RefreshDope()
	TimelineUI._UpdatePlayhead(TimelineEngine:GetFrame())
end

function TimelineUI._RefreshHScroll()
	if not (hScroll and hThumb and timelineHost) then
		return
	end
	local range = TimelineUI._ScrollRange()
	local visible = (timelineHost.AbsoluteSize.X - LABEL_W) / view.pxPerFrame
	local frac = math.clamp(visible / range, 0.04, 1)
	local pos = math.clamp(view.startFrame / range, 0, 1 - frac)
	hThumb.Size = UDim2.new(frac, 0, 1, -4)
	hThumb.Position = UDim2.new(pos, 0, 0, 2)
	hThumb.Visible = frac < 1
end

function TimelineUI._RefreshRuler()
	if not rulerHost then
		return
	end
	TimelineUI._RefreshHScroll()
	for _, child in ipairs(rulerHost:GetChildren()) do
		if child.Name ~= "LabelArea" then
			child:Destroy()
		end
	end
	local width = math.max(rulerHost.AbsoluteSize.X, 420)
	local px = view.pxPerFrame
	local steps = { 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1200 }
	local step = steps[#steps]
	for _, s in ipairs(steps) do
		if s * px >= 54 then
			step = s
			break
		end
	end
	local first = math.floor(view.startFrame / step) * step
	local f = first
	local guard = 0
	while guard < 500 do
		local x = FrameToX(f)
		if x > width then
			break
		end
		if x >= LABEL_W - 1 then
			local tick = Instance.new("Frame")
			tick.Size = UDim2.new(0, 1, 0, 6)
			tick.Position = UDim2.new(0, x, 0, RULER_H - 6)
			tick.BackgroundColor3 = Theme.Border
			tick.BorderSizePixel = 0
			tick.ZIndex = 3
			tick.Parent = rulerHost
			UIBuilder.Label(rulerHost, tostring(f), {
				Position = UDim2.new(0, x + 3, 0, 1),
				Size = UDim2.new(0, 60, 0, 14),
				TextSize = 10,
				Font = Theme.FontCode,
				TextColor = Theme.TextDim,
				ZIndex = 3,
			})
		end
		f += step
		guard += 1
	end
	local line = Instance.new("Frame")
	line.Size = UDim2.new(1, 0, 0, 1)
	line.Position = UDim2.new(0, 0, 0, RULER_H - 1)
	line.BackgroundColor3 = Theme.Border
	line.BorderSizePixel = 0
	line.ZIndex = 2
	line.Parent = rulerHost
end

local function UpdateEndShade()
	if not timelineHost then
		return
	end
	local total = TimelineEngine:GetProject().TotalFrames or 120
	local x = math.max(FrameToX(total), LABEL_W)
	local shade = timelineHost:FindFirstChild("EndShade")
	if not shade then
		shade = Instance.new("Frame")
		shade.Name = "EndShade"
		shade.BackgroundColor3 = Color3.new(0, 0, 0)
		shade.BackgroundTransparency = 0.45
		shade.BorderSizePixel = 0
		shade.Active = false
		shade.ZIndex = 38
		shade.Parent = timelineHost
		local line = Instance.new("Frame")
		line.Name = "EndLine"
		line.Size = UDim2.new(0, 2, 1, 0)
		line.BackgroundColor3 = Theme.Warn
		line.BorderSizePixel = 0
		line.ZIndex = 39
		line.Parent = shade
		local lbl = Instance.new("TextLabel")
		lbl.Name = "EndLabel"
		lbl.BackgroundTransparency = 1
		lbl.Position = UDim2.new(0, 6, 0, 2)
		lbl.Size = UDim2.new(0, 160, 0, 14)
		lbl.Font = Theme.FontBold
		lbl.TextSize = 10
		lbl.TextColor3 = Theme.Warn
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.ZIndex = 39
		lbl.Parent = shade
	end
	local width = timelineHost.AbsoluteSize.X
	shade.Visible = x < width
	shade.Position = UDim2.new(0, x, 0, TRANSPORT_H + TRACKBAR_H)
	shade.Size = UDim2.new(0, math.max(width - x, 0), 1, -(TRANSPORT_H + TRACKBAR_H + HSCROLL_H))
	local lbl = shade:FindFirstChild("EndLabel")
	if lbl then
		lbl.Text = ("END  %d  (%.2fs)"):format(total, total / math.max(TimelineEngine:GetProject().FPS, 1))
	end
end

function TimelineUI._UpdatePlayhead(frame)
	if not (timelineHost and TimelineEngine and TimelineEngine:GetProject()) then
		return
	end
	UpdateEndShade()
	local x = FrameToX(frame)
	local ph = timelineHost:FindFirstChild("Playhead")
	if x >= LABEL_W then
		if not ph then
			ph = Instance.new("Frame")
			ph.Name = "Playhead"
			ph.BackgroundColor3 = Theme.Playhead
			ph.BorderSizePixel = 0
			ph.ZIndex = 40
			ph.Parent = timelineHost
		end
		ph.Size = UDim2.new(0, 2, 1, -(TRANSPORT_H + TRACKBAR_H + HSCROLL_H))
		ph.Position = UDim2.new(0, x, 0, TRANSPORT_H + TRACKBAR_H)
	elseif ph then
		ph:Destroy()
	end
end

-- =====================================================================
-- Scrub + zoom
-- =====================================================================
local function StopScrub()
	scrubbing = false
	if scrubConn then
		scrubConn:Disconnect()
		scrubConn = nil
	end
end

function TimelineUI:_BindScrub()
	if not (rulerHost and dopeHost) then
		return
	end
	-- NOTE: inside a plugin widget, GuiObject input positions are widget
	-- relative, but UserInputService positions are viewport relative. The old
	-- code mixed them, so scrubbing jumped around. We poll
	-- widget:GetRelativeMousePosition() instead, which is always correct.
	local function beginScrub(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
			return
		end
		task.defer(function()
			if keyDrag then
				return -- a key dot is being dragged, not the playhead
			end
			local mx = widgetRef and widgetRef:GetRelativeMousePosition().X or input.Position.X
			if timelineHost and mx - timelineHost.AbsolutePosition.X < LABEL_W then
				return -- click on the label column
			end
			if TimelineEngine:IsPlaying() then
				TimelineEngine:Pause()
				UpdatePlayButton()
			end
			scrubbing = true
			TimelineUI._ScrubTo(mx)
			if scrubConn then
				scrubConn:Disconnect()
			end
			scrubConn = RunService.RenderStepped:Connect(function()
				if scrubbing and widgetRef then
					TimelineUI._ScrubTo(widgetRef:GetRelativeMousePosition().X)
				end
			end)
		end)
	end
	table.insert(connections, rulerHost.InputBegan:Connect(beginScrub))
	table.insert(connections, dopeHost.InputBegan:Connect(beginScrub))
	local function endInput(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			StopScrub()
			if keyDrag then
				EndKeyDrag()
			end
		end
	end
	for _, host in ipairs({ root, rulerHost, dopeHost, timelineHost }) do
		table.insert(connections, host.InputEnded:Connect(endInput))
	end
	table.insert(connections, UserInputService.InputEnded:Connect(endInput))
	-- mouse wheel on the ruler (or Ctrl+wheel on the tracks) zooms around the
	-- mouse; Shift+wheel pans
	local function wheel(input, isRuler)
		if input.UserInputType ~= Enum.UserInputType.MouseWheel then
			return
		end
		if not (isRuler or ctrlDown or shiftDown) then
			return
		end
		local dir = input.Position.Z > 0 and 1 or -1
		if shiftDown then
			view.startFrame = math.max(0, view.startFrame - dir * 40 / view.pxPerFrame)
		else
			local mx = widgetRef and widgetRef:GetRelativeMousePosition().X or 0
			local localX = mx - (timelineHost and timelineHost.AbsolutePosition.X or 0)
			local anchor = XToFrame(localX)
			view.pxPerFrame = math.clamp(view.pxPerFrame * (dir > 0 and 1.2 or 1 / 1.2), 0.5, 120)
			view.startFrame = math.max(0, anchor - (localX - LABEL_W) / view.pxPerFrame)
		end
		TimelineUI._RefreshRuler()
		TimelineUI._RefreshDope()
		TimelineUI._UpdatePlayhead(TimelineEngine:GetFrame())
	end
	table.insert(connections, rulerHost.InputChanged:Connect(function(input)
		wheel(input, true)
	end))
	table.insert(connections, dopeHost.InputChanged:Connect(function(input)
		wheel(input, false)
	end))
end

function TimelineUI._ScrubTo(absoluteX)
	if not (timelineHost and TimelineEngine and TimelineEngine:GetProject()) then
		return
	end
	local localX = absoluteX - timelineHost.AbsolutePosition.X
	local frame = math.floor(XToFrame(localX) + 0.5)
	local total = TimelineEngine:GetProject().TotalFrames or 300
	frame = math.clamp(frame, 0, total)
	if frame ~= TimelineEngine:GetFrame() then
		TimelineEngine:SetFrame(frame)
	end
end

function TimelineUI.AutoFit()
	if not (dopeHost and TimelineEngine and TimelineEngine:GetProject()) then
		return
	end
	local maxFrame = TimelineEngine:GetProject().TotalFrames or 300
	for _, track in ipairs(TimelineEngine:GetTracks()) do
		for _, channel in pairs(track.Channels or {}) do
			for _, key in ipairs(channel.Keys or {}) do
				maxFrame = math.max(maxFrame, key.Frame)
			end
		end
	end
	maxFrame = math.max(maxFrame, 30)
	local width = math.max(dopeHost.AbsoluteSize.X, 420) - LABEL_W - 16
	view.pxPerFrame = math.clamp(width / maxFrame, 0.5, 60)
	view.startFrame = 0
	TimelineUI._RefreshRuler()
	TimelineUI._RefreshDope()
	TimelineUI._UpdatePlayhead(TimelineEngine:GetFrame())
end

function TimelineUI:SetView(startFrame, pxPerFrame)
	view.startFrame = startFrame or view.startFrame
	view.pxPerFrame = pxPerFrame or view.pxPerFrame
	TimelineUI._RefreshDope()
end

-- =====================================================================
-- Keyboard shortcuts (handled on the widget root)
-- =====================================================================
-- keys that are also safe to handle while the 3D viewport has focus
local VIEWPORT_SAFE = {
	[Enum.KeyCode.Space] = true,
	[Enum.KeyCode.Return] = true,
	[Enum.KeyCode.J] = true,
	[Enum.KeyCode.K] = true,
}

function TimelineUI._HandleKey(input, fromViewport)
	if input.UserInputType ~= Enum.UserInputType.Keyboard then
		return
	end
	local key = input.KeyCode
	if key == Enum.KeyCode.LeftShift or key == Enum.KeyCode.RightShift then
		shiftDown = true
		return
	elseif key == Enum.KeyCode.LeftControl or key == Enum.KeyCode.RightControl then
		ctrlDown = true
		return
	end
	if not (widgetRef and widgetRef.Enabled and TimelineEngine) then
		return
	end
	if fromViewport and not VIEWPORT_SAFE[key] then
		return
	end
	if UserInputService:GetFocusedTextBox() then
		return
	end
	-- the same press can arrive from several frames / UIS: handle it once
	local now = os.clock()
	if lastKeyTime[key] and now - lastKeyTime[key] < 0.06 then
		return
	end
	lastKeyTime[key] = now
	local ctrl, shift = ctrlDown, shiftDown
	pcall(function()
		ctrl = ctrl or input:IsModifierKeyDown(Enum.ModifierKey.Ctrl)
		shift = shift or input:IsModifierKeyDown(Enum.ModifierKey.Shift)
	end)
	if ProjectHubUI and ProjectHubUI.IsVisible() then
		return -- the project screen is open
	end
	local ok, err = pcall(function()
		if ctrl and key == Enum.KeyCode.S then
			TimelineUI.SaveProject()
		elseif ctrl and key == Enum.KeyCode.Z then
			TimelineEngine:Undo()
		elseif ctrl and key == Enum.KeyCode.Y then
			TimelineEngine:Redo()
		elseif ctrl and key == Enum.KeyCode.C then
			TimelineEngine:CopySelection(false)
		elseif ctrl and key == Enum.KeyCode.X then
			TimelineEngine:CutSelection()
		elseif ctrl and key == Enum.KeyCode.V and shift then
			TimelineEngine:PasteIntoTrack(TimelineUI._FirstRigTrackId(), TimelineEngine:GetFrame())
		elseif ctrl and key == Enum.KeyCode.V then
			TimelineEngine:Paste(TimelineEngine:GetFrame())
		elseif ctrl and key == Enum.KeyCode.A then
			TimelineEngine:SelectAll()
		elseif ctrl and key == Enum.KeyCode.G then
			TimelineEngine:Group()
		elseif ctrl and key == Enum.KeyCode.U then
			TimelineEngine:Ungroup()
		elseif ctrl and key == Enum.KeyCode.R then
			TimelineEngine:MirrorPose()
		elseif ctrl and key == Enum.KeyCode.H then
			TimelineUI.ToggleCinemaHide()
		elseif shift and key == Enum.KeyCode.H then
			if ViewportGizmos then
				ViewportGizmos.ToggleVisible()
			end
		elseif key == Enum.KeyCode.Space then
			if TimelineEngine:IsPlaying() then
				TimelineEngine:Pause()
			else
				TimelineEngine:Play()
			end
			UpdatePlayButton()
		elseif key == Enum.KeyCode.Return or key == Enum.KeyCode.KeypadEnter or key == Enum.KeyCode.Equals or key == Enum.KeyCode.KeypadPlus then
			if shift then
				TimelineUI._CapturePose()
			else
				TimelineUI._KeyBound()
			end
		elseif key == Enum.KeyCode.One or key == Enum.KeyCode.Home then
			TimelineEngine:SetFrame(0)
		elseif key == Enum.KeyCode.End then
			TimelineEngine:SetFrame(math.max(TimelineEngine:LastKeyFrame(), 0))
		elseif key == Enum.KeyCode.Four or key == Enum.KeyCode.Left or key == Enum.KeyCode.Comma then
			TimelineEngine:SetFrame(TimelineEngine:GetFrame() - (shift and 10 or 1))
		elseif key == Enum.KeyCode.Six or key == Enum.KeyCode.Right or key == Enum.KeyCode.Period then
			TimelineEngine:SetFrame(TimelineEngine:GetFrame() + (shift and 10 or 1))
		elseif key == Enum.KeyCode.J then
			TimelineUI._StepKey(-1)
		elseif key == Enum.KeyCode.K then
			TimelineUI._StepKey(1)
		elseif key == Enum.KeyCode.Tab then
			local p = TimelineEngine:GetProject()
			TimelineEngine:SetLoop(p.LoopIn, p.LoopOut, not p.LoopEnabled)
			TimelineUI._RefreshLoopButton()
		elseif key == Enum.KeyCode.LeftBracket then
			local p = TimelineEngine:GetProject()
			TimelineEngine:SetLoop(TimelineEngine:GetFrame(), p.LoopOut, p.LoopEnabled)
		elseif key == Enum.KeyCode.RightBracket then
			local p = TimelineEngine:GetProject()
			TimelineEngine:SetLoop(p.LoopIn, TimelineEngine:GetFrame(), p.LoopEnabled)
		elseif key == Enum.KeyCode.Delete or key == Enum.KeyCode.Backspace or key == Enum.KeyCode.Minus then
			TimelineEngine:DeleteSelected()
		elseif key == Enum.KeyCode.Escape then
			TimelineEngine:ClearSelection()
		elseif key == Enum.KeyCode.Q then
			TimelineUI.SetTool("Select")
		elseif key == Enum.KeyCode.R then
			TimelineUI.SetTool("Rotate")
		elseif key == Enum.KeyCode.T then
			TimelineUI.SetTool("Move")
		elseif key == Enum.KeyCode.I then
			TimelineUI.SetTool("IK")
		elseif key == Enum.KeyCode.L then
			if ViewportGizmos then
				ViewportGizmos.SetAxisSpace(not ViewportGizmos.GetAxisSpace())
			end
		elseif key == Enum.KeyCode.F then
			TimelineUI.AutoFit()
		elseif key == Enum.KeyCode.B then
			if ViewportGizmos then
				ViewportGizmos.ToggleOnion()
			end
		elseif key == Enum.KeyCode.N then
			if ViewportGizmos then
				ViewportGizmos.StampOnion()
			end
		elseif key == Enum.KeyCode.C then
			if ViewportGizmos then
				ViewportGizmos.DrawCameraFrustum(workspace.CurrentCamera)
			end
		elseif key == Enum.KeyCode.G then
			TimelineUI._ResetPose()
		elseif key == Enum.KeyCode.M then
			TimelineEngine:Split(TimelineEngine:GetFrame())
		elseif key == Enum.KeyCode.Asterisk or key == Enum.KeyCode.KeypadMultiply then
			TimelineUI._AddMarker()
		end
	end)
	if not ok then
		warn("[ExpAnimator] shortcut error: " .. tostring(err))
	end
end

local function HandleKeyUp(input)
	local key = input.KeyCode
	if key == Enum.KeyCode.LeftShift or key == Enum.KeyCode.RightShift then
		shiftDown = false
	elseif key == Enum.KeyCode.LeftControl or key == Enum.KeyCode.RightControl then
		ctrlDown = false
	end
end

function TimelineUI:_BindShortcuts()
	if not root then
		return
	end
	-- Keyboard input inside a plugin widget is delivered to the widget's
	-- GuiObjects (UserInputService only sees the 3D viewport), and GUI events
	-- do not bubble, so listen on every big container. (The old handler read
	-- input.ModifierKeys, which does not exist and errored on every key.)
	for _, host in ipairs({ root, headerHost, timelineHost, dopeHost, rulerHost, toolsHost }) do
		if host then
			table.insert(connections, host.InputBegan:Connect(function(input)
				TimelineUI._HandleKey(input, false)
			end))
			table.insert(connections, host.InputEnded:Connect(HandleKeyUp))
		end
	end
	table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		TimelineUI._HandleKey(input, true)
	end))
	table.insert(connections, UserInputService.InputEnded:Connect(HandleKeyUp))
end

-- =====================================================================
-- Track/key helpers
-- =====================================================================
function TimelineUI._StepKey(dir)
	if not TimelineEngine then
		return
	end
	local frame = TimelineEngine:GetFrame()
	local best = nil
	for _, track in ipairs(TimelineEngine:GetTracks()) do
		for _, channel in pairs(track.Channels or {}) do
			for _, key in ipairs(channel.Keys or {}) do
				if dir > 0 and key.Frame > frame + 0.01 then
					if best == nil or key.Frame < best then
						best = key.Frame
					end
				elseif dir < 0 and key.Frame < frame - 0.01 then
					if best == nil or key.Frame > best then
						best = key.Frame
					end
				end
			end
		end
	end
	if best then
		TimelineEngine:SetFrame(best)
	else
		Notify("No more keys", "warn")
	end
end

function TimelineUI._FirstRigTrackId()
	for _, track in ipairs(TimelineEngine:GetTracks()) do
		if track.Kind == "Rig" then
			return track.Id
		end
	end
	return nil
end

function TimelineUI._FirstChannelOfFirstRig()
	for _, track in ipairs(TimelineEngine:GetTracks()) do
		if track.Kind == "Rig" then
			for channelName in pairs(track.Channels or {}) do
				return channelName
			end
		end
	end
	return nil
end

function TimelineUI._CurrentRigPoseValue()
	for _, track in ipairs(TimelineEngine:GetTracks()) do
		if track.Kind == "Rig" and track.Target then
			local rig = TimelineEngine:EnsureRig(track.Target)
			if rig then
				for _, entry in pairs(rig.Joints) do
					if entry.Motor and entry.Motor.Parent then
						local ok, t = pcall(function()
							return entry.Rest0:Inverse() * entry.Motor.C0
						end)
						if ok then
							return t
						end
					end
				end
			end
		end
	end
	return CFrame.identity
end

function TimelineUI._ToggleSoloSelected()
	local sel = TimelineEngine:SelectedKeys()
	if #sel == 0 then
		return
	end
	local trackId = sel[1].TrackId
	local track = TimelineEngine:GetTrack(trackId)
	if track then
		TimelineEngine:SetTrackProps(trackId, { Solo = not track.Solo })
	end
end

function TimelineUI._ResetPose()
	TimelineEngine:PushUndo("Reset Pose")
	for _, track in ipairs(TimelineEngine:GetTracks()) do
		if track.Kind == "Rig" and track.Target then
			local rig = TimelineEngine:EnsureRig(track.Target)
			if rig then
				RigController.ResetPose(rig)
			end
		end
	end
	Notify("Pose reset", "ok")
end

function TimelineUI._AddMarker()
	local trackId = nil
	for _, track in ipairs(TimelineEngine:GetTracks()) do
		if track.Kind == "Marker" then
			trackId = track.Id
			break
		end
	end
	if not trackId then
		local t = TimelineEngine:AddSpecialTrack("Marker", "Markers")
		trackId = t.Id
	end
	local count = 0
	local track = TimelineEngine:GetTrack(trackId)
	if track and track.Channels.Events then
		count = #track.Channels.Events.Keys + 1
	end
	TimelineEngine:AddKeyframe(trackId, "Events", TimelineEngine:GetFrame(), "", {
		Data = { Name = "Marker" .. tostring(count), Value = "" },
	})
	Notify("Marker added at frame " .. tostring(math.floor(TimelineEngine:GetFrame())), "ok")
end

function TimelineUI.ShowHotkeys()
	UIBuilder.Modal(root, "How to animate + hotkeys", function(body)
		local text = table.concat({
			"WORKFLOW",
			" 1  Click a rig/part (viewport or Explorer) → ＋ Add Selected",
			" 2  ⟳ Rotate tool → click a limb → drag the rings",
			" 3  ◆ Key Joint (Enter) or AUTO-KEY on",
			" 4  Move the playhead, pose again, key again",
			" 5  Space plays.  Export tab → KeyframeSequence",
			"",
			"Space play/pause    Enter key joint   Shift+Enter key pose",
			"←/→ or 4/6 frame (Shift ×10)   J/K prev/next key",
			"Home/End first/last key   Tab loop   [ ] loop in/out",
			"Q Studio tool  R rotate  T move  I IK  L local/world",
			"Del delete keys   Esc deselect   Ctrl+A select all",
			"Drag a key to move it   Shift+click add to selection",
			"Double-click a key → curve editor   F fit timeline",
			"Wheel on ruler = zoom   Shift+wheel = pan",
			"Ctrl+Z/Y undo/redo   Ctrl+C/X/V copy/cut/paste",
			"Ctrl+R mirror pose   G reset pose   M split",
			"B onion skin  N onion stamp   Ctrl+H hide UI",
			"Ctrl+S save project   ☰ Projects = all projects",
			"",
			"SMART KEYING",
			" Keying on/next to an existing key updates it",
			" Step: +N (header) jumps forward after each key",
			" ⚙ Settings: snapping, auto-advance on Auto-Key,",
			"   rest pose at frame 0, default easing, auto-save",
			"",
			"EXPORT (Export tab)",
			" ★ Publish to Roblox = upload, get an animation ID",
			" Save .rbxm file / AnimSaves / CurveAnimation",
		}, "\n")
		local label = UIBuilder.Label(body, text, {
			TextSize = 11,
			Font = Theme.FontCode,
			Wrapped = true,
		})
		label.TextYAlignment = Enum.TextYAlignment.Top
		label.Size = UDim2.new(1, 0, 0, 520)
	end, { { Text = "Close", Primary = true } }, { Width = 560, Height = 520 })
end

-- =====================================================================
-- Cinema hide / refresh / cleanup
-- =====================================================================
function TimelineUI.ToggleCinemaHide()
	cinemaHide = not cinemaHide
	if headerHost then
		headerHost.Visible = not cinemaHide
	end
	if toolsHost then
		toolsHost.Visible = not cinemaHide
	end
	if bodyHost then
		if cinemaHide then
			bodyHost.Position = UDim2.new(0, 0, 0, 0)
			bodyHost.Size = UDim2.new(1, 0, 1, 0)
		else
			bodyHost.Position = UDim2.new(0, 0, 0, HEADER_H)
			bodyHost.Size = UDim2.new(1, 0, 1, -HEADER_H)
		end
	end
	if timelineHost then
		if cinemaHide then
			timelineHost.Size = UDim2.new(1, 0, 1, 0)
		else
			timelineHost.Size = UDim2.new(1, -TOOLS_W, 1, 0)
		end
	end
end

function TimelineUI:Refresh()
	TimelineUI._RefreshAll()
end

function TimelineUI:Cleanup()
	StopScrub()
	if keyDrag and keyDrag.Conn then
		keyDrag.Conn:Disconnect()
	end
	keyDrag = nil
	for _, c in ipairs(connections) do
		pcall(function()
			c:Disconnect()
		end)
	end
	connections = {}
end

return TimelineUI
