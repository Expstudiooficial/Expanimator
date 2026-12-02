--!strict
-- ExpAnimator Studio — ProjectHubUI: the start screen / project manager.
--
-- Shown when the panel first opens and from the ☰ Projects button.
--   * every project saved in this place, newest first, with search + sort
--   * Open / Rename / Duplicate / Delete, New project (name, FPS, length)
--   * unsaved-changes guard, auto-save + recovery
--   * import an existing KeyframeSequence as a new project
-- Projects live in ServerStorage.ExpAnimatorSaves (saved with the place).
local UIBuilder = require(script.Parent.UIBuilder)
local Constants = require(script.Parent.Constants)
local RigController = require(script.Parent.RigController)

local SelectionService = game:GetService("Selection")
local HttpService = game:GetService("HttpService")

local ProjectHubUI = {}
local Theme = Constants.Theme

local Ctx = nil
local TimelineEngine = nil
local ProjectManager = nil
local widgetRef = nil
local hub: Frame? = nil
local listHost: ScrollingFrame? = nil
local leftHost: Frame? = nil
local searchBox: TextBox? = nil
local sortMode = "Recent"
local lastSavedJson: string? = nil
local lastSavedName: string? = nil
local stateListeners = {}
local autosaveRunning = false
local connections = {}

local Z = 300 -- hub layer (above the editor, below toasts/dropdowns)
local ZM = 700 -- popups on top of the hub

local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

local function FireState()
	for _, fn in ipairs(stateListeners) do
		pcall(fn)
	end
end

local function TimeAgo(t)
	if not t or t == 0 then
		return "never"
	end
	local d = os.time() - t
	if d < 60 then
		return "just now"
	elseif d < 3600 then
		return tostring(math.floor(d / 60)) .. " min ago"
	elseif d < 86400 then
		return tostring(math.floor(d / 3600)) .. " h ago"
	elseif d < 86400 * 30 then
		return tostring(math.floor(d / 86400)) .. " days ago"
	end
	return os.date("%Y-%m-%d", t)
end

local function SerializeCurrent()
	local ok, json = pcall(function()
		return ProjectManager.SerializeProject(TimelineEngine:GetProject())
	end)
	return ok and json or nil
end

local function HasContent()
	local p = TimelineEngine and TimelineEngine:GetProject()
	return p ~= nil and #(p.Tracks or {}) > 0
end

-- =====================================================================
-- Public state API (used by the editor header)
-- =====================================================================
function ProjectHubUI.OnStateChanged(fn)
	table.insert(stateListeners, fn)
end

function ProjectHubUI.IsDirty()
	if not TimelineEngine then
		return false
	end
	if lastSavedJson == nil then
		return HasContent()
	end
	return SerializeCurrent() ~= lastSavedJson
end

function ProjectHubUI.IsSaved()
	return lastSavedName ~= nil and ProjectManager.ProjectExists(lastSavedName)
end

function ProjectHubUI.CurrentName()
	local p = TimelineEngine and TimelineEngine:GetProject()
	return p and p.Name or "Untitled"
end

local function MarkClean()
	lastSavedJson = SerializeCurrent()
	lastSavedName = TimelineEngine:GetProject().Name
	FireState()
end

function ProjectHubUI.Save(silent)
	if not (TimelineEngine and ProjectManager) then
		return false
	end
	local project = TimelineEngine:GetProject()
	-- first save of a project whose name is taken by ANOTHER project
	if lastSavedName ~= project.Name and ProjectManager.ProjectExists(project.Name) then
		project.Name = ProjectManager.UniqueName(project.Name)
	end
	local ok, err = pcall(function()
		ProjectManager.SaveProject(project, silent)
	end)
	if not ok then
		Notify("Save failed: " .. tostring(err), "danger")
		return false
	end
	MarkClean()
	if hub and hub.Visible then
		ProjectHubUI.Refresh()
	end
	return true
end

-- run `thenFn` after making sure unsaved work is not lost
local function GuardUnsaved(thenFn)
	if not ProjectHubUI.IsDirty() then
		thenFn()
		return
	end
	UIBuilder.Modal(hub or widgetRef, "Unsaved changes", function(body)
		UIBuilder.Label(body, ("“%s” has changes that are not saved."):format(ProjectHubUI.CurrentName()), {
			Size = UDim2.new(1, 0, 0, 40),
			TextSize = 13,
			Wrapped = true,
		})
	end, {
		{ Text = "Cancel" },
		{
			Text = "Don't save",
			Danger = true,
			OnClick = function()
				task.defer(thenFn)
			end,
		},
		{
			Text = "Save",
			Primary = true,
			OnClick = function()
				if ProjectHubUI.Save(true) then
					task.defer(thenFn)
				end
			end,
		},
	}, { ZBase = ZM, Width = 420, Height = 160 })
end

-- =====================================================================
-- Actions
-- =====================================================================
function ProjectHubUI.OpenProject(name)
	GuardUnsaved(function()
		local project = ProjectManager.LoadProject(name)
		if not project then
			return
		end
		TimelineEngine:LoadProjectTable(project)
		pcall(function()
			ProjectManager.ClearHistory()
		end)
		MarkClean()
		ProjectHubUI.Hide()
		local missing = 0
		for _, t in ipairs(project.Tracks) do
			if TimelineEngine:IsTrackMissing(t) then
				missing += 1
			end
		end
		if missing > 0 then
			Notify(("Opened %s — %d track(s) lost their object: select it and click the ⚠ track name to relink"):format(name, missing), "warn")
		else
			Notify("Opened " .. name, "ok")
		end
		if Ctx and Ctx.OnProjectOpened then
			Ctx.OnProjectOpened()
		end
	end)
end

function ProjectHubUI.NewProjectDialog()
	GuardUnsaved(function()
		local sel = SelectionService:Get()
		local nameBox, fpsValue, lenBox = nil, "30", nil
		local addSel = #sel > 0
		UIBuilder.Modal(hub or widgetRef, "New project", function(body)
			UIBuilder.Label(body, "Name", { Size = UDim2.new(1, 0, 0, 16), TextSize = 11, TextColor = Theme.TextDim })
			nameBox = UIBuilder.TextInput(body, "Animation name", { Size = UDim2.new(1, 0, 0, 28), TextSize = 13 })
			local suggested = "Animation"
			if #sel > 0 then
				local rig = RigController.FindRigModel(sel[1])
				suggested = (rig or sel[1]).Name .. " animation"
			end
			nameBox.Text = ProjectManager.UniqueName(suggested)
			local row = Instance.new("Frame")
			row.Size = UDim2.new(1, 0, 0, 46)
			row.BackgroundTransparency = 1
			row.Parent = body
			UIBuilder.Label(row, "FPS", { Size = UDim2.new(0, 80, 0, 16), TextSize = 11, TextColor = Theme.TextDim })
			UIBuilder.Dropdown(row, { "24", "30", "60" }, {
				Position = UDim2.new(0, 0, 0, 18),
				Size = UDim2.new(0, 80, 0, 26),
				Placeholder = "30",
				OnChanged = function(v)
					fpsValue = v
				end,
			})
			UIBuilder.Label(row, "Length (frames)", { Position = UDim2.new(0, 96, 0, 0), Size = UDim2.new(0, 140, 0, 16), TextSize = 11, TextColor = Theme.TextDim })
			lenBox = UIBuilder.TextInput(row, "120", { Position = UDim2.new(0, 96, 0, 18), Size = UDim2.new(0, 90, 0, 26), TextSize = 13 })
			lenBox.Text = "120"
			local secs = UIBuilder.Label(row, "= 4.00 s", { Position = UDim2.new(0, 194, 0, 18), Size = UDim2.new(0, 120, 0, 26), TextSize = 11, TextColor = Theme.TextDim })
			local function upd()
				local n = tonumber(lenBox.Text) or 0
				secs.Text = ("= %.2f s"):format(n / (tonumber(fpsValue) or 30))
			end
			lenBox:GetPropertyChangedSignal("Text"):Connect(upd)
			if #sel > 0 then
				UIBuilder.Checkbox(body, ("Add the current selection (%d object%s)"):format(#sel, #sel == 1 and "" or "s"), addSel, {
					OnChanged = function(v)
						addSel = v
					end,
				})
			else
				UIBuilder.Label(body, "Tip: select a rig / part first and it gets added automatically.", {
					Size = UDim2.new(1, 0, 0, 30),
					TextSize = 11,
					TextColor = Theme.TextDim,
					Wrapped = true,
				})
			end
		end, {
			{ Text = "Cancel" },
			{
				Text = "Create",
				Primary = true,
				OnClick = function()
					local name = ProjectManager.UniqueName(nameBox and nameBox.Text or "Animation")
					local len = math.clamp(math.floor(tonumber(lenBox and lenBox.Text) or 120), 1, 100000)
					TimelineEngine:NewProject(name, tonumber(fpsValue) or 30, len)
					pcall(function()
						ProjectManager.ClearHistory()
					end)
					if addSel and Ctx and Ctx.AddSelected then
						Ctx.AddSelected()
					end
					ProjectHubUI.Save(true)
					ProjectHubUI.Hide()
					Notify(("Created %s  (%d frames @ %s fps)"):format(name, len, fpsValue), "ok")
					if Ctx and Ctx.OnProjectOpened then
						Ctx.OnProjectOpened()
					end
				end,
			},
		}, { ZBase = ZM, Width = 440, Height = 300 })
	end)
end

function ProjectHubUI.RenameDialog(name)
	local box = nil
	UIBuilder.Modal(hub or widgetRef, "Rename project", function(body)
		box = UIBuilder.TextInput(body, "New name", { Size = UDim2.new(1, 0, 0, 28), TextSize = 13 })
		box.Text = name
	end, {
		{ Text = "Cancel" },
		{
			Text = "Rename",
			Primary = true,
			OnClick = function()
				local newName = box and box.Text or name
				if newName == name then
					return
				end
				local isCurrent = lastSavedName == name
				local res, err = ProjectManager.RenameProject(name, newName)
				if not res then
					Notify("Rename failed: " .. tostring(err), "danger")
					return false
				end
				if isCurrent then
					TimelineEngine:GetProject().Name = res
					lastSavedName = res
					lastSavedJson = SerializeCurrent()
					FireState()
				end
				Notify("Renamed to " .. res, "ok")
				ProjectHubUI.Refresh()
				return nil
			end,
		},
	}, { ZBase = ZM, Width = 400, Height = 150 })
end

-- rename the project that is open right now (from the editor header)
function ProjectHubUI.RenameCurrent()
	local current = ProjectHubUI.CurrentName()
	if ProjectHubUI.IsSaved() then
		ProjectHubUI.RenameDialog(current)
		return
	end
	local box = nil
	UIBuilder.Modal(widgetRef, "Name this project", function(body)
		box = UIBuilder.TextInput(body, "Name", { Size = UDim2.new(1, 0, 0, 28), TextSize = 13 })
		box.Text = current
	end, {
		{ Text = "Cancel" },
		{
			Text = "Save",
			Primary = true,
			OnClick = function()
				TimelineEngine:GetProject().Name = ProjectManager.UniqueName(box and box.Text or current)
				ProjectHubUI.Save()
			end,
		},
	}, { ZBase = ZM, Width = 400, Height = 150 })
end

function ProjectHubUI.DeleteDialog(name)
	UIBuilder.Modal(hub or widgetRef, "Delete project?", function(body)
		UIBuilder.Label(body, ("“%s” will be removed from this place. You can undo it with Studio's Undo (Ctrl+Z) right away."):format(name), {
			Size = UDim2.new(1, 0, 0, 54),
			TextSize = 13,
			Wrapped = true,
		})
	end, {
		{ Text = "Cancel" },
		{
			Text = "Delete",
			Danger = true,
			OnClick = function()
				ProjectManager.DeleteProject(name)
				if lastSavedName == name then
					lastSavedName = nil
					lastSavedJson = nil
					FireState()
				end
				ProjectHubUI.Refresh()
			end,
		},
	}, { ZBase = ZM, Width = 420, Height = 170 })
end

function ProjectHubUI.Duplicate(name)
	local newName = ProjectManager.DuplicateProject(name)
	if newName then
		Notify("Duplicated as " .. newName, "ok")
		ProjectHubUI.Refresh()
	end
end

function ProjectHubUI.RecoverAutosave()
	GuardUnsaved(function()
		local project = ProjectManager.RecoverAutoSave()
		if not project then
			Notify("No auto-save found", "warn")
			return
		end
		TimelineEngine:LoadProjectTable(project)
		lastSavedJson = nil -- recovered work counts as unsaved
		lastSavedName = ProjectManager.ProjectExists(project.Name) and project.Name or nil
		FireState()
		ProjectHubUI.Hide()
		Notify("Recovered auto-save of " .. project.Name .. " — press Save to keep it", "ok")
		if Ctx and Ctx.OnProjectOpened then
			Ctx.OnProjectOpened()
		end
	end)
end

-- Selected KeyframeSequence (+ optionally a rig) -> new project
function ProjectHubUI.ImportFromSelection()
	local sel = SelectionService:Get()
	local ks, rig = nil, nil
	for _, inst in ipairs(sel) do
		if inst:IsA("KeyframeSequence") and not ks then
			ks = inst
		elseif not rig then
			rig = RigController.FindRigModel(inst)
		end
	end
	if not ks then
		Notify("Select a KeyframeSequence in the Explorer (and the rig it belongs to)", "warn")
		return
	end
	if not rig and ks.Parent and ks.Parent.Name == "AnimSaves" then
		rig = RigController.FindRigModel(ks.Parent.Parent)
	end
	if not rig then
		Notify("Also select the rig to put the animation on (Ctrl+click it)", "warn")
		return
	end
	GuardUnsaved(function()
		TimelineEngine:NewProject(ProjectManager.UniqueName(ks.Name), TimelineEngine:GetProject().FPS, 120)
		local track = TimelineEngine:AddTrack(rig)
		if track then
			TimelineEngine:ImportKeyframeSequence(ks, track.Id)
		end
		pcall(function()
			ProjectManager.ClearHistory()
		end)
		ProjectHubUI.Save(true)
		ProjectHubUI.Hide()
		if Ctx and Ctx.OnProjectOpened then
			Ctx.OnProjectOpened()
		end
	end)
end

-- =====================================================================
-- UI
-- =====================================================================
local function BigButton(parent, text, sub, color, order, fn)
	local b = UIBuilder.Button(parent, "", {
		Size = UDim2.new(1, 0, 0, sub and 50 or 36),
		Color = color or Theme.Card,
		LayoutOrder = order,
		OnClick = fn,
	})
	UIBuilder.Label(b, text, {
		Position = UDim2.new(0, 12, 0, sub and 6 or 0),
		Size = UDim2.new(1, -20, 0, sub and 20 or 36),
		TextSize = 13,
		Font = Theme.FontBold,
		TextColor = (color == Theme.Accent) and Theme.Base or Theme.Text,
	})
	if sub then
		UIBuilder.Label(b, sub, {
			Position = UDim2.new(0, 12, 0, 26),
			Size = UDim2.new(1, -20, 0, 16),
			TextSize = 10,
			TextColor = (color == Theme.Accent) and Theme.Base or Theme.TextDim,
			Truncate = true,
		})
	end
	return b
end

local function RenderLeft()
	if not leftHost then
		return
	end
	for _, c in ipairs(leftHost:GetChildren()) do
		if not c:IsA("UIListLayout") then
			c:Destroy()
		end
	end
	BigButton(leftHost, "＋  New project", "pick a name, FPS and length", Theme.Accent, 1, function()
		ProjectHubUI.NewProjectDialog()
	end)
	if HasContent() or ProjectHubUI.IsSaved() then
		BigButton(leftHost, "▶  Continue: " .. ProjectHubUI.CurrentName(), ProjectHubUI.IsDirty() and "unsaved changes" or "back to the editor", Theme.Card, 2, function()
			ProjectHubUI.Hide()
		end)
	end
	local info = ProjectManager.AutoSaveInfo()
	if info then
		BigButton(leftHost, "↺  Recover auto-save", tostring(info.Project) .. " · " .. TimeAgo(info.Modified), Theme.Card, 3, function()
			ProjectHubUI.RecoverAutosave()
		end)
	end
	BigButton(leftHost, "⇩  Import KeyframeSequence", "select it (+ its rig) in the Explorer", Theme.Card, 4, function()
		ProjectHubUI.ImportFromSelection()
	end)
	local tip = UIBuilder.Label(leftHost, "Projects are stored inside this place (ServerStorage › ExpAnimatorSaves) — save / publish the place to keep them. Ctrl+S saves the open project.", {
		Size = UDim2.new(1, 0, 0, 70),
		TextSize = 10,
		TextColor = Theme.TextDim,
		Wrapped = true,
	})
	tip.TextYAlignment = Enum.TextYAlignment.Top
	tip.LayoutOrder = 10
end

local function ProjectRow(entry, order)
	local isCurrent = lastSavedName == entry.Name
	local row = Instance.new("TextButton")
	row.Name = "Project_" .. entry.Name
	row.Size = UDim2.new(1, -8, 0, 58)
	row.BackgroundColor3 = isCurrent and Theme.CardHover or Theme.Card
	row.AutoButtonColor = true
	row.Text = ""
	row.BorderSizePixel = 0
	row.LayoutOrder = order
	row.Parent = listHost
	UIBuilder.Corner(8).Parent = row
	UIBuilder.Stroke(isCurrent and Theme.Accent or Theme.Border, 1).Parent = row
	row.MouseButton1Click:Connect(function()
		ProjectHubUI.OpenProject(entry.Name)
	end)
	local bar = Instance.new("Frame")
	bar.Size = UDim2.new(0, 4, 1, -16)
	bar.Position = UDim2.new(0, 6, 0, 8)
	bar.BackgroundColor3 = isCurrent and Theme.Accent or Theme.AccentDim
	bar.BorderSizePixel = 0
	bar.Parent = row
	UIBuilder.Corner(2).Parent = bar
	UIBuilder.Label(row, entry.Name .. (isCurrent and "   ● open" or ""), {
		Position = UDim2.new(0, 18, 0, 8),
		Size = UDim2.new(1, -330, 0, 22),
		TextSize = 14,
		Font = Theme.FontBold,
		Truncate = true,
	})
	local fps = entry.FPS or 30
	local frames = entry.Frames or 0
	local meta = ("%s track%s · %s keys · %d f (%.1fs @ %d fps) · edited %s"):format(
		tostring(entry.Tracks or "?"),
		entry.Tracks == 1 and "" or "s",
		tostring(entry.Keys or "?"),
		frames,
		frames / math.max(fps, 1),
		fps,
		TimeAgo(entry.Modified)
	)
	UIBuilder.Label(row, meta, {
		Position = UDim2.new(0, 18, 0, 30),
		Size = UDim2.new(1, -330, 0, 18),
		TextSize = 11,
		TextColor = Theme.TextDim,
		Truncate = true,
	})
	local x = -8
	local function act(text, w, color, fn)
		x -= w
		UIBuilder.Button(row, text, {
			Position = UDim2.new(1, x, 0.5, -14),
			Size = UDim2.new(0, w, 0, 28),
			Color = color,
			TextColor = (color == Theme.Accent or color == Theme.Danger) and Theme.Base or Theme.Text,
			TextSize = 11,
			Font = Theme.FontBold,
			OnClick = fn,
		})
		x -= 6
	end
	act("Delete", 62, Theme.Danger, function()
		ProjectHubUI.DeleteDialog(entry.Name)
	end)
	act("Duplicate", 76, Theme.Card, function()
		ProjectHubUI.Duplicate(entry.Name)
	end)
	act("Rename", 66, Theme.Card, function()
		ProjectHubUI.RenameDialog(entry.Name)
	end)
	act(isCurrent and "Reopen" or "Open", 64, Theme.Accent, function()
		ProjectHubUI.OpenProject(entry.Name)
	end)
end

function ProjectHubUI.Refresh()
	if not (listHost and ProjectManager) then
		return
	end
	RenderLeft()
	for _, c in ipairs(listHost:GetChildren()) do
		if not c:IsA("UIListLayout") and not c:IsA("UIPadding") then
			c:Destroy()
		end
	end
	local list = ProjectManager.ListProjectsDetailed()
	if sortMode == "Name" then
		table.sort(list, function(a, b)
			return a.Name:lower() < b.Name:lower()
		end)
	elseif sortMode == "Size" then
		table.sort(list, function(a, b)
			return (a.Keys or 0) > (b.Keys or 0)
		end)
	end
	local q = searchBox and string.lower(searchBox.Text) or ""
	local shown = 0
	for i, entry in ipairs(list) do
		if q == "" or string.find(string.lower(entry.Name), q, 1, true) then
			shown += 1
			ProjectRow(entry, i)
		end
	end
	if shown == 0 then
		local empty = UIBuilder.Label(listHost, #list == 0 and "No projects in this place yet.\n\nClick  ＋ New project  to start one." or "No project matches “" .. q .. "”.", {
			Size = UDim2.new(1, -8, 0, 90),
			TextSize = 13,
			TextColor = Theme.TextDim,
			Wrapped = true,
			Align = Enum.TextXAlignment.Center,
		})
		empty.LayoutOrder = 1
	end
end

function ProjectHubUI.Build(widget)
	widgetRef = widget
	local old = widget:FindFirstChild("ProjectHub")
	if old then
		old:Destroy()
	end
	local f = Instance.new("Frame")
	f.Name = "ProjectHub"
	f.Size = UDim2.new(1, 0, 1, 0)
	f.BackgroundColor3 = Theme.Bg
	f.BorderSizePixel = 0
	f.Visible = false
	f.ZIndex = Z
	f.Active = true
	f.Parent = widget
	hub = f
	table.insert(connections, UIBuilder.Lift(f, Z))

	-- title bar
	local top = Instance.new("Frame")
	top.Size = UDim2.new(1, 0, 0, 52)
	top.BackgroundColor3 = Theme.Panel
	top.BorderSizePixel = 0
	top.Parent = f
	UIBuilder.Label(top, "ExpAnimator", {
		Position = UDim2.new(0, 16, 0, 6),
		Size = UDim2.new(0, 200, 0, 24),
		TextSize = 19,
		Font = Theme.FontBold,
		TextColor = Theme.Accent,
	})
	UIBuilder.Label(top, "PROJECTS  ·  v" .. tostring(Constants.VERSION), {
		Position = UDim2.new(0, 17, 0, 30),
		Size = UDim2.new(0, 220, 0, 14),
		TextSize = 10,
		Font = Theme.FontBold,
		TextColor = Theme.TextDim,
	})
	UIBuilder.Button(top, "✕  Close", {
		Position = UDim2.new(1, -96, 0, 11),
		Size = UDim2.new(0, 84, 0, 30),
		TextSize = 12,
		OnClick = function()
			ProjectHubUI.Hide()
		end,
	})

	-- left column
	local left = Instance.new("Frame")
	left.Position = UDim2.new(0, 14, 0, 64)
	left.Size = UDim2.new(0, 250, 1, -76)
	left.BackgroundTransparency = 1
	left.Parent = f
	local ll = UIBuilder.ListLayout(nil, 8)
	ll.Parent = left
	leftHost = left

	-- right: search + sort + list
	local right = Instance.new("Frame")
	right.Position = UDim2.new(0, 278, 0, 64)
	right.Size = UDim2.new(1, -292, 1, -76)
	right.BackgroundTransparency = 1
	right.Parent = f
	searchBox = UIBuilder.TextInput(right, "🔍  Search projects…", {
		Size = UDim2.new(1, -170, 0, 30),
		TextSize = 13,
	})
	table.insert(connections, (searchBox :: TextBox):GetPropertyChangedSignal("Text"):Connect(function()
		ProjectHubUI.Refresh()
	end))
	UIBuilder.Label(right, "Sort", {
		Position = UDim2.new(1, -162, 0, 0),
		Size = UDim2.new(0, 34, 0, 30),
		TextSize = 11,
		TextColor = Theme.TextDim,
	})
	UIBuilder.Dropdown(right, { "Recent", "Name", "Size" }, {
		Position = UDim2.new(1, -126, 0, 2),
		Size = UDim2.new(0, 120, 0, 26),
		Placeholder = sortMode,
		OnChanged = function(v)
			sortMode = v
			ProjectHubUI.Refresh()
		end,
	})
	local list = Instance.new("ScrollingFrame")
	list.Position = UDim2.new(0, 0, 0, 40)
	list.Size = UDim2.new(1, 0, 1, -40)
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 6
	list.CanvasSize = UDim2.new(0, 0, 0, 0)
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.Parent = right
	UIBuilder.ListLayout(nil, 6).Parent = list
	listHost = list
end

-- the editor behind the hub must be fully inert: hidden, paused, no gizmo,
-- no viewport picking (it used to stay clickable behind the menu)
function ProjectHubUI.Show()
	if not hub then
		return
	end
	hub.Visible = true
	if widgetRef then
		local root = widgetRef:FindFirstChild("Root")
		if root then
			root.Visible = false
		end
	end
	if TimelineEngine then
		pcall(function()
			TimelineEngine:Pause()
		end)
	end
	if Ctx and Ctx.OnHubShown then
		pcall(Ctx.OnHubShown)
	end
	ProjectHubUI.Refresh()
end

function ProjectHubUI.Hide()
	if hub then
		hub.Visible = false
	end
	if widgetRef then
		local root = widgetRef:FindFirstChild("Root")
		if root then
			root.Visible = true
		end
	end
	FireState()
end

function ProjectHubUI.IsVisible()
	return hub ~= nil and hub.Visible
end

-- =====================================================================
-- Init + auto-save loop
-- =====================================================================
function ProjectHubUI:Init(pluginRef, ctx, deps)
	Ctx = ctx
	TimelineEngine = deps and deps.TimelineEngine or nil
	ProjectManager = deps and deps.ProjectManager or nil
	if autosaveRunning then
		return
	end
	autosaveRunning = true
	-- timer check on RenderStepped (fires in Edit mode); no busy loop
	local lastSave = os.clock()
	local lastCheck = os.clock()
	table.insert(connections, game:GetService("RunService").RenderStepped:Connect(function()
		local now = os.clock()
		if now - lastCheck < 5 then
			return
		end
		lastCheck = now
		local every = (TimelineEngine and TimelineEngine.Settings and TimelineEngine.Settings.AutosaveSeconds) or 60
		if every > 0 and now - lastSave >= every then
			lastSave = now
			if ProjectHubUI.IsDirty() then
				pcall(function()
					ProjectManager.AutoSave(TimelineEngine:GetProject())
				end)
			end
		end
	end))
end

function ProjectHubUI.AutoSaveNow()
	if ProjectHubUI.IsDirty() then
		pcall(function()
			ProjectManager.AutoSave(TimelineEngine:GetProject())
		end)
	end
end

function ProjectHubUI:Cleanup()
	autosaveRunning = false
	for _, c in ipairs(connections) do
		pcall(function()
			c:Disconnect()
		end)
	end
	connections = {}
end

return ProjectHubUI
