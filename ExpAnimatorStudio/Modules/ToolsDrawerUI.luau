--!strict
-- ExpAnimator Studio — ToolsDrawerUI: right drawer (Inspector | Rig Map | Pose Library | Easy Weld | Characters | Export)
local UIBuilder = require(script.Parent.UIBuilder)
local Constants = require(script.Parent.Constants)

local ToolsDrawerUI = {}
local Ctx = nil
local Plugin = nil
local TimelineEngine = nil
local RigController = nil
local PoseLibrary = nil
local EasyWeld = nil
local CharacterInserter = nil
local Exporter = nil
local ViewportGizmos = nil
local ParentFrame = nil

local tabButtons = {}
local tabPages = {}
local activeTab = "Inspector"

local function Notify(message, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(message, kind)
	end
end

-- Clear a tab page WITHOUT destroying its UIListLayout. Using
-- page:ClearAllChildren() here was wiping the layout on every refresh,
-- which made every control stack at (0,0) and become unclickable.
local function ClearPage(page)
	local hasLayout = false
	for _, child in ipairs(page:GetChildren()) do
		if child:IsA("UIListLayout") then
			hasLayout = true
		else
			child:Destroy()
		end
	end
	if not hasLayout then
		local layout = Instance.new("UIListLayout")
		layout.Padding = UDim.new(0, 6)
		layout.SortOrder = Enum.SortOrder.LayoutOrder
		layout.Parent = page
	end
end

function ToolsDrawerUI:Init(pluginRef, ctx, deps)
	Plugin = pluginRef
	Ctx = ctx
	TimelineEngine = deps and deps.TimelineEngine or nil
	RigController = deps and deps.RigController or nil
	PoseLibrary = deps and deps.PoseLibrary or nil
	EasyWeld = deps and deps.EasyWeld or nil
	CharacterInserter = deps and deps.CharacterInserter or nil
	Exporter = deps and deps.Exporter or nil
	ViewportGizmos = deps and deps.ViewportGizmos or nil
	ParentFrame = deps and deps.parentFrame or nil
end

function ToolsDrawerUI:SetParentFrame(frame)
	ParentFrame = frame
end

function ToolsDrawerUI:Build()
	if not ParentFrame then
		return
	end
	ParentFrame:ClearAllChildren()
	tabButtons = {}
	tabPages = {}
	local tabs = { "Inspector", "Rig Map", "Pose Library", "Easy Weld", "Characters", "Export" }
	-- 2 rows x 3 columns so all six tabs fit inside the 280px sidebar
	for i, name in ipairs(tabs) do
		local row = math.floor((i - 1) / 3)
		local col = (i - 1) % 3
		local btn = UIBuilder.Button(ParentFrame, name, {
			Position = UDim2.new(0, 4 + col * 88, 0, 2 + row * 28),
			Size = UDim2.new(0, 84, 0, 24),
			TextSize = 11,
			OnClick = function()
				ToolsDrawerUI.ShowTab(name)
			end,
		})
		btn.BackgroundColor3 = Constants.Theme.Panel
		table.insert(tabButtons, { Name = name, Button = btn })
	end
	local pages = { "Inspector", "RigMap", "Poses", "Weld", "Chars", "Export" }
	for i, pageName in ipairs(pages) do
		local page = Instance.new("ScrollingFrame")
		page.Name = "Tab_" .. pageName
		page.Size = UDim2.new(1, -8, 1, -64)
		page.Position = UDim2.new(0, 4, 0, 60)
		page.BackgroundTransparency = 1
		page.BorderSizePixel = 0
		page.ScrollBarThickness = 6
		page.CanvasSize = UDim2.new(0, 0, 0, 0)
		page.AutomaticCanvasSize = Enum.AutomaticSize.Y
		page.Visible = false
		page.Parent = ParentFrame
		local layout = Instance.new("UIListLayout")
		layout.Padding = UDim.new(0, 6)
		layout.SortOrder = Enum.SortOrder.LayoutOrder
		layout.Parent = page
		tabPages[tabs[i]] = page
	end
	ToolsDrawerUI.ShowTab("Inspector")
end

function ToolsDrawerUI.ShowTab(name)
	activeTab = name
	for _, entry in ipairs(tabButtons) do
		entry.Button.BackgroundColor3 = entry.Name == name and Constants.Theme.Accent or Constants.Theme.Panel
	end
	for tabName, page in pairs(tabPages) do
		page.Visible = tabName == name
	end
	ToolsDrawerUI:Refresh()
end

function ToolsDrawerUI:GetActiveTab()
	return activeTab
end

function ToolsDrawerUI:GetPage(name)
	return tabPages[name]
end

function ToolsDrawerUI:Refresh()
	if not TimelineEngine then
		return
	end
	if activeTab == "Inspector" then
		ToolsDrawerUI._RefreshInspector()
	elseif activeTab == "Rig Map" then
		ToolsDrawerUI._RefreshRigMap()
	elseif activeTab == "Pose Library" then
		ToolsDrawerUI._RefreshPoses()
	elseif activeTab == "Easy Weld" then
		ToolsDrawerUI._RefreshWeld()
	elseif activeTab == "Characters" then
		ToolsDrawerUI._RefreshChars()
	elseif activeTab == "Export" then
		ToolsDrawerUI._RefreshExport()
	end
end

-- =====================================================================
-- Inspector
-- =====================================================================
local function GetFirstSelected()
	if not TimelineEngine then
		return nil
	end
	local sel = TimelineEngine:SelectedKeys()
	return sel[1]
end

function ToolsDrawerUI._RefreshInspector()
	local page = tabPages["Inspector"]
	if not page then
		return
	end
	ClearPage(page)
	if not TimelineEngine then
		return
	end
	local sel = TimelineEngine:SelectedKeys()
	if #sel == 0 then
		local bt, bj = nil, nil
		if ViewportGizmos then
			bt, bj = ViewportGizmos.GetBound()
		end
		if bt then
			UIBuilder.SectionHeader(page, "Gizmo")
			UIBuilder.Label(page, bt.Name .. (bj and (" › " .. bj) or ""), { Size = UDim2.new(1, 0, 0, 20), TextSize = 13, Font = Constants.Theme.FontBold })
			UIBuilder.Button(page, "◆ Key it at frame " .. tostring(math.floor(TimelineEngine:GetFrame())), {
				Size = UDim2.new(1, -6, 0, 28),
				Color = Constants.Theme.Accent,
				TextColor = Constants.Theme.Base,
				OnClick = function()
					if bj then
						TimelineEngine:KeyChannel(bt.Id, bj, TimelineEngine:GetFrame())
					else
						TimelineEngine:KeyTrack(bt.Id, TimelineEngine:GetFrame())
					end
				end,
			})
			if bj and bt.Kind == "Rig" and RigController then
				UIBuilder.Button(page, "Reset this joint", {
					Size = UDim2.new(1, -6, 0, 26),
					OnClick = function()
						TimelineEngine:PushUndo("Reset Joint")
						TimelineEngine:NotifyTransform(bt.Id, bj, CFrame.identity, true)
						if ViewportGizmos then
							ViewportGizmos.Update()
						end
					end,
				})
			end
			-- breakdown / tween between neighbouring keys
			UIBuilder.Label(page, "Breakdown (blend prev → next key)" .. (bj and ("  ·  " .. bj) or ""), {
				Size = UDim2.new(1, 0, 0, 18),
				TextSize = 11,
				TextColor = Constants.Theme.TextDim,
			})
			local function breakdownRow(onlyJoint)
				local row = Instance.new("Frame")
				row.Size = UDim2.new(1, -6, 0, 24)
				row.BackgroundTransparency = 1
				row.Parent = page
				local gl = Instance.new("UIGridLayout")
				gl.CellSize = UDim2.new(0.2, -3, 1, 0)
				gl.CellPadding = UDim2.new(0, 3, 0, 0)
				gl.SortOrder = Enum.SortOrder.LayoutOrder
				gl.Parent = row
				for i, w in ipairs({ 0, 0.25, 0.5, 0.75, 1 }) do
					UIBuilder.Button(row, tostring(math.floor(w * 100)) .. "%", {
						TextSize = 10,
						LayoutOrder = i,
						Color = w == 0.5 and Constants.Theme.AccentDim or Constants.Theme.Card,
						OnClick = function()
							TimelineEngine:Breakdown(bt.Id, w, onlyJoint)
						end,
					})
				end
			end
			if bj then
				breakdownRow(bj)
				UIBuilder.Label(page, "whole " .. (bt.Kind == "Rig" and "rig" or "track") .. ":", {
					Size = UDim2.new(1, 0, 0, 14),
					TextSize = 10,
					TextColor = Constants.Theme.TextDim,
				})
			end
			breakdownRow(nil)
			UIBuilder.Divider(page)
		end
		UIBuilder.SectionHeader(page, "Smart tools")
		UIBuilder.Button(page, "✦ Make everything Auto Smooth", {
			Size = UDim2.new(1, -6, 0, 26),
			OnClick = function()
				TimelineEngine:SmoothAll()
			end,
		})
		UIBuilder.Button(page, "⟲ Make seamless loop", {
			Size = UDim2.new(1, -6, 0, 26),
			OnClick = function()
				TimelineEngine:MakeSeamlessLoop()
			end,
		})
		UIBuilder.Divider(page)
		UIBuilder.Label(page, "No keys selected.\n\n• Click a key dot to select it\n• Shift+click to add more\n• Drag keys left/right to retime\n• Click a track's summary tick to\n   select that whole pose\n• Double-click a key for curves", {
			Size = UDim2.new(1, 0, 0, 120),
			TextSize = 12,
			TextColor = Constants.Theme.TextDim,
			Wrapped = true,
		})
		return
	end
	local first = sel[1]
	UIBuilder.Label(page, string.format("%d key(s) — %s / %s", #sel, first.Track.Name, first.Channel), {
		Size = UDim2.new(1, 0, 0, 20),
		TextSize = 13,
		Font = Constants.Theme.FontBold,
		Truncate = true,
	})
	-- exact frame (moves every selected key by the same offset)
	local frameRow = Instance.new("Frame")
	frameRow.Size = UDim2.new(1, -6, 0, 26)
	frameRow.BackgroundTransparency = 1
	frameRow.Parent = page
	UIBuilder.Label(frameRow, "Frame", { Size = UDim2.new(0, 50, 1, 0), TextSize = 12, TextColor = Constants.Theme.TextDim })
	local frameInput = UIBuilder.TextInput(frameRow, tostring(first.Key.Frame), {
		Position = UDim2.new(0, 52, 0, 2),
		Size = UDim2.new(0, 70, 0, 22),
		OnCommit = function(text)
			local f = tonumber(text)
			if f then
				TimelineEngine:MoveSelected(f - first.Key.Frame)
			end
		end,
	})
	frameInput.Text = tostring(first.Key.Frame)
	UIBuilder.Button(frameRow, "Go to", {
		Position = UDim2.new(0, 128, 0, 2),
		Size = UDim2.new(0, 56, 0, 22),
		TextSize = 11,
		OnClick = function()
			TimelineEngine:SetFrame(first.Key.Frame)
		end,
	})
	UIBuilder.Button(frameRow, "Delete", {
		Position = UDim2.new(0, 190, 0, 2),
		Size = UDim2.new(0, 70, 0, 22),
		TextSize = 11,
		Color = Color3.fromRGB(120, 45, 55),
		OnClick = function()
			TimelineEngine:DeleteSelected()
		end,
	})
	local retime = Instance.new("Frame")
	retime.Size = UDim2.new(1, -6, 0, 26)
	retime.BackgroundTransparency = 1
	retime.Parent = page
	UIBuilder.Label(retime, "Timing", { Size = UDim2.new(0, 50, 1, 0), TextSize = 12, TextColor = Constants.Theme.TextDim })
	UIBuilder.Button(retime, "Faster", {
		Position = UDim2.new(0, 52, 0, 2),
		Size = UDim2.new(0, 64, 0, 22),
		TextSize = 11,
		OnClick = function()
			TimelineEngine:ScaleSelected(0.8)
		end,
	})
	UIBuilder.Button(retime, "Slower", {
		Position = UDim2.new(0, 120, 0, 2),
		Size = UDim2.new(0, 64, 0, 22),
		TextSize = 11,
		OnClick = function()
			TimelineEngine:ScaleSelected(1.25)
		end,
	})
	UIBuilder.Divider(page)
	-- one-click easing presets
	UIBuilder.Label(page, "Quick easing   (current: " .. tostring(first.Key.Easing or "Linear") .. " " .. tostring(first.Key.Direction or "") .. ")", {
		Size = UDim2.new(1, 0, 0, 18),
		TextSize = 11,
		TextColor = Constants.Theme.TextDim,
	})
	local grid = Instance.new("Frame")
	grid.Size = UDim2.new(1, -6, 0, 10)
	grid.AutomaticSize = Enum.AutomaticSize.Y
	grid.BackgroundTransparency = 1
	grid.Parent = page
	local gl = Instance.new("UIGridLayout")
	gl.CellSize = UDim2.new(0.333, -4, 0, 24)
	gl.CellPadding = UDim2.new(0, 4, 0, 4)
	gl.SortOrder = Enum.SortOrder.LayoutOrder
	gl.Parent = grid
	local presets = {
		{ "Linear", "Linear", "InOut" },
		{ "Constant", "Constant", "InOut" },
		{ "Auto Smooth", "Auto", "InOut" },
		{ "Ease In-Out", "Sine", "InOut" },
		{ "Ease In", "Cubic", "In" },
		{ "Ease Out", "Cubic", "Out" },
		{ "Snappy", "Quart", "Out" },
		{ "Back", "Back", "Out" },
		{ "Bounce", "Bounce", "Out" },
		{ "Elastic", "Elastic", "Out" },
	}
	for i, pr in ipairs(presets) do
		local isCur = first.Key.Easing == pr[2] and (pr[2] == "Linear" or pr[2] == "Constant" or first.Key.Direction == pr[3])
		UIBuilder.Button(grid, pr[1], {
			TextSize = 11,
			LayoutOrder = i,
			Color = isCur and Constants.Theme.AccentDim or Constants.Theme.Card,
			OnClick = function()
				TimelineEngine:SetSelectedEasing(pr[2], pr[3])
			end,
		})
	end
	UIBuilder.Divider(page)
	-- easing dropdown
	UIBuilder.Label(page, "Easing Style", { TextSize = 12, TextColor = Constants.Theme.TextDim })
	local easeDropdown, easeSet = UIBuilder.Dropdown(page, Constants.ALL_EASING, {
		Placeholder = first.Key.Easing or "Linear",
		Height = 26,
		OnChanged = function(item)
			TimelineEngine:PushUndo("Set Easing")
			for _, s in ipairs(TimelineEngine:SelectedKeys()) do
				s.Key.Easing = item
				if item == "Bezier" and not s.Key.Bezier then
					s.Key.Bezier = { 0.25, 0.1, 0.75, 0.9 }
				elseif item ~= "Bezier" then
					s.Key.Bezier = nil
				end
			end
			TimelineEngine:SetSelection(TimelineEngine:GetSelection())
		end,
	})
	-- direction dropdown
	UIBuilder.Label(page, "Easing Direction", { TextSize = 12, TextColor = Constants.Theme.TextDim })
	UIBuilder.Dropdown(page, Constants.EASING_DIRECTIONS, {
		Placeholder = first.Key.Direction or "InOut",
		Height = 26,
		OnChanged = function(item)
			TimelineEngine:PushUndo("Set Direction")
			for _, s in ipairs(TimelineEngine:SelectedKeys()) do
				s.Key.Direction = item
			end
		end,
	})
	-- per-kind data editors
	local data = first.Key.Data or {}
	if first.Track.Kind == "Sound" and first.Channel == "Action" then
		UIBuilder.Label(page, "Sound Action", { TextSize = 12, TextColor = Constants.Theme.TextDim })
		UIBuilder.Dropdown(page, Constants.SOUND_ACTIONS, {
			Placeholder = data.Action or "Play",
			Height = 26,
			OnChanged = function(item)
				TimelineEngine:PushUndo("Sound Action")
				for _, s in ipairs(TimelineEngine:SelectedKeys()) do
					s.Key.Data = s.Key.Data or {}
					s.Key.Data.Action = item
				end
			end,
		})
		if data.Action == "Play" then
			UIBuilder.NumberScrub(page, data.Offset or 0, {
				Min = 0, Max = 60, Step = 0.1, Label = "Offset (sec)",
				OnChanged = function(v)
					TimelineEngine:PushUndo("Sound Offset")
					for _, s in ipairs(TimelineEngine:SelectedKeys()) do
						s.Key.Data = s.Key.Data or {}
						s.Key.Data.Offset = v
					end
				end,
			})
			local previewBtn = UIBuilder.Button(page, "Preview Sound", {
				OnClick = function()
					local sound = first.Track.Target
					if sound and sound:IsA("Sound") then
						local clone = sound:Clone()
						clone.Parent = Ctx.AudioHost
						clone.TimePosition = data.Offset or 0
						clone:Play()
						clone.Ended:Connect(function()
							clone:Destroy()
						end)
						task.delay(20, function()
							pcall(function()
								clone:Destroy()
							end)
						end)
					end
				end,
			})
		end
	elseif first.Track.Kind == "Particle" and first.Channel == "Action" then
		UIBuilder.Label(page, "Particle Action", { TextSize = 12, TextColor = Constants.Theme.TextDim })
		UIBuilder.Dropdown(page, Constants.PARTICLE_ACTIONS, {
			Placeholder = data.Action or "Emit",
			Height = 26,
			OnChanged = function(item)
				TimelineEngine:PushUndo("Particle Action")
				for _, s in ipairs(TimelineEngine:SelectedKeys()) do
					s.Key.Data = s.Key.Data or {}
					s.Key.Data.Action = item
				end
			end,
		})
		UIBuilder.Label(page, "Emit Count", { TextSize = 12, TextColor = Constants.Theme.TextDim })
		local emitCount = data.Count or 20
		UIBuilder.NumberScrub(page, emitCount, {
			Min = 0, Max = 500, Step = 1, Label = "Count",
			OnChanged = function(v)
				emitCount = math.floor(v)
				TimelineEngine:PushUndo("Particle Count")
				for _, s in ipairs(TimelineEngine:SelectedKeys()) do
					s.Key.Data = s.Key.Data or {}
					s.Key.Data.Count = math.floor(v)
				end
			end,
		})
		UIBuilder.Button(page, "Test :Emit", {
			OnClick = function()
				local emitter = first.Track.Target
				if emitter and emitter:IsA("ParticleEmitter") then
					emitter:Emit(emitCount)
				end
			end,
		})
	elseif first.Track.Kind == "Marker" and first.Channel == "Events" then
		UIBuilder.Label(page, "Marker Name", { TextSize = 12, TextColor = Constants.Theme.TextDim })
		local nameInput, getName = UIBuilder.TextInput(page, data.Name or "Marker1", {})
		nameInput.Parent = page
		UIBuilder.Label(page, "Marker Value", { TextSize = 12, TextColor = Constants.Theme.TextDim })
		local valInput, getValue = UIBuilder.TextInput(page, tostring(data.Value or ""), {})
		valInput.Parent = page
		UIBuilder.Button(page, "Apply Marker Data", {
			OnClick = function()
				TimelineEngine:PushUndo("Marker Data")
				for _, s in ipairs(TimelineEngine:SelectedKeys()) do
					s.Key.Data = {
						Name = getName(),
						Value = getValue(),
						Event = getName(),
						Payload = getValue(),
					}
				end
				Notify("Marker data applied", "ok")
			end,
		})
	elseif first.Track.Kind == "Subtitle" then
		UIBuilder.Label(page, "Subtitle Text", { TextSize = 12, TextColor = Constants.Theme.TextDim })
		local textInput, getText = UIBuilder.TextInput(page, data.Text or "", { MultiLine = false })
		textInput.Parent = page
		UIBuilder.Label(page, "Chars / second", { TextSize = 12, TextColor = Constants.Theme.TextDim })
		UIBuilder.NumberScrub(page, data.CPS or 15, {
			Min = 0, Max = 120, Step = 1, Label = "CPS",
			OnChanged = function(v)
				data.CPS = math.floor(v)
			end,
		})
		UIBuilder.Label(page, "Y Offset (px)", { TextSize = 12, TextColor = Constants.Theme.TextDim })
		UIBuilder.NumberScrub(page, data.YOffset or 60, {
			Min = 0, Max = 400, Step = 2, Label = "YOffset",
			OnChanged = function(v)
				data.YOffset = v
			end,
		})
		UIBuilder.Button(page, "Apply Subtitle", {
			OnClick = function()
				TimelineEngine:PushUndo("Subtitle Data")
				for _, s in ipairs(TimelineEngine:SelectedKeys()) do
					s.Key.Data = s.Key.Data or {}
					s.Key.Data.Text = getText()
					s.Key.Data.CPS = data.CPS or 15
					s.Key.Data.YOffset = data.YOffset or 60
				end
				Notify("Subtitle applied", "ok")
			end,
		})
	end
end

-- =====================================================================
-- Rig Map
-- =====================================================================
function ToolsDrawerUI._RefreshRigMap()
	local page = tabPages["Rig Map"]
	if not page then
		return
	end
	ClearPage(page)
	if not (TimelineEngine and RigController) then
		return
	end
	-- the rig the gizmo is on, else the first rig track
	local boundTrack, boundJoint = nil, nil
	if ViewportGizmos then
		boundTrack, boundJoint = ViewportGizmos.GetBound()
	end
	local rigTrack = (boundTrack and boundTrack.Kind == "Rig" and boundTrack.Target) and boundTrack or nil
	if not rigTrack then
		for _, track in ipairs(TimelineEngine:GetTracks()) do
			if track.Kind == "Rig" and track.Target then
				rigTrack = track
				break
			end
		end
	end
	if not rigTrack then
		UIBuilder.Label(page, "No rig in the timeline yet.\n\nSelect a character and press\n＋ Add Selected (or spawn one\nin the Characters tab).", {
			Size = UDim2.new(1, 0, 0, 90),
			TextSize = 12,
			TextColor = Constants.Theme.TextDim,
			Wrapped = true,
		})
		return
	end
	local rig = TimelineEngine:EnsureRig(rigTrack.Target)
	if not rig then
		UIBuilder.Label(page, "Rig has no Motor6D joints.", { Size = UDim2.new(1, 0, 0, 24), TextSize = 12, TextColor = Constants.Theme.TextDim })
		return
	end
	UIBuilder.Label(page, rigTrack.Name .. "  (" .. rig.RigType .. ", " .. tostring(#rig.Order) .. " joints)", {
		Size = UDim2.new(1, 0, 0, 20),
		TextSize = 12,
		Font = Constants.Theme.FontBold,
	})
	UIBuilder.Label(page, "Click a joint (or a limb in the viewport) to pose it", {
		Size = UDim2.new(1, 0, 0, 16),
		TextSize = 10,
		TextColor = Constants.Theme.TextDim,
	})
	local mapHost = Instance.new("Frame")
	mapHost.Size = UDim2.new(1, -6, 0, 10)
	mapHost.AutomaticSize = Enum.AutomaticSize.Y
	mapHost.BackgroundColor3 = Constants.Theme.Base
	mapHost.BorderSizePixel = 0
	mapHost.Parent = page
	UIBuilder.Corner(6).Parent = mapHost
	UIBuilder.Padding(4, 4).Parent = mapHost
	local wrap = Instance.new("UIGridLayout")
	wrap.CellSize = UDim2.new(0.5, -3, 0, 24)
	wrap.CellPadding = UDim2.new(0, 4, 0, 4)
	wrap.SortOrder = Enum.SortOrder.LayoutOrder
	wrap.Parent = mapHost
	for order, jointName in ipairs(rig.Order) do
		local channel = rigTrack.Channels[jointName]
		local isKeyed = channel ~= nil and #channel.Keys > 0
		local selected = boundTrack == rigTrack and boundJoint == jointName
		UIBuilder.Button(mapHost, (isKeyed and "◆ " or "") .. jointName, {
			Color = selected and Constants.Theme.Accent or (isKeyed and Constants.Theme.CardHover or Constants.Theme.Card),
			TextColor = selected and Constants.Theme.Base or Constants.Theme.Text,
			TextSize = 10,
			LayoutOrder = order,
			OnClick = function()
				local entry = rig.Joints[jointName]
				if entry and entry.Motor and entry.Motor.Part1 then
					pcall(function()
						game:GetService("Selection"):Set({ entry.Motor.Part1 })
					end)
				end
				if ViewportGizmos then
					ViewportGizmos.BindTrack(rigTrack, jointName)
					if ViewportGizmos.GetToolMode() == "Select" then
						ViewportGizmos.SetToolMode("Rotate")
					end
					ViewportGizmos.SetPicking(true)
				end
			end,
		})
	end
	UIBuilder.Divider(page)
	UIBuilder.Button(page, "◆ Key all posed joints", {
		Size = UDim2.new(1, -6, 0, 26),
		OnClick = function()
			TimelineEngine:KeyTrack(rigTrack.Id, TimelineEngine:GetFrame())
		end,
	})
	local clipRow = Instance.new("Frame")
	clipRow.Size = UDim2.new(1, -6, 0, 26)
	clipRow.BackgroundTransparency = 1
	clipRow.Parent = page
	local cgl = Instance.new("UIGridLayout")
	cgl.CellSize = UDim2.new(0.333, -4, 1, 0)
	cgl.CellPadding = UDim2.new(0, 4, 0, 0)
	cgl.SortOrder = Enum.SortOrder.LayoutOrder
	cgl.Parent = clipRow
	UIBuilder.Button(clipRow, "Copy pose", {
		TextSize = 11,
		LayoutOrder = 1,
		OnClick = function()
			TimelineEngine:CopyPose(rigTrack.Id)
			ToolsDrawerUI._RefreshRigMap()
		end,
	})
	UIBuilder.Button(clipRow, "Paste", {
		TextSize = 11,
		LayoutOrder = 2,
		Color = TimelineEngine:HasPoseClipboard() and Constants.Theme.AccentDim or Constants.Theme.Card,
		OnClick = function()
			TimelineEngine:PastePose(rigTrack.Id, false)
		end,
	})
	UIBuilder.Button(clipRow, "Paste mirrored", {
		TextSize = 11,
		LayoutOrder = 3,
		Color = TimelineEngine:HasPoseClipboard() and Constants.Theme.AccentDim or Constants.Theme.Card,
		OnClick = function()
			TimelineEngine:PastePose(rigTrack.Id, true)
		end,
	})
	UIBuilder.Label(page, "Copy a pose, move the playhead, paste (mirrored = left↔right, great for walk cycles)", {
		Size = UDim2.new(1, -6, 0, 26),
		TextSize = 10,
		TextColor = Constants.Theme.TextDim,
		Wrapped = true,
	})
	UIBuilder.Button(page, "⟲ Make seamless loop", {
		Size = UDim2.new(1, -6, 0, 26),
		OnClick = function()
			TimelineEngine:MakeSeamlessLoop()
		end,
	})
	UIBuilder.Button(page, "Mirror selected keys (Left ↔ Right)", {
		Size = UDim2.new(1, -6, 0, 26),
		OnClick = function()
			TimelineEngine:MirrorPose()
		end,
	})
	UIBuilder.Button(page, "Reset whole rig to rest pose", {
		Size = UDim2.new(1, -6, 0, 26),
		OnClick = function()
			TimelineEngine:PushUndo("Reset Pose")
			RigController.ResetPose(rig)
			if ViewportGizmos then
				ViewportGizmos.Update()
			end
			Notify("Rig reset (keys untouched — scrub to re-apply them)", "ok")
		end,
	})
	UIBuilder.Button(page, "Unbind gizmo", {
		Size = UDim2.new(1, -6, 0, 26),
		OnClick = function()
			if ViewportGizmos then
				ViewportGizmos.Unbind()
			end
		end,
	})
end

-- =====================================================================
-- Pose Library
-- =====================================================================
local blendValue = 1
local mirrorPoses = false

function ToolsDrawerUI._RefreshPoses()
	local page = tabPages["Pose Library"]
	if not (page and PoseLibrary) then
		return
	end
	ClearPage(page)
	UIBuilder.SectionHeader(page, "Pose Library")
	UIBuilder.Slider(page, 0, 1, blendValue, {
		Label = "Blend",
		OnChanged = function(v)
			blendValue = v
		end,
	})
	UIBuilder.Checkbox(page, "Mirror (Left<->Right)", mirrorPoses, {
		OnChanged = function(v)
			mirrorPoses = v
		end,
	})
	UIBuilder.Divider(page)
	local poses = PoseLibrary:ListPoses()
	for _, entry in ipairs(poses) do
		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, 0, 0, 30)
		row.BackgroundTransparency = 1
		row.Parent = page
		UIBuilder.Label(row, (entry.IsCustom and "[custom] " or "") .. entry.Name, {
			TextSize = 12,
			Size = UDim2.new(1, -190, 1, 0),
		})
		UIBuilder.Button(row, "Apply", {
			Position = UDim2.new(1, -180, 0, 3),
			Size = UDim2.new(0, 80, 0, 24),
			OnClick = function()
				local poseMap = PoseLibrary:LoadPose(entry.Name)
				if poseMap then
					PoseLibrary:ApplyPose(poseMap, { Blend = blendValue, Mirror = mirrorPoses })
				end
			end,
		})
		if entry.IsCustom then
			UIBuilder.Button(row, "X", {
				Position = UDim2.new(1, -94, 0, 3),
				Size = UDim2.new(0, 26, 0, 24),
				Color = Color3.fromRGB(140, 50, 50),
				OnClick = function()
					PoseLibrary:DeletePose(entry.Name)
					ToolsDrawerUI._RefreshPoses()
				end,
			})
		end
	end
	UIBuilder.Divider(page)
	local nameInput, getName = UIBuilder.TextInput(page, "Pose name", {})
	UIBuilder.Button(page, "Save Current Pose", {
		OnClick = function()
			local rig = nil
			if TimelineEngine then
				for _, track in ipairs(TimelineEngine:GetTracks()) do
					if track.Kind == "Rig" and track.Target and track.Target.Parent then
						rig = TimelineEngine:EnsureRig(track.Target)
						break
					end
				end
			end
			if rig then
				PoseLibrary:SaveCustomPose(getName(), rig)
				ToolsDrawerUI._RefreshPoses()
			end
		end,
	})
end

-- =====================================================================
-- Easy Weld tab
-- =====================================================================
local weldLimb = "RightHand"

function ToolsDrawerUI._RefreshWeld()
	local page = tabPages["Weld"]
	if not (page and EasyWeld) then
		return
	end
	ClearPage(page)
	UIBuilder.SectionHeader(page, "Easy Weld — acts on Selection")
	UIBuilder.Label(page, "Select 1 model (Clean) or 2 parts (Weld/Join).", { TextSize = 11, TextColor = Constants.Theme.TextDim })
	UIBuilder.Button(page, "Clean Model", {
		OnClick = function()
			local model = ToolsDrawerUI._GetSelectedModel()
			if model then
				EasyWeld.Clean(model)
			end
		end,
	})
	UIBuilder.Button(page, "Weld (2 parts)", {
		OnClick = function()
			local a, b = ToolsDrawerUI._GetSelectedParts()
			if a and b then
				EasyWeld.Weld(a, b)
			end
		end,
	})
	UIBuilder.Button(page, "Join (Motor6D)", {
		OnClick = function()
			local a, b = ToolsDrawerUI._GetSelectedParts()
			if a and b then
				EasyWeld.Join(a, b)
			end
		end,
	})
	UIBuilder.Button(page, "Join In Place", {
		OnClick = function()
			local a, b = ToolsDrawerUI._GetSelectedParts()
			if a and b then
				EasyWeld.JoinInPlace(a, b)
			end
		end,
	})
	UIBuilder.Divider(page)
	UIBuilder.SectionHeader(page, "Attach Prop to Character")
	UIBuilder.Dropdown(page, { "RightHand", "LeftHand", "Torso", "Head" }, {
		Placeholder = weldLimb,
		Height = 26,
		OnChanged = function(item)
			weldLimb = item
		end,
	})
	UIBuilder.Button(page, "Attach Prop", {
		OnClick = function()
			local a, b = ToolsDrawerUI._GetSelectedParts()
			if a and b then
				-- pick prop + character: the part that is inside a Humanoid model is the limb host
				local charA = a:FindFirstAncestorOfClass("Model")
				local charAHasHumanoid = charA and charA:FindFirstChildOfClass("Humanoid") ~= nil
				if charAHasHumanoid then
					EasyWeld.AttachProp(b, charA, weldLimb, true)
				else
					local charB = b:FindFirstAncestorOfClass("Model")
					if charB and charB:FindFirstChildOfClass("Humanoid") then
						EasyWeld.AttachProp(a, charB, weldLimb, true)
					else
						Notify("One part must be inside a character", "danger")
					end
				end
			end
		end,
	})
end

function ToolsDrawerUI._GetSelectedModel()
	local sel = ToolsDrawerUI._GetSelectionInstances()
	for _, inst in ipairs(sel) do
		if inst:IsA("Model") then
			return inst
		end
	end
	if Ctx and Ctx.Notify then
		Ctx.Notify("Select a Model", "warn")
	end
	return nil
end

function ToolsDrawerUI._GetSelectedParts()
	local sel = ToolsDrawerUI._GetSelectionInstances()
	local parts = {}
	for _, inst in ipairs(sel) do
		if inst:IsA("BasePart") then
			table.insert(parts, inst)
		end
	end
	if #parts < 2 then
		if Ctx and Ctx.Notify then
			Ctx.Notify("Select 2 parts", "warn")
		end
		return nil, nil
	end
	return parts[1], parts[2]
end

function ToolsDrawerUI._GetSelectionInstances()
	-- Studio's Selection service (plugin:GetSelectedInstances() does not exist)
	local ok, sel = pcall(function()
		return game:GetService("Selection"):Get()
	end)
	if ok and type(sel) == "table" then
		return sel
	end
	return {}
end

-- =====================================================================
-- Characters tab
-- =====================================================================
local avatarRigType = "R15"

function ToolsDrawerUI._RefreshChars()
	local page = tabPages["Chars"]
	if not (page and CharacterInserter) then
		return
	end
	ClearPage(page)
	UIBuilder.SectionHeader(page, "Spawn Rig")
	UIBuilder.Button(page, "Spawn R6 Rig", {
		OnClick = function()
			CharacterInserter:SpawnRig("R6")
		end,
	})
	UIBuilder.Button(page, "Spawn R15 Rig", {
		OnClick = function()
			CharacterInserter:SpawnRig("R15")
		end,
	})
	UIBuilder.Button(page, "Spawn Block Rig", {
		OnClick = function()
			CharacterInserter:SpawnRig("Block")
		end,
	})
	UIBuilder.Divider(page)
	UIBuilder.SectionHeader(page, "Load Avatar")
	UIBuilder.Dropdown(page, { "R15", "R6" }, {
		Placeholder = avatarRigType,
		Height = 26,
		OnChanged = function(item)
			avatarRigType = item
		end,
	})
	local input, getUsername = UIBuilder.TextInput(page, "Username or UserId", {})
	UIBuilder.Button(page, "Fetch Avatar", {
		OnClick = function()
			CharacterInserter:SpawnAvatar(getUsername(), avatarRigType)
		end,
	})
end

-- =====================================================================
-- Export tab
--   ★ Publish to Roblox   -> KeyframeSequence + Studio's "Save to Roblox"
--                            dialog, which uploads it as an Animation asset
--   Save .rbxm file       -> KeyframeSequence to a file on your PC
--   AnimSaves             -> KeyframeSequence inside the rig (Animation Editor
--                            and other plugins can open it)
--   Animation object      -> paste the uploaded ID, get a ready Animation
-- =====================================================================
local exportPriority = nil
local exportTrackId = nil

local function Section(page, text)
	UIBuilder.SectionHeader(page, text)
end

local function Hint(page, text, h)
	local l = UIBuilder.Label(page, text, {
		Size = UDim2.new(1, -6, 0, h or 30),
		TextSize = 10,
		TextColor = Constants.Theme.TextDim,
		Wrapped = true,
	})
	l.TextYAlignment = Enum.TextYAlignment.Top
	return l
end

local function MakeSequence(project, track)
	local ks, err = Exporter.ExportKeyframeSequence(project, track.Id)
	if not ks then
		Notify("Export failed: " .. tostring(err), "danger")
		return nil
	end
	-- the upload dialog uses the object's name as the asset name
	ks.Name = project.Name .. (#project.Tracks > 1 and (" - " .. track.Name) or "")
	return ks
end

function ToolsDrawerUI._RefreshExport()
	local page = tabPages["Export"]
	if not (page and Exporter and TimelineEngine) then
		return
	end
	ClearPage(page)
	local project = TimelineEngine:GetProject()
	local rigTracks = {}
	for _, track in ipairs(TimelineEngine:GetTracks()) do
		if track.Kind == "Rig" and track.Target and track.Target.Parent then
			table.insert(rigTracks, track)
		end
	end
	local exportTrack = nil
	for _, t in ipairs(rigTracks) do
		if t.Id == exportTrackId then
			exportTrack = t
		end
	end
	exportTrack = exportTrack or rigTracks[1]

	Section(page, "Roblox animation")
	UIBuilder.Label(page, string.format("%s · %d frames · %.2fs @ %d fps%s", project.Name, project.TotalFrames, project.TotalFrames / math.max(project.FPS, 1), project.FPS, project.LoopEnabled and " · looped" or ""), {
		Size = UDim2.new(1, -6, 0, 18),
		TextSize = 11,
		TextColor = Constants.Theme.TextDim,
		Truncate = true,
	})
	if not exportTrack then
		Hint(page, "Animation export needs a rig track. Select a character and press ＋ Add Selected. (Part / camera tracks export with the Cutscene package below.)", 44)
	else
		if #rigTracks > 1 then
			local names = {}
			for _, t in ipairs(rigTracks) do
				table.insert(names, t.Name)
			end
			UIBuilder.Dropdown(page, names, {
				Placeholder = exportTrack.Name,
				Height = 26,
				OnChanged = function(item)
					for _, t in ipairs(rigTracks) do
						if t.Name == item then
							exportTrackId = t.Id
						end
					end
				end,
			})
		end
		local prioRow = Instance.new("Frame")
		prioRow.Size = UDim2.new(1, -6, 0, 26)
		prioRow.BackgroundTransparency = 1
		prioRow.Parent = page
		UIBuilder.Label(prioRow, "Priority", { Size = UDim2.new(0, 60, 1, 0), TextSize = 11, TextColor = Constants.Theme.TextDim })
		local curPrio = exportPriority or (project.Priority and project.Priority.Name) or "Action"
		UIBuilder.Dropdown(prioRow, { "Idle", "Movement", "Action", "Action2", "Action3", "Action4", "Core" }, {
			Position = UDim2.new(0, 62, 0, 1),
			Size = UDim2.new(0, 110, 0, 24),
			Placeholder = curPrio,
			OnChanged = function(item)
				exportPriority = item
				local ok, e = pcall(function()
					return Enum.AnimationPriority[item]
				end)
				if ok and e then
					TimelineEngine:SetPriority(e)
				end
			end,
		})
		UIBuilder.Checkbox(prioRow, "Loop", project.LoopEnabled, {
			Position = UDim2.new(0, 182, 0, 1),
			Size = UDim2.new(0, 80, 0, 24),
			OnChanged = function(v)
				TimelineEngine:SetLoop(project.LoopIn, project.LoopOut, v)
			end,
		})
		local function getTrack()
			for _, t in ipairs(rigTracks) do
				if t.Id == exportTrackId then
					return t
				end
			end
			return rigTracks[1]
		end
		UIBuilder.Button(page, "★  Publish to Roblox…", {
			Size = UDim2.new(1, -6, 0, 32),
			Color = Constants.Theme.Accent,
			TextColor = Constants.Theme.Base,
			Font = Constants.Theme.FontBold,
			OnClick = function()
				local ks = MakeSequence(TimelineEngine:GetProject(), getTrack())
				if not ks then
					return
				end
				pcall(function()
					game:GetService("Selection"):Set({ ks })
				end)
				local ok, err = pcall(function()
					Plugin:SaveSelectedToRoblox()
				end)
				if ok then
					Notify("Roblox upload window opened — after publishing, copy the ID and paste it below", "ok")
				else
					Notify("Could not open the upload window: " .. tostring(err) .. " (the sequence is in the rig's AnimSaves)", "danger")
				end
			end,
		})
		Hint(page, "Opens Studio's upload window. Publish → copy the asset ID → paste it below to get an Animation you can play in scripts.", 30)
		UIBuilder.Button(page, "💾  Save as .rbxm file…", {
			Size = UDim2.new(1, -6, 0, 28),
			OnClick = function()
				local ks = MakeSequence(TimelineEngine:GetProject(), getTrack())
				if not ks then
					return
				end
				pcall(function()
					game:GetService("Selection"):Set({ ks })
				end)
				local ok, saved = pcall(function()
					return Plugin:PromptSaveSelection(ks.Name)
				end)
				if ok and saved ~= false then
					Notify("Saved " .. ks.Name .. " to a file", "ok")
				elseif not ok then
					Notify("File save failed: " .. tostring(saved), "danger")
				end
			end,
		})
		UIBuilder.Button(page, "Export to rig's AnimSaves", {
			Size = UDim2.new(1, -6, 0, 26),
			OnClick = function()
				local ks = MakeSequence(TimelineEngine:GetProject(), getTrack())
				if ks then
					pcall(function()
						game:GetService("Selection"):Set({ ks })
					end)
					Notify("KeyframeSequence saved in " .. getTrack().Name .. ".AnimSaves (selected)", "ok")
				end
			end,
		})
		if #rigTracks > 1 then
			UIBuilder.Button(page, "Export ALL rigs to AnimSaves", {
				Size = UDim2.new(1, -6, 0, 26),
				OnClick = function()
					local n = 0
					for _, t in ipairs(rigTracks) do
						if MakeSequence(TimelineEngine:GetProject(), t) then
							n += 1
						end
					end
					Notify(("Exported %d rig animation(s)"):format(n), "ok")
				end,
			})
		end

		Section(page, "Uploaded? Make an Animation")
		local idRow = Instance.new("Frame")
		idRow.Size = UDim2.new(1, -6, 0, 28)
		idRow.BackgroundTransparency = 1
		idRow.Parent = page
		local idBox = UIBuilder.TextInput(idRow, "Animation ID or rbxassetid://…", {
			Size = UDim2.new(1, -78, 0, 26),
			TextSize = 11,
		})
		UIBuilder.Button(idRow, "Create", {
			Position = UDim2.new(1, -72, 0, 0),
			Size = UDim2.new(0, 72, 0, 26),
			TextSize = 11,
			OnClick = function()
				local id = string.match(idBox.Text, "(%d+)")
				if not id then
					Notify("Paste the numeric animation ID", "warn")
					return
				end
				local rs = game:GetService("ReplicatedStorage")
				local folder = rs:FindFirstChild("ExpAnimations")
				if not folder then
					folder = Instance.new("Folder")
					folder.Name = "ExpAnimations"
					folder.Parent = rs
				end
				local anim = Instance.new("Animation")
				anim.Name = TimelineEngine:GetProject().Name
				anim.AnimationId = "rbxassetid://" .. id
				anim.Parent = folder
				pcall(function()
					game:GetService("Selection"):Set({ anim })
				end)
				Notify("Animation created in ReplicatedStorage.ExpAnimations (selected)", "ok")
			end,
		})
		Hint(page, "In a script: humanoid.Animator:LoadAnimation(ReplicatedStorage.ExpAnimations[\"" .. project.Name .. "\"]):Play()", 30)

		Section(page, "Import")
		UIBuilder.Button(page, "⇩  Import selected KeyframeSequence", {
			Size = UDim2.new(1, -6, 0, 26),
			OnClick = function()
				local ks = nil
				for _, inst in ipairs(ToolsDrawerUI._GetSelectionInstances()) do
					if inst:IsA("KeyframeSequence") then
						ks = inst
						break
					end
				end
				if not ks then
					Notify("Select a KeyframeSequence in the Explorer (e.g. in a rig's AnimSaves)", "warn")
					return
				end
				TimelineEngine:ImportKeyframeSequence(ks, getTrack().Id)
			end,
		})
		Hint(page, "Adds its keys to " .. exportTrack.Name .. " — works with sequences from the Animation Editor, Moon Animator and the Toolbox.", 30)
	end

	Section(page, "Other formats")
	UIBuilder.Button(page, "Export CurveAnimation", {
		Size = UDim2.new(1, -6, 0, 26),
		OnClick = function()
			if exportTrack then
				local ca, err = Exporter.ExportCurveAnimation(TimelineEngine:GetProject(), exportTrack.Id)
				Notify(ca and ("CurveAnimation exported: " .. ca.Name) or ("Export failed: " .. tostring(err)), ca and "ok" or "danger")
			else
				Notify("Needs a rig track", "warn")
			end
		end,
	})
	UIBuilder.Button(page, "Export Cutscene package (all tracks)", {
		Size = UDim2.new(1, -6, 0, 26),
		OnClick = function()
			local folder, err = Exporter.ExportCutscenePackage(TimelineEngine:GetProject())
			Notify(folder and "Cutscene package → ReplicatedStorage.ExpCutscenes" or ("Export failed: " .. tostring(err)), folder and "ok" or "danger")
		end,
	})
	Hint(page, "Cutscene package plays parts, cameras, lighting, sounds and rigs in-game with the included ExpCutscenePlayer module.", 30)
	UIBuilder.Button(page, "Copy project JSON (ServerStorage)", {
		Size = UDim2.new(1, -6, 0, 26),
		OnClick = function()
			local json = TimelineEngine:ExportJson()
			local ok = pcall(function()
				local sv = game:GetService("ServerStorage"):FindFirstChild("ExpAnimatorJSON")
				if sv then
					sv:Destroy()
				end
				sv = Instance.new("StringValue")
				sv.Name = "ExpAnimatorJSON"
				sv.Value = json
				sv.Parent = game:GetService("ServerStorage")
			end)
			Notify(ok and "JSON written to ServerStorage.ExpAnimatorJSON" or "JSON copy failed", ok and "ok" or "danger")
		end,
	})
end

function ToolsDrawerUI:Cleanup()
	tabButtons = {}
	tabPages = {}
end

return ToolsDrawerUI