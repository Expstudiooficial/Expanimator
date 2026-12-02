--!strict
-- ExpAnimator Studio — ProjectManager: ServerStorage saves, JSON, auto-save, undo/redo stack
local Constants = require(script.Parent.Constants)

local HttpService = game:GetService("HttpService")
local ChangeHistoryService = game:GetService("ChangeHistoryService")
local ServerStorage = game:GetService("ServerStorage")

local ProjectManager = {}
local Ctx = nil
local TimelineEngine = nil
local UndoStack = {} -- { {Label, Snapshot} }
local RedoStack = {}

local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

-- =====================================================================
-- Value serialization (tagged tables, JSON-safe)
-- =====================================================================
function ProjectManager.SerializeValue(v)
	local ty = typeof(v)
	if ty == "CFrame" then
		local p = v.Position
		local x, y, z, m11, m12, m13, m21, m22, m23, m31, m32, m33 = v:GetComponents()
		return { t = "CF", p = { p.X, p.Y, p.Z }, r = { m11, m12, m13, m21, m22, m23, m31, m32, m33 } }
	elseif ty == "Vector3" then
		return { t = "V3", v = { v.X, v.Y, v.Z } }
	elseif ty == "Color3" then
		return { t = "C3", v = { v.R, v.G, v.B } }
	elseif ty == "number" then
		return { t = "N", v = v }
	elseif ty == "boolean" then
		return { t = "B", v = v }
	elseif ty == "string" then
		return { t = "S", v = v }
	elseif ty == "EnumItem" then
		return { t = "S", v = tostring(v) }
	end
	return nil -- unsupported (instances are NOT serialized)
end

function ProjectManager.DeserializeValue(v)
	if type(v) ~= "table" or v.t == nil then
		return v
	end
	if v.t == "CF" then
		return CFrame.new(
			v.p[1], v.p[2], v.p[3],
			v.r[1], v.r[2], v.r[3], v.r[4], v.r[5], v.r[6], v.r[7], v.r[8], v.r[9]
		)
	elseif v.t == "V3" then
		return Vector3.new(v.v[1], v.v[2], v.v[3])
	elseif v.t == "C3" then
		return Color3.new(v.v[1], v.v[2], v.v[3])
	elseif v.t == "N" then
		return v.v + 0
	elseif v.t == "B" then
		return v.v == true
	elseif v.t == "S" then
		return tostring(v.v)
	end
	return v
end

-- =====================================================================
-- Instance paths
-- =====================================================================
local SERVICES = { workspace = true, Lighting = true, ServerStorage = true, ReplicatedStorage = true, ServerScriptService = true, SoundService = true, Terrain = true }

local function ServiceNameOf(inst)
	local node = inst
	while node and node ~= game do
		for svc, _ in pairs(SERVICES) do
			local s = nil
			pcall(function()
				s = game:FindService(svc)
			end)
			if s and node == s then
				return svc
			end
		end
		node = node.Parent
	end
	return "workspace"
end

function ProjectManager.InstanceToPath(inst)
	if not inst or inst == game then
		return nil
	end
	local path = {}
	local node = inst
	while node and node ~= game do
		table.insert(path, 1, node.Name)
		node = node.Parent
	end
	-- first element should be a service name
	local first = game:FindFirstChild(path[1])
	local svc = nil
	for name, _ in pairs(SERVICES) do
		local s = nil
		pcall(function()
			s = game:GetService(name)
		end)
		if s and (inst == s or inst:IsDescendantOf(s)) then
			svc = name
			break
		end
	end
	if svc then
		path[1] = svc
		-- remove service duplicate if included
		if #path >= 2 and path[2] == (svc == "workspace" and "Workspace" or svc) then
			table.remove(path, 2)
		end
	end
	return path
end

function ProjectManager.PathToInstance(path)
	if not path or type(path) ~= "table" or #path == 0 then
		return nil
	end
	local root = nil
	pcall(function()
		if SERVICES[path[1]] then
			root = game:GetService(path[1])
		else
			root = game[path[1]]
		end
	end)
	if not root then
		return nil
	end
	local node = root
	for i = 2, #path do
		node = node:FindFirstChild(path[i])
		if not node then
			return nil
		end
	end
	return node
end

-- =====================================================================
-- Save root + project IO
-- =====================================================================
function ProjectManager.GetSavesRoot()
	local root = ServerStorage:FindFirstChild("ExpAnimatorSaves")
	if not root then
		local recId = nil
		pcall(function()
			recId = ChangeHistoryService:TryBeginRecording("CreateSavesFolder", "ExpAnimator: Create Saves Folder")
		end)
		root = Instance.new("Folder")
		root.Name = "ExpAnimatorSaves"
		root.Parent = ServerStorage
		if recId then
			pcall(function()
				ChangeHistoryService:FinishRecording(recId, Enum.FinishRecordingOperation.Commit)
			end)
		end
	end
	return root
end

local function QuoteSource(str)
	if not string.find(str, "]==]", 1, true) then
		return "[==[" .. str .. "]==]"
	end
	local escaped = str:gsub("\\", "\\\\"):gsub("'", "\\'"):gsub("\n", "\\n"):gsub("\r", "")
	return "'" .. escaped .. "'"
end

-- =====================================================================
-- Project <-> plain table
-- =====================================================================
local function SerializeChannel(channel)
	local out = { Keys = {} }
	for _, key in ipairs(channel.Keys or {}) do
		local k = {
			Id = key.Id,
			Frame = key.Frame,
			Value = ProjectManager.SerializeValue(key.Value),
			Easing = key.Easing,
			Direction = key.Direction,
			Data = key.Data,
		}
		if key.Bezier then
			k.Bezier = {
				OutTangent = ProjectManager.SerializeValue(key.Bezier.OutTangent),
				InTangent = key.Bezier.InTangent,
			}
		end
		table.insert(out.Keys, k)
	end
	return out
end

local function DeserializeChannel(data)
	local channel = { Keys = {} }
	for _, key in ipairs(data.Keys or {}) do
		local k = {
			Id = key.Id or HttpService:GenerateGUID(),
			Frame = key.Frame,
			Value = ProjectManager.DeserializeValue(key.Value),
			Easing = key.Easing,
			Direction = key.Direction,
			Data = key.Data,
		}
		if key.Bezier then
			k.Bezier = {
				OutTangent = ProjectManager.DeserializeValue(key.Bezier.OutTangent),
				InTangent = ProjectManager.DeserializeValue(key.Bezier.InTangent),
			}
		end
		table.insert(channel.Keys, k)
	end
	return channel
end

function ProjectManager.SerializeProject(project)
	local out = {
		Name = project.Name,
		FPS = project.FPS,
		TotalFrames = project.TotalFrames,
		LoopEnabled = project.LoopEnabled,
		LoopIn = project.LoopIn,
		LoopOut = project.LoopOut,
		Priority = project.Priority and tostring(project.Priority) or nil,
		Tracks = {},
	}
	for _, track in ipairs(project.Tracks or {}) do
		local channels = {}
		for name, channel in pairs(track.Channels or {}) do
			channels[name] = SerializeChannel(channel)
		end
		table.insert(out.Tracks, {
			Id = track.Id,
			Kind = track.Kind,
			Name = track.Name,
			TargetPath = track.Target and ProjectManager.InstanceToPath(track.Target) or nil,
			Solo = track.Solo == true,
			Muted = (track.Muted or track.Mute) == true,
			Locked = track.Locked == true,
			Collapsed = track.Collapsed == true,
			Color = track.Color and { track.Color.R, track.Color.G, track.Color.B } or nil,
			Height = track.Height,
			ChannelOrder = track.ChannelOrder,
			Channels = channels,
		})
	end
	return HttpService:JSONEncode(out)
end

function ProjectManager.DeserializeProject(json)
	local data = HttpService:JSONDecode(json)
	local project = {
		Name = data.Name or "Untitled",
		FPS = data.FPS or 30,
		TotalFrames = data.TotalFrames or 300,
		LoopEnabled = data.LoopEnabled == true,
		LoopIn = data.LoopIn or 0,
		LoopOut = data.LoopOut or (data.TotalFrames or 300),
		Priority = nil,
		Tracks = {},
	}
	if data.Priority then
		pcall(function()
			project.Priority = Enum.AnimationPriority[data.Priority]
		end)
	end
	for _, trackData in ipairs(data.Tracks or {}) do
		local channels = {}
		for name, channelData in pairs(trackData.Channels or {}) do
			channels[name] = DeserializeChannel(channelData)
		end
		local target = nil
		if trackData.TargetPath then
			target = ProjectManager.PathToInstance(trackData.TargetPath)
		end
		-- smart fallback: the object was moved into another folder / model.
		-- Find a unique object with the same name (a Model for rigs).
		if not target and trackData.Name and trackData.Kind ~= "Marker" and trackData.Kind ~= "Subtitle" and trackData.Kind ~= "Cinema" then
			local matches = {}
			pcall(function()
				for _, d in ipairs(workspace:GetDescendants()) do
					if d.Name == trackData.Name and (trackData.Kind ~= "Rig" or d:IsA("Model")) then
						table.insert(matches, d)
						if #matches > 1 then
							break
						end
					end
				end
			end)
			if #matches == 1 then
				target = matches[1]
			end
		end
		local color = nil
		if trackData.Color then
			color = Color3.new(trackData.Color[1], trackData.Color[2], trackData.Color[3])
		end
		table.insert(project.Tracks, {
			Id = trackData.Id,
			Kind = trackData.Kind,
			Name = trackData.Name,
			Target = target,
			TargetPath = trackData.TargetPath,
			Solo = trackData.Solo == true,
			Muted = (trackData.Muted or trackData.Mute) == true,
			Locked = trackData.Locked == true,
			Collapsed = trackData.Collapsed == true,
			Children = {},
			ChannelOrder = trackData.ChannelOrder,
			Category = trackData.Kind,
			Color = color,
			Height = trackData.Height or 44,
			Channels = channels,
		})
	end
	return project
end

-- =====================================================================
-- Save / Load / List / Delete (ServerStorage.ExpAnimatorSaves)
-- =====================================================================
local function CountKeys(project)
	local n = 0
	for _, track in ipairs(project.Tracks or {}) do
		for _, channel in pairs(track.Channels or {}) do
			n += #(channel.Keys or {})
		end
	end
	return n
end

local function StampMeta(ms, project)
	pcall(function()
		ms:SetAttribute("Modified", os.time())
		ms:SetAttribute("Tracks", #(project.Tracks or {}))
		ms:SetAttribute("Frames", project.TotalFrames or 0)
		ms:SetAttribute("FPS", project.FPS or 30)
		ms:SetAttribute("Keys", CountKeys(project))
	end)
end

-- Read a save WITHOUT executing it (require() caches + runs code)
local function ReadSave(ms)
	if not (ms and ms:IsA("ModuleScript")) then
		return nil
	end
	local src = ms.Source
	local body = string.match(src, "^%s*return%s*%[==%[(.*)%]==%]%s*$")
	if body then
		return body
	end
	local ok, json = pcall(function()
		return require(ms:Clone())
	end)
	if ok and type(json) == "string" then
		return json
	end
	return nil
end
ProjectManager.ReadSave = ReadSave

local function Record(label, fn)
	local recId = nil
	pcall(function()
		recId = ChangeHistoryService:TryBeginRecording(label, "ExpAnimator: " .. label)
	end)
	local ok, err = pcall(fn)
	if recId then
		pcall(function()
			ChangeHistoryService:FinishRecording(recId, ok and Enum.FinishRecordingOperation.Commit or Enum.FinishRecordingOperation.Cancel)
		end)
	end
	if not ok then
		error(err, 0)
	end
end

function ProjectManager.ProjectExists(name)
	local root = ProjectManager.GetSavesRoot()
	local ms = root:FindFirstChild(name)
	return ms ~= nil and ms:IsA("ModuleScript") and name ~= "AutoSave"
end

function ProjectManager.UniqueName(base)
	base = (base and string.gsub(base, "^%s*(.-)%s*$", "%1")) or "Untitled"
	if base == "" or base == "AutoSave" then
		base = "Untitled"
	end
	if not ProjectManager.ProjectExists(base) then
		return base
	end
	local i = 2
	while ProjectManager.ProjectExists(base .. " " .. tostring(i)) do
		i += 1
	end
	return base .. " " .. tostring(i)
end

-- { Name, Modified, Tracks, Frames, FPS, Keys } newest first
function ProjectManager.ListProjectsDetailed()
	local root = ProjectManager.GetSavesRoot()
	local out = {}
	for _, child in ipairs(root:GetChildren()) do
		if child:IsA("ModuleScript") and child.Name ~= "AutoSave" then
			table.insert(out, {
				Name = child.Name,
				Modified = child:GetAttribute("Modified") or 0,
				Tracks = child:GetAttribute("Tracks"),
				Frames = child:GetAttribute("Frames"),
				FPS = child:GetAttribute("FPS"),
				Keys = child:GetAttribute("Keys"),
			})
		end
	end
	table.sort(out, function(a, b)
		if a.Modified ~= b.Modified then
			return a.Modified > b.Modified
		end
		return a.Name:lower() < b.Name:lower()
	end)
	return out
end

function ProjectManager.RenameProject(oldName, newName)
	local root = ProjectManager.GetSavesRoot()
	local ms = root:FindFirstChild(oldName)
	if not ms then
		return nil, "not found"
	end
	newName = string.gsub(newName or "", "^%s*(.-)%s*$", "%1")
	if newName == "" or newName == "AutoSave" then
		return nil, "invalid name"
	end
	if newName ~= oldName and ProjectManager.ProjectExists(newName) then
		return nil, "a project with that name already exists"
	end
	local json = ReadSave(ms)
	Record("Rename Project", function()
		if json then
			local ok, data = pcall(function()
				return HttpService:JSONDecode(json)
			end)
			if ok and type(data) == "table" then
				data.Name = newName
				ms.Source = "return " .. QuoteSource(HttpService:JSONEncode(data))
			end
		end
		ms.Name = newName
	end)
	return newName
end

function ProjectManager.DuplicateProject(name)
	local root = ProjectManager.GetSavesRoot()
	local ms = root:FindFirstChild(name)
	if not ms then
		return nil
	end
	local newName = ProjectManager.UniqueName(name .. " copy")
	Record("Duplicate Project", function()
		local copy = ms:Clone()
		copy.Name = newName
		local json = ReadSave(ms)
		if json then
			local ok, data = pcall(function()
				return HttpService:JSONDecode(json)
			end)
			if ok and type(data) == "table" then
				data.Name = newName
				copy.Source = "return " .. QuoteSource(HttpService:JSONEncode(data))
			end
		end
		copy:SetAttribute("Modified", os.time())
		copy.Parent = root
	end)
	return newName
end

function ProjectManager.SaveProject(project, silent)
	local root = ProjectManager.GetSavesRoot()
	local json = ProjectManager.SerializeProject(project)
	local recId = nil
	pcall(function()
		recId = ChangeHistoryService:TryBeginRecording("SaveProject", "ExpAnimator: Save Project")
	end)
	local existing = root:FindFirstChild(project.Name)
	if existing then
		existing:Destroy()
	end
	local ms = Instance.new("ModuleScript")
	ms.Name = project.Name
	ms.Source = "return " .. QuoteSource(json)
	StampMeta(ms, project)
	ms.Parent = root
	if recId then
		pcall(function()
			ChangeHistoryService:FinishRecording(recId, Enum.FinishRecordingOperation.Commit)
		end)
	end
	if not silent then
		Notify("Saved  " .. tostring(project.Name), "ok")
	end
	return true, json
end

function ProjectManager.LoadProject(name)
	local root = ProjectManager.GetSavesRoot()
	local ms = root:FindFirstChild(name)
	if not ms or not ms:IsA("ModuleScript") then
		Notify("Project not found: " .. tostring(name), "danger")
		return nil
	end
	local json = ReadSave(ms)
	if type(json) ~= "string" then
		Notify("Corrupt project save", "danger")
		return nil
	end
	local ok2, project = pcall(function()
		return ProjectManager.DeserializeProject(json)
	end)
	if not ok2 then
		Notify("Failed to load project", "danger")
		return nil
	end
	return project
end

function ProjectManager.ListProjects()
	local root = ProjectManager.GetSavesRoot()
	local names = {}
	for _, child in ipairs(root:GetChildren()) do
		if child:IsA("ModuleScript") and child.Name ~= "AutoSave" then
			table.insert(names, child.Name)
		end
	end
	table.sort(names)
	return names
end

function ProjectManager.DeleteProject(name)
	local root = ProjectManager.GetSavesRoot()
	local ms = root:FindFirstChild(name)
	if ms then
		local recId = nil
		pcall(function()
			recId = ChangeHistoryService:TryBeginRecording("DeleteProject", "ExpAnimator: Delete Project")
		end)
		ms:Destroy()
		if recId then
			pcall(function()
				ChangeHistoryService:FinishRecording(recId, Enum.FinishRecordingOperation.Commit)
			end)
		end
		Notify("Deleted project: " .. tostring(name), "ok")
		return true
	end
	return false
end

-- =====================================================================
-- Undo / Redo snapshot stacks (max 200)
-- =====================================================================
function ProjectManager.PushUndo(label, snapshotTable)
	table.insert(UndoStack, { Label = label or "Change", Snapshot = snapshotTable })
	if #UndoStack > 200 then
		table.remove(UndoStack, 1)
	end
	RedoStack = {}
end

function ProjectManager.CanUndo()
	return #UndoStack > 0
end

function ProjectManager.CanRedo()
	return #RedoStack > 0
end

function ProjectManager.Undo(currentSnapshot)
	if #UndoStack == 0 then
		return nil
	end
	if currentSnapshot then
		table.insert(RedoStack, { Label = "Redo", Snapshot = currentSnapshot })
	end
	local entry = table.remove(UndoStack)
	return entry and entry.Snapshot or nil
end

function ProjectManager.Redo(currentSnapshot)
	if #RedoStack == 0 then
		return nil
	end
	if currentSnapshot then
		table.insert(UndoStack, { Label = "Undo", Snapshot = currentSnapshot })
	end
	local entry = table.remove(RedoStack)
	return entry and entry.Snapshot or nil
end

function ProjectManager.ClearHistory()
	UndoStack = {}
	RedoStack = {}
end

function ProjectManager.LastUndoLabel()
	local entry = UndoStack[#UndoStack]
	return entry and entry.Label or nil
end

-- =====================================================================
-- JSON export / import + autosave recovery
-- =====================================================================
function ProjectManager.ExportJson(project)
	return ProjectManager.SerializeProject(project)
end

function ProjectManager.ImportJson(str)
	return ProjectManager.DeserializeProject(str)
end

local AUTOSAVE_NAME = "AutoSave"

function ProjectManager.AutoSave(project)
	local root = ProjectManager.GetSavesRoot()
	local existing = root:FindFirstChild(AUTOSAVE_NAME)
	if existing then
		existing:Destroy()
	end
	local recId = nil
	pcall(function()
		recId = ChangeHistoryService:TryBeginRecording("AutoSave", "ExpAnimator: Auto-save")
	end)
	local ms = Instance.new("ModuleScript")
	ms.Name = AUTOSAVE_NAME
	ms.Source = "return " .. QuoteSource(ProjectManager.SerializeProject(project))
	StampMeta(ms, project)
	pcall(function()
		ms:SetAttribute("Project", project.Name)
	end)
	ms.Parent = root
	if recId then
		pcall(function()
			ChangeHistoryService:FinishRecording(recId, Enum.FinishRecordingOperation.Commit)
		end)
	end
end

function ProjectManager.AutoSaveInfo()
	local root = ProjectManager.GetSavesRoot()
	local ms = root:FindFirstChild(AUTOSAVE_NAME)
	if not ms then
		return nil
	end
	return { Project = ms:GetAttribute("Project") or "?", Modified = ms:GetAttribute("Modified") or 0 }
end

function ProjectManager.RecoverAutoSave()
	local root = ProjectManager.GetSavesRoot()
	local ms = root:FindFirstChild(AUTOSAVE_NAME)
	if not ms or not ms:IsA("ModuleScript") then
		return nil
	end
	local json = ReadSave(ms)
	if type(json) ~= "string" then
		return nil
	end
	local ok2, project = pcall(function()
		return ProjectManager.DeserializeProject(json)
	end)
	if ok2 then
		return project
	end
	return nil
end

function ProjectManager:Init(pluginRef, ctx, deps)
	Ctx = ctx
	TimelineEngine = deps and deps.TimelineEngine or nil
end

return ProjectManager

