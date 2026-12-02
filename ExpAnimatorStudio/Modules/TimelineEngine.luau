--!strict
-- ExpAnimator Studio — TimelineEngine: state hub. All other modules read/write through it.
local Constants = require(script.Parent.Constants)
local Interpolation = require(script.Parent.Interpolation)
local ProjectManager = require(script.Parent.ProjectManager)

local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")

local TimelineEngine = {}
TimelineEngine.__index = TimelineEngine

local Ctx = nil
local RigController = nil
local Gizmos = nil
local nextId = 0

local function NewId(prefix)
	nextId += 1
	return (prefix or "id") .. "_" .. tostring(nextId) .. "_" .. HttpService:GenerateGUID(false):sub(1, 6)
end

local function FireChanged()
	if Ctx and Ctx.Core and Ctx.Core.Changed then
		Ctx.Core.Changed:Fire()
	end
end

local function FireFrame(frame)
	if Ctx and Ctx.Core and Ctx.Core.FrameChanged then
		Ctx.Core.FrameChanged:Fire(frame)
	end
end

local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

local function ReadPivot(target)
	local ok, cf = pcall(function()
		if target:IsA("Model") then
			return target:GetPivot()
		end
		return target.CFrame
	end)
	return ok and cf or nil
end

local function SameCFrame(a, b)
	if typeof(a) ~= "CFrame" or typeof(b) ~= "CFrame" then
		return false
	end
	local d = a:Inverse() * b
	local _, ang = d:ToAxisAngle()
	return d.Position.Magnitude < 1e-3 and math.abs(ang) < 1e-4
end

function TimelineEngine.new()
	local self = setmetatable({}, TimelineEngine)
	self.Project = nil
	self.Frame = 0
	self.Playing = false
	self.Connection = nil
	self.AutoKey = false
	self.Selection = {} -- set of "trackId|channel|keyId"
	self.Clipboard = {}
	self._rigCache = {}
	self._sceneSnapshot = nil
	self._markerCallbacks = {}
	self._lastFrame = 0
	self._lastSave = 0
	self.Speed = 1
	return self
end

function TimelineEngine:Init(pluginRef, ctx)
	Ctx = ctx
	RigController = require(script.Parent.RigController)
	-- The plugin uses the module table as a singleton (MainPlugin never calls
	-- .new()), so make sure every instance field exists here as well.
	self.Project = nil
	self.Frame = 0
	self.Playing = false
	self.Connection = nil
	self.AutoKey = false
	self.Selection = {}
	self.Clipboard = {}
	self._rigCache = {}
	self._sceneSnapshot = nil
	self._markerCallbacks = {}
	self._lastFrame = 0
	self._lastSave = 0
	self.Speed = 1
	self:LoadSettings()
	self:NewProject("Untitled")
end

-- =====================================================================
-- Settings (persisted per user through plugin:SetSetting)
-- =====================================================================
TimelineEngine.Settings = {
	SnapKeys = true, -- keys + playhead land on whole frames
	AdvanceFrames = 0, -- after ◆ Key Pose / Key Joint, jump the playhead forward N frames
	AdvanceOnAutoKey = false, -- …also after every Auto-Key
	HoldFirstKey = true, -- first key of a joint after frame 0 also keys its rest pose at 0
	DefaultEasing = "Auto", -- easing of new keys
	AutosaveSeconds = 60, -- 0 = off
}
local SETTING_KEYS = { "SnapKeys", "AdvanceFrames", "AdvanceOnAutoKey", "HoldFirstKey", "DefaultEasing", "AutosaveSeconds" }

function TimelineEngine:LoadSettings()
	local store = Ctx and Ctx.Settings
	if not store then
		return
	end
	for _, k in ipairs(SETTING_KEYS) do
		local v = store.Get(k)
		if v ~= nil and typeof(v) == typeof(self.Settings[k]) then
			self.Settings[k] = v
		end
	end
end

function TimelineEngine:SetSetting(key, value)
	self.Settings[key] = value
	local store = Ctx and Ctx.Settings
	if store then
		pcall(store.Set, key, value)
	end
	FireChanged()
end

-- the frame a key made "now" lands on
function TimelineEngine:KeyFrameNow()
	if self.Settings.SnapKeys then
		return math.floor(self.Frame + 0.5)
	end
	return self.Frame
end

-- value a channel had before it was animated (for the frame-0 hold key)
function TimelineEngine:_RestValue(track, channelName)
	if track.Kind == "Rig" then
		if string.sub(channelName, 1, 5) == "Face/" then
			return 0
		end
		return CFrame.identity
	end
	if channelName == "CFrame" and typeof(track._restValue) == "CFrame" then
		return track._restValue
	end
	return nil
end

-- THE way user actions create keys:
--   * snaps to a whole frame
--   * if a key already sits on (or within half a frame of) that frame, it is
--     UPDATED (and snapped) instead of stacking a second key next to it
--   * the very first key of a channel after frame 0 also keys the rest pose
--     at frame 0, so the motion animates in instead of popping
-- returns key, updatedExisting
function TimelineEngine:_UserKey(trackId, channelName, value)
	local S = self.Settings
	local track = self:GetTrack(trackId)
	local channel = track and track.Channels and track.Channels[channelName]
	if not channel or value == nil then
		return nil, false
	end
	local frame = self:KeyFrameNow()
	if S.HoldFirstKey and #channel.Keys == 0 and frame > 0.5 then
		local hold = self:_RestValue(track, channelName)
		if hold ~= nil then
			self:AddKeyframe(trackId, channelName, 0, hold, { Easing = S.DefaultEasing, Direction = "InOut" })
		end
	end
	local existing = self:KeyAt(trackId, channelName, frame, S.SnapKeys and 0.5 or 0.01)
	if existing then
		existing.Value = value
		if existing.Frame ~= frame then
			existing.Frame = frame
			table.sort(channel.Keys, function(a, b)
				return a.Frame < b.Frame
			end)
		end
		if not self._suspendChanged then
			FireChanged()
		end
		return existing, true
	end
	return self:AddKeyframe(trackId, channelName, frame, value, { Easing = S.DefaultEasing, Direction = "InOut" }), false
end

-- after keying: optionally jump forward (pose-to-pose blocking). Deferred +
-- de-duplicated so an IK drag that keys 2 joints only advances once.
function TimelineEngine:AdvanceAfterKey(isAuto)
	local S = self.Settings
	local n = tonumber(S.AdvanceFrames) or 0
	if n <= 0 or (isAuto and not S.AdvanceOnAutoKey) then
		return
	end
	self._advanceToken = (self._advanceToken or 0) + 1
	local token = self._advanceToken
	local from = self:KeyFrameNow()
	task.defer(function()
		if token ~= self._advanceToken then
			return
		end
		local target = from + n
		if target > self.Project.TotalFrames then
			target = self.Project.TotalFrames
			Notify(("End of the animation (%d) — raise Length to keep going"):format(target), "warn")
		end
		self:SetFrame(target)
	end)
end

function TimelineEngine:SetGizmos(viewportGizmos)
	Gizmos = viewportGizmos
end

-- =====================================================================
-- Project
-- =====================================================================
function TimelineEngine:NewProject(name, fps, totalFrames)
	self:Stop()
	fps = math.clamp(math.floor(tonumber(fps) or 30), 1, 240)
	totalFrames = math.clamp(math.floor(tonumber(totalFrames) or 120), 1, 100000)
	self.Project = {
		Name = name or "Untitled",
		FPS = fps,
		TotalFrames = totalFrames,
		LoopEnabled = false,
		LoopIn = 0,
		LoopOut = totalFrames,
		PlaybackFrame = 0,
		Playing = false,
		Speed = 1,
		Priority = Enum.AnimationPriority.Action,
		Tracks = {},
	}
	self.Frame = 0
	self.Selection = {}
	self._sceneSnapshot = nil
	FireChanged()
end

function TimelineEngine:GetProject()
	return self.Project
end

function TimelineEngine:LoadProjectTable(project, keepFrame)
	local frame = keepFrame and self.Frame or 0
	if keepFrame then
		self:Pause()
	else
		self:Stop()
	end
	if not project then
		return
	end
	project.Playing = false
	project.PlaybackFrame = frame
	if not project.Tracks then
		project.Tracks = {}
	end
	self.Project = project
	self.Frame = math.min(frame, project.TotalFrames or frame)
	self.Selection = {}
	self._sceneSnapshot = nil
	for _, t in ipairs(project.Tracks) do
		if t.Kind == "Part" and t.Target then
			t._lastApplied = ReadPivot(t.Target)
			t._restValue = t._restValue or t._lastApplied
		end
	end
	self:_RewireWatchers()
	FireChanged()
	if keepFrame then
		self:EvaluateAtFrame(self.Frame)
	else
		FireFrame(0)
	end
end

function TimelineEngine:SetFps(f)
	self.Project.FPS = math.clamp(math.floor(f), 1, 240)
	FireChanged()
end

function TimelineEngine:SetTotalFrames(n)
	n = math.clamp(math.floor(tonumber(n) or 0), 1, 100000)
	if n == self.Project.TotalFrames then
		return n
	end
	self:PushUndo("Set Length")
	local wasFull = self.Project.LoopOut >= self.Project.TotalFrames
	self.Project.TotalFrames = n
	if self.Project.LoopOut > n or wasFull then
		self.Project.LoopOut = n
	end
	if self.Project.LoopIn >= self.Project.LoopOut then
		self.Project.LoopIn = 0
	end
	if self.Frame > n then
		self:SetFrame(n)
	end
	FireChanged()
	local past = 0
	for _, track in ipairs(self.Project.Tracks) do
		for _, channel in pairs(track.Channels) do
			for _, k in ipairs(channel.Keys) do
				if k.Frame > n then
					past += 1
				end
			end
		end
	end
	local secs = n / math.max(self.Project.FPS, 1)
	if past > 0 then
		Notify(("Length %d frames (%.2fs) — %d key(s) are past the end and won't play"):format(n, secs, past), "warn")
	else
		Notify(("Length %d frames (%.2fs)"):format(n, secs), "ok")
	end
	return n
end

function TimelineEngine:SetLoop(inF, outF, enabled)
	self.Project.LoopIn = math.floor(inF or 0)
	self.Project.LoopOut = math.floor(outF or self.Project.TotalFrames)
	self.Project.LoopEnabled = enabled == true
	FireChanged()
end

function TimelineEngine:SetPriority(p)
	self.Project.Priority = p
	FireChanged()
end

function TimelineEngine:ExportJson()
	return ProjectManager.ExportJson(self.Project)
end

function TimelineEngine:ImportJson(str)
	local ok, project = pcall(function()
		return ProjectManager.ImportJson(str)
	end)
	if ok and project then
		self:LoadProjectTable(project)
		Notify("Project imported", "ok")
	else
		Notify("Import failed", "danger")
	end
end

-- =====================================================================
-- Tracks
-- =====================================================================
local function DetectKind(target)
	if target:IsA("Model") then
		local humanoid = target:FindFirstChildOfClass("Humanoid")
		if humanoid then
			return "Rig"
		end
		for _, d in ipairs(target:GetDescendants()) do
			if d:IsA("Motor6D") or d:IsA("Bone") then
				return "Rig"
			end
		end
		return "Part"
	elseif target:IsA("Bone") then
		return "Rig"
	elseif target:IsA("Camera") then
		return "Camera"
	elseif target:IsA("BasePart") then
		return "Part"
	elseif target.Name == "FaceControls" then
		return "Rig"
	elseif target:IsA("Lighting") then
		return "Lighting"
	elseif target:IsA("Atmosphere") then
		return "Atmosphere"
	elseif target:IsA("ColorCorrectionEffect") then
		return "ColorCorrection"
	elseif target:IsA("BloomEffect") then
		return "Bloom"
	elseif target:IsA("BlurEffect") then
		return "Blur"
	elseif target:IsA("DepthOfFieldEffect") then
		return "DepthOfField"
	elseif target:IsA("Terrain") then
		return "Terrain"
	elseif target:IsA("PointLight") or target:IsA("SpotLight") or target:IsA("SurfaceLight") then
		return "Light"
	elseif target:IsA("ParticleEmitter") then
		return "Particle"
	elseif target:IsA("Sound") then
		return "Sound"
	elseif target:IsA("Highlight") then
		return "Highlight"
	elseif target:IsA("Beam") then
		return "Beam"
	elseif target:IsA("Trail") then
		return "Trail"
	elseif target:IsA("GuiObject") then
		return "GuiObject"
	end
	return "Part"
end

local function NewChannel(name)
	return { Name = name, Keys = {} }
end

local function ChannelsForKind(kind)
	local specs = Constants.CHANNEL_SPECS[kind]
	local channels = {}
	if kind == "Rig" then
		channels.Joints = nil -- joints added dynamically
		return channels
	end
	if kind == "Marker" then
		return { Events = NewChannel("Events") }
	elseif kind == "Subtitle" then
		return { Text = NewChannel("Text") }
	elseif kind == "Sound" or kind == "Particle" then
		channels.Action = NewChannel("Action")
	end
	if specs then
		for _, spec in ipairs(specs) do
			channels[spec.Name] = NewChannel(spec.Name)
		end
	end
	return channels
end

function TimelineEngine:AddTrack(target, kindOverride)
	if not target then
		return nil
	end
	-- dedupe
	for _, t in ipairs(self.Project.Tracks) do
		if t.Target == target then
			Notify("Track already exists: " .. t.Name, "warn")
			return t
		end
	end
	local kind = kindOverride or DetectKind(target)
	local track = {
		Id = NewId("track"),
		Name = target.Name,
		Kind = kind,
		Category = kind,
		TargetPath = ProjectManager.InstanceToPath(target),
		Target = target,
		Children = {},
		ParentId = nil,
		Expanded = true,
		Solo = false,
		Muted = false,
		Locked = false,
		Color = Constants.TRACK_COLORS[(#self.Project.Tracks % #Constants.TRACK_COLORS) + 1],
		Height = 44,
		Channels = ChannelsForKind(kind),
		ChannelOrder = {},
		ParentBindings = nil,
	}
	-- rig tracks: create a channel per joint + facial channels
	if kind == "Rig" and RigController then
		local rig = self:EnsureRig(target)
		if rig then
			for _, jointName in ipairs(rig.Order) do
				track.Channels[jointName] = NewChannel(jointName)
				table.insert(track.ChannelOrder, jointName)
			end
			local boneNames = {}
			for boneName in pairs(rig.Bones) do
				table.insert(boneNames, boneName)
			end
			table.sort(boneNames)
			for _, boneName in ipairs(boneNames) do
				if not track.Channels[boneName] then
					track.Channels[boneName] = NewChannel(boneName)
					table.insert(track.ChannelOrder, boneName)
				end
			end
			if rig.FaceControls then
				for _, controlName in ipairs(Constants.FACE_CONTROLS) do
					local propOk = pcall(function()
						return rig.FaceControls[controlName]
					end)
					if propOk then
						track.Channels["Face/" .. controlName] = NewChannel("Face/" .. controlName)
						table.insert(track.ChannelOrder, "Face/" .. controlName)
					end
				end
			end
		end
	end
	if #track.ChannelOrder == 0 then
		for name in pairs(track.Channels) do
			table.insert(track.ChannelOrder, name)
		end
		table.sort(track.ChannelOrder)
	end
	table.insert(self.Project.Tracks, track)
	self._targetById = self._targetById or {}
	self._targetById[track.Id] = target
	track._lastApplied = ReadPivot(target)
	track._restValue = track._lastApplied
	FireChanged()
	task.defer(function()
		self:_RewireWatchers()
	end)
	return track
end

function TimelineEngine:AddSpecialTrack(kind, name)
	local track = {
		Id = NewId("track"),
		Name = name or kind,
		Kind = kind,
		Category = kind,
		TargetPath = nil,
		Target = nil,
		Children = {},
		ParentId = nil,
		Expanded = true,
		Solo = false,
		Muted = false,
		Locked = false,
		Color = Constants.TRACK_COLORS[(#self.Project.Tracks % #Constants.TRACK_COLORS) + 1],
		Height = 44,
		Channels = ChannelsForKind(kind),
		ChannelOrder = {},
		ParentBindings = nil,
	}
	for channelName in pairs(track.Channels) do
		table.insert(track.ChannelOrder, channelName)
	end
	table.sort(track.ChannelOrder)
	table.insert(self.Project.Tracks, track)
	FireChanged()
	return track
end

-- =====================================================================
-- Studio-tool auto-key: with AUTO-KEY on, moving / rotating a Part or Model
-- track with Studio's own Move / Rotate tools adds a key automatically
-- (debounced, so one drag = one key).
-- =====================================================================
function TimelineEngine:_RewireWatchers()
	self._watch = self._watch or {}
	if not self.Project then
		return
	end
	local live = {}
	for _, track in ipairs(self.Project.Tracks) do
		local t = track.Target
		if track.Kind == "Part" and t and t.Parent and track.Channels and track.Channels.CFrame then
			live[track.Id] = true
			local w = self._watch[track.Id]
			if not w or w.Target ~= t then
				if w and w.Conn then
					w.Conn:Disconnect()
				end
				local probe = nil
				pcall(function()
					probe = t:IsA("BasePart") and t or (t.PrimaryPart or t:FindFirstChildWhichIsA("BasePart", true))
				end)
				if probe then
					local id = track.Id
					local entry = { Target = t }
					entry.Conn = probe:GetPropertyChangedSignal("CFrame"):Connect(function()
						self:_OnTargetMoved(id)
					end)
					self._watch[id] = entry
				end
			end
		end
	end
	for id, w in pairs(self._watch) do
		if not live[id] then
			if w.Conn then
				w.Conn:Disconnect()
			end
			self._watch[id] = nil
		end
	end
end

function TimelineEngine:_OnTargetMoved(trackId)
	if self.Playing or not self.AutoKey then
		return
	end
	local track = self:GetTrack(trackId)
	if not (track and track.Target and track.Target.Parent) or track.Locked then
		return
	end
	local cf = ReadPivot(track.Target)
	if not cf or SameCFrame(cf, track._lastApplied) then
		return -- our own playback / scrub wrote this
	end
	self._pendingMove = self._pendingMove or {}
	local token = (self._pendingMove[trackId] or 0) + 1
	self._pendingMove[trackId] = token
	task.delay(0.35, function()
		if self._pendingMove[trackId] ~= token or self.Playing or not self.AutoKey then
			return
		end
		local now = ReadPivot(track.Target)
		if not now or SameCFrame(now, track._lastApplied) then
			return
		end
		self:PushUndo("Auto-key move")
		track._lastApplied = now
		local _, updated = self:_UserKey(trackId, "CFrame", now)
		Notify((updated and "Auto-key updated " or "Auto-keyed ") .. track.Name .. " @ " .. tostring(math.floor(self:KeyFrameNow())) .. " (Studio tool)", "ok")
		self:AdvanceAfterKey(true)
	end)
end

function TimelineEngine:RemoveTrack(id)
	for i, t in ipairs(self.Project.Tracks) do
		if t.Id == id then
			table.remove(self.Project.Tracks, i)
			self._rigCache[t.Target] = nil
			FireChanged()
			self:_RewireWatchers()
			return true
		end
	end
	return false
end

function TimelineEngine:GetTracks()
	return self.Project.Tracks
end

function TimelineEngine:GetTrack(id)
	for _, t in ipairs(self.Project.Tracks) do
		if t.Id == id then
			return t
		end
	end
	return nil
end

function TimelineEngine:AddSubChannel(parentId, name)
	local parent = self:GetTrack(parentId)
	if not parent then
		return nil
	end
	local track = {
		Id = NewId("track"),
		Name = name,
		Kind = parent.Kind,
		Category = parent.Kind,
		TargetPath = parent.TargetPath,
		Target = parent.Target,
		Children = {},
		ParentId = parentId,
		Expanded = true,
		Solo = false,
		Muted = false,
		Locked = false,
		Color = parent.Color,
		Height = 30,
		Channels = ChannelsForKind(parent.Kind),
		ChannelOrder = {},
		ParentBindings = nil,
	}
	for channelName in pairs(track.Channels) do
		table.insert(track.ChannelOrder, channelName)
	end
	table.sort(track.ChannelOrder)
	table.insert(parent.Children, track)
	table.insert(self.Project.Tracks, track)
	FireChanged()
	return track
end

function TimelineEngine:SetTrackProps(id, props)
	local t = self:GetTrack(id)
	if not t then
		return
	end
	for k, v in pairs(props) do
		t[k] = v
	end
	FireChanged()
end

-- =====================================================================
-- Keyframes
-- =====================================================================
function TimelineEngine:EnsureRig(model)
	if not model then
		return nil
	end
	local cached = self._rigCache[model]
	if cached and cached.Model.Parent then
		return cached
	end
	local rig = RigController.DiscoverRig(model)
	if rig then
		self._rigCache[model] = rig
	end
	return rig
end

function TimelineEngine:KeyAt(trackId, channelName, frame, tolerance)
	local track = self:GetTrack(trackId)
	if not track then
		return nil
	end
	local channel = track.Channels[channelName]
	if not channel then
		return nil
	end
	tolerance = tolerance or 0.01
	for _, key in ipairs(channel.Keys) do
		if math.abs(key.Frame - frame) <= tolerance then
			return key
		end
	end
	return nil
end

function TimelineEngine:AddKeyframe(trackId, channelName, frame, value, opts)
	local track = self:GetTrack(trackId)
	if not track then
		return nil
	end
	local channel = track.Channels[channelName]
	if not channel then
		return nil
	end
	channel.Keys = channel.Keys or {}
	frame = math.floor(frame * 1000 + 0.5) / 1000
	-- replace existing key within 0.01
	local existing = self:KeyAt(trackId, channelName, frame)
	if existing then
		existing.Value = value
		if opts then
			for k, v in pairs(opts) do
				existing[k] = v
			end
		end
		if not self._suspendChanged then
			FireChanged()
		end
		return existing
	end
	local key = {
		Id = NewId("k"),
		Frame = frame,
		Value = value,
		Easing = (opts and opts.Easing) or TimelineEngine.Settings.DefaultEasing or "Auto",
		Direction = (opts and opts.Direction) or "InOut",
		Bezier = opts and opts.Bezier or nil,
		Data = opts and opts.Data or nil,
	}
	local inserted = false
	for i, k in ipairs(channel.Keys) do
		if k.Frame > frame then
			table.insert(channel.Keys, i, key)
			inserted = true
			break
		end
	end
	if not inserted then
		table.insert(channel.Keys, key)
	end
	if not self._suspendChanged then
		FireChanged()
	end
	return key
end

function TimelineEngine:DeleteKey(trackId, channelName, keyId)
	local track = self:GetTrack(trackId)
	if not track then
		return false
	end
	local channel = track.Channels[channelName]
	if not channel then
		return false
	end
	for i, key in ipairs(channel.Keys) do
		if key.Id == keyId then
			table.remove(channel.Keys, i)
			FireChanged()
			return true
		end
	end
	return false
end

-- =====================================================================
-- Selection
-- =====================================================================
function TimelineEngine:GetSelection()
	return self.Selection
end

function TimelineEngine:SetSelection(set)
	self.Selection = set or {}
	FireChanged()
end

function TimelineEngine:IsSelected(trackId, channelName, keyId)
	-- guard: a nil id (e.g. from an older saved project) must not kill the
	-- whole dope sheet render
	if not trackId or not channelName or not keyId then
		return false
	end
	return self.Selection[trackId .. "|" .. channelName .. "|" .. keyId] == true
end

function TimelineEngine:ToggleSelected(trackId, channelName, keyId, additive)
	if not trackId or not channelName or not keyId then
		return
	end
	local id = trackId .. "|" .. channelName .. "|" .. keyId
	if additive then
		self.Selection[id] = not self.Selection[id] or nil
	else
		self.Selection = { [id] = true }
	end
	FireChanged()
end

function TimelineEngine:SelectAll()
	for _, track in ipairs(self.Project.Tracks) do
		for channelName, channel in pairs(track.Channels) do
			for _, key in ipairs(channel.Keys) do
				self.Selection[track.Id .. "|" .. channelName .. "|" .. key.Id] = true
			end
		end
	end
	FireChanged()
end

function TimelineEngine:SelectedKeys()
	local out = {}
	for _, track in ipairs(self.Project.Tracks) do
		for channelName, channel in pairs(track.Channels) do
			for _, key in ipairs(channel.Keys) do
				if self:IsSelected(track.Id, channelName, key.Id) then
					table.insert(out, { Track = track, TrackId = track.Id, Channel = channelName, Key = key })
				end
			end
		end
	end
	return out
end

function TimelineEngine:DeleteSelected()
	if #self:SelectedKeys() == 0 then
		Notify("No keys selected", "warn")
		return
	end
	self:PushUndo("Delete Keys")
	local count = 0
	for _, sel in ipairs(self:SelectedKeys()) do
		if self:DeleteKey(sel.TrackId, sel.Channel, sel.Key.Id) then
			count += 1
		end
	end
	self.Selection = {}
	Notify(("Deleted %d keys"):format(count), "ok")
end

function TimelineEngine:MoveSelected(deltaFrames)
	local sel = self:SelectedKeys()
	if #sel == 0 or deltaFrames == 0 then
		return
	end
	self:PushUndo("Move Keys")
	-- keys that land on another key of the same channel replace it
	local moving = {}
	for _, s in ipairs(sel) do
		moving[s.Key] = true
	end
	for _, s in ipairs(sel) do
		s.Key.Frame = math.max(0, math.floor((s.Key.Frame + deltaFrames) * 1000 + 0.5) / 1000)
	end
	for _, s in ipairs(sel) do
		local channel = s.Track.Channels[s.Channel]
		for i = #channel.Keys, 1, -1 do
			local k = channel.Keys[i]
			if not moving[k] and math.abs(k.Frame - s.Key.Frame) < 0.01 then
				table.remove(channel.Keys, i)
			end
		end
	end
	-- re-sort affected channels
	for _, track in ipairs(self.Project.Tracks) do
		for _, channel in pairs(track.Channels) do
			table.sort(channel.Keys, function(a, b)
				return a.Frame < b.Frame
			end)
		end
	end
	FireChanged()
end

-- =====================================================================
-- Clipboard
-- =====================================================================
function TimelineEngine:CopySelection(cut)
	local keys = self:SelectedKeys()
	if #keys == 0 then
		Notify("Nothing selected", "warn")
		return
	end
	self.Clipboard = {}
	for _, sel in ipairs(keys) do
		table.insert(self.Clipboard, {
			TrackId = sel.TrackId,
			TrackKind = sel.Track.Kind,
			Channel = sel.Channel,
			Frame = sel.Key.Frame,
			Key = {
				Id = NewId("k"),
				Frame = sel.Key.Frame,
				Value = sel.Key.Value,
				Easing = sel.Key.Easing,
				Direction = sel.Key.Direction,
				Bezier = sel.Key.Bezier,
				Data = sel.Key.Data,
			},
		})
	end
	if cut then
		self:DeleteSelected()
		Notify(("Cut %d keys"):format(#self.Clipboard), "ok")
	else
		Notify(("Copied %d keys"):format(#self.Clipboard), "ok")
	end
end

function TimelineEngine:CutSelection()
	self:CopySelection(true)
end

function TimelineEngine:Paste(atFrame)
	if #self.Clipboard == 0 then
		Notify("Clipboard empty", "warn")
		return
	end
	self:PushUndo("Paste Keys")
	local offset = (atFrame or 0) - self.Clipboard[1].Frame
	local byTrack = {}
	for _, item in ipairs(self.Clipboard) do
		byTrack[item.TrackId] = byTrack[item.TrackId] or {}
		table.insert(byTrack[item.TrackId], item)
	end
	local count = 0
	for trackId, items in pairs(byTrack) do
		for _, item in ipairs(items) do
			if self:GetTrack(trackId) then
				local data = item.Key.Data
				if data then
					local copy = {}
					for k, v in pairs(data) do
						copy[k] = v
					end
					data = copy
				end
				self:AddKeyframe(trackId, item.Channel, item.Key.Frame + offset, item.Key.Value, {
					Easing = item.Key.Easing,
					Direction = item.Key.Direction,
					Bezier = item.Key.Bezier,
					Data = data,
				})
				count += 1
			end
		end
	end
	Notify(("Pasted %d keys"):format(count), "ok")
end

function TimelineEngine:PasteIntoTrack(trackId, atFrame)
	if #self.Clipboard == 0 then
		Notify("Clipboard empty", "warn")
		return
	end
	self:PushUndo("Paste Into Track")
	local offset = (atFrame or 0) - self.Clipboard[1].Frame
	local count = 0
	for _, item in ipairs(self.Clipboard) do
		local data = item.Key.Data
		if data then
			local copy = {}
			for k, v in pairs(data) do
				copy[k] = v
			end
			data = copy
		end
		if self:AddKeyframe(trackId, item.Channel, item.Key.Frame + offset, item.Key.Value, {
			Easing = item.Key.Easing,
			Direction = item.Key.Direction,
			Bezier = item.Key.Bezier,
			Data = data,
		}) then
			count += 1
		end
	end
	Notify(("Pasted %d keys into track"):format(count), "ok")
end

-- =====================================================================
-- AutoKey + live transform notification
-- =====================================================================
function TimelineEngine:SetAutoKey(on)
	self.AutoKey = on == true
	FireChanged()
end

function TimelineEngine:IsAutoKey()
	return self.AutoKey
end

function TimelineEngine:NotifyTransform(trackId, channelName, value, commit)
	local track = self:GetTrack(trackId)
	if not track or track.Locked then
		return
	end
	if commit then
		if self.AutoKey then
			local _, updated = self:_UserKey(trackId, channelName, value)
			self:ApplyValue(track, channelName, value, self.Frame)
			Notify((updated and "Auto-key updated " or "Auto-keyed ") .. tostring(channelName) .. " @ " .. tostring(math.floor(self:KeyFrameNow())), "ok")
			self:AdvanceAfterKey(true)
		else
			self:ApplyValue(track, channelName, value, self.Frame)
		end
	else
		self:ApplyValue(track, channelName, value, self.Frame)
	end
end

-- =====================================================================
-- Sampling
-- =====================================================================
function TimelineEngine:SampleChannel(track, channelName, frame)
	local channel = track.Channels and track.Channels[channelName]
	if not channel or #channel.Keys == 0 then
		return nil
	end
	local keys = channel.Keys
	if frame <= keys[1].Frame then
		return keys[1].Value
	end
	if frame >= keys[#keys].Frame then
		return keys[#keys].Value
	end
	local hasParentRel = false
	for _, k in ipairs(keys) do
		if k.Data and k.Data.ParentRel then
			hasParentRel = true
			break
		end
	end
	if not hasParentRel then
		local cyclic = self.Project and self.Project.LoopEnabled and Interpolation.IsCycle(keys) or false
		return Interpolation.SampleKeys(keys, frame, cyclic)
	end
	for i = 1, #keys - 1 do
		local a, b = keys[i], keys[i + 1]
		if frame >= a.Frame and frame <= b.Frame then
			if math.abs(b.Frame - a.Frame) < 1e-9 then
				return b.Value
			end
			-- dynamic parenting: both neighbors carry ParentRel
			local relA = a.Data and a.Data.ParentRel
			local relB = b.Data and b.Data.ParentRel
			if relA and relB and track.Target then
				local target = track.Target
				local okCF, targetCF = pcall(function()
					return target.CFrame
				end)
				if okCF and targetCF then
					local t = (frame - a.Frame) / (b.Frame - a.Frame)
					local alpha = Interpolation.Ease(a.Easing, a.Direction, t)
					local relCFa = ProjectManager.DeserializeValue(relA)
					local relCFb = ProjectManager.DeserializeValue(relB)
					if typeof(relCFa) == "CFrame" and typeof(relCFb) == "CFrame" then
						return targetCF * relCFa:Lerp(relCFb, alpha)
					end
				end
			end
			return Interpolation.Evaluate(a, b, frame)
		end
	end
	return keys[#keys].Value
end

-- =====================================================================
-- Value appliers (scene mutation)
-- =====================================================================
local function FromEnumName(name, enumType)
	local ok, e = pcall(function()
		return enumType[name]
	end)
	return ok and e or nil
end

function TimelineEngine:ApplyValue(track, channelName, value, frame)
	local target = track.Target
	if not (target and target.Parent) and track.Kind ~= "Cinema" and track.Kind ~= "Subtitle" and track.Kind ~= "Marker" then
		return
	end
	local ok = pcall(function()
		if track.Kind == "Rig" then
			local rig = self:EnsureRig(target)
			if not rig then
				return
			end
			if string.sub(channelName, 1, 5) == "Face/" then
				local controlName = string.sub(channelName, 6)
				if rig.FaceControls then
					local success, current = pcall(function()
						return rig.FaceControls[controlName]
					end)
					if success then
						local applied = value
						if typeof(current) == "boolean" then
							applied = value > 0.5
						end
						pcall(function()
							rig.FaceControls[controlName] = applied
						end)
					end
				end
			else
				if typeof(value) ~= "CFrame" then
					return
				end
				RigController.ApplyPose(rig, { [channelName] = value }, true)
			end
		elseif track.Kind == "Part" then
			if channelName == "CFrame" and typeof(value) == "CFrame" then
				track._lastApplied = value
				if target:IsA("Model") then
					target:PivotTo(value)
				else
					target.CFrame = value
				end
			elseif target:IsA("BasePart") then
				if channelName == "Size" then
					target.Size = value
				elseif channelName == "Color" then
					target.Color = value
				elseif channelName == "Transparency" then
					target.Transparency = value
				elseif channelName == "Reflectance" then
					target.Reflectance = value
				elseif channelName == "Material" then
					target.Material = FromEnumName(value, Enum.Material) or Enum.Material.Plastic
				elseif channelName == "CastShadow" then
					target.CastShadow = value
				elseif channelName == "Anchored" then
					target.Anchored = value
				end
			end
		elseif track.Kind == "Camera" then
			local cam = workspace.CurrentCamera
			if channelName == "CFrame" and typeof(value) == "CFrame" then
				local data = nil
				local channel = track.Channels and track.Channels.CFrame
				if channel then
					local governing = nil
					for _, key in ipairs(channel.Keys) do
						if key.Frame <= frame then
							governing = key
						end
					end
					data = governing and governing.Data
				end
				local applied = value
				if data and data.LookAt then
					local lookTarget = ProjectManager.PathToInstance(data.LookAt)
					if lookTarget and lookTarget:IsA("BasePart") then
						applied = CFrame.lookAt(value.Position, lookTarget.Position)
					end
				end
				if data and data.AttachTo then
					local attachPart = ProjectManager.PathToInstance(data.AttachTo)
					if attachPart and attachPart:IsA("BasePart") then
						local off = data.AttachOffset
						if typeof(off) ~= "CFrame" then
							off = CFrame.new()
						end
						applied = attachPart.CFrame * off
					end
				end
				cam.CameraType = Enum.CameraType.Scriptable
				cam.CFrame = applied
			elseif channelName == "FieldOfView" then
				cam.FieldOfView = value
			end
		elseif track.Kind == "Cinema" then
			-- values accumulated per pass; Gizmos.ShowCinema called once in EvaluateAtFrame
			track._cinema = track._cinema or {}
			track._cinema[channelName] = value
		elseif track.Kind == "Subtitle" then
			-- handled in EvaluateAtFrame via governing key Data
		elseif track.Kind == "Lighting" then
			local L = game:GetService("Lighting")
			if channelName == "ClockTime" then
				L.ClockTime = value
			elseif channelName == "Brightness" then
				L.Brightness = value
			elseif channelName == "FogStart" then
				L.FogStart = value
			elseif channelName == "FogEnd" then
				L.FogEnd = value
			elseif channelName == "Ambient" then
				L.Ambient = value
			elseif channelName == "OutdoorAmbient" then
				L.OutdoorAmbient = value
			elseif channelName == "FogColor" then
				L.FogColor = value
			end
		elseif track.Kind == "Atmosphere" then
			if channelName == "Density" then
				target.Density = value
			elseif channelName == "Offset" then
				target.Offset = value
			elseif channelName == "Haze" then
				target.Haze = value
			elseif channelName == "Glare" then
				target.Glare = value
			elseif channelName == "Color" then
				target.Color = value
			elseif channelName == "Decay" then
				target.Decay = value
			end
		elseif track.Kind == "ColorCorrection" then
			if channelName == "Brightness" then
				target.Brightness = value
			elseif channelName == "Contrast" then
				target.Contrast = value
			elseif channelName == "Saturation" then
				target.Saturation = value
			elseif channelName == "TintColor" then
				target.TintColor = value
			end
		elseif track.Kind == "Bloom" then
			if channelName == "Intensity" then
				target.Intensity = value
			elseif channelName == "Size" then
				target.Size = value
			elseif channelName == "Threshold" then
				target.Threshold = value
			end
		elseif track.Kind == "Blur" then
			target.Size = value
		elseif track.Kind == "DepthOfField" then
			if channelName == "FarIntensity" then
				target.FarIntensity = value
			elseif channelName == "NearIntensity" then
				target.NearIntensity = value
			elseif channelName == "FocusDistance" then
				target.FocusDistance = value
			end
		elseif track.Kind == "Terrain" then
			local terrain = workspace.Terrain
			if channelName == "WaterColor" then
				terrain.WaterColor = value
			elseif channelName == "WaterReflectance" then
				terrain.WaterReflectance = value
			elseif channelName == "WaterTransparency" then
				terrain.WaterTransparency = value
			elseif channelName == "WaterWaveSize" then
				terrain.WaterWaveSize = value
			elseif channelName == "WaterWaveSpeed" then
				terrain.WaterWaveSpeed = value
			end
		elseif track.Kind == "Light" then
			if channelName == "Brightness" then
				target.Brightness = value
			elseif channelName == "Range" then
				target.Range = value
			elseif channelName == "Angle" then
				target.Angle = value
			elseif channelName == "Color" then
				target.Color = value
			elseif channelName == "Enabled" then
				target.Enabled = value
			end
		elseif track.Kind == "Particle" then
			if channelName == "Enabled" then
				target.Enabled = value
			elseif channelName == "Rate" then
				target.Rate = value
			end
		elseif track.Kind == "Highlight" then
			if channelName == "FillTransparency" then
				target.FillTransparency = value
			elseif channelName == "OutlineTransparency" then
				target.OutlineTransparency = value
			elseif channelName == "FillColor" then
				target.FillColor = value
			elseif channelName == "OutlineColor" then
				target.OutlineColor = value
			end
		elseif track.Kind == "Beam" then
			if channelName == "Brightness" then
				target.Brightness = value
			elseif channelName == "Width0" then
				target.Width0 = value
			elseif channelName == "Width1" then
				target.Width1 = value
			elseif channelName == "Transparency0" then
				target.Transparency0 = value
			elseif channelName == "Transparency1" then
				target.Transparency1 = value
			elseif channelName == "Color0" then
				target.Color0 = ColorSequence.new(value)
			elseif channelName == "Color1" then
				target.Color1 = ColorSequence.new(value)
			end
		elseif track.Kind == "Trail" then
			if channelName == "Lifetime" then
				target.Lifetime = value
			end
		elseif track.Kind == "GuiObject" then
			if channelName == "Position" and typeof(value) == "Vector3" then
				target.Position = UDim2.fromOffset(math.floor(value.X), math.floor(value.Y))
			elseif channelName == "Size" and typeof(value) == "Vector3" then
				target.Size = UDim2.fromOffset(math.floor(value.X), math.floor(value.Y))
			elseif channelName == "Rotation" then
				target.Rotation = value
			elseif channelName == "BackgroundTransparency" then
				target.BackgroundTransparency = value
			elseif channelName == "BackgroundColor3" then
				target.BackgroundColor3 = value
			end
		end
	end)
	if not ok then
		-- silently ignore per-frame apply failures (missing instance etc.)
	end
end

-- =====================================================================
-- Audio preview (clones inside ctx.AudioHost — audible in Edit Mode)
-- =====================================================================
function TimelineEngine:StopAudio()
	if not self.Project then
		return
	end
	for _, track in ipairs(self.Project.Tracks) do
		if track.Kind == "Sound" and track._preview then
			pcall(function()
				track._preview:Stop()
				track._preview:Destroy()
			end)
			track._preview = nil
		end
	end
end

function TimelineEngine:UpdateAudio(prevFrame, frame)
	if not Ctx or not Ctx.AudioHost then
		return
	end
	local lo, hi = math.min(prevFrame, frame), math.max(prevFrame, frame)
	for _, track in ipairs(self.Project.Tracks) do
		if track.Kind == "Sound" and track.Target and track.Target.Parent then
			local actions = track.Channels and track.Channels.Action
			if actions then
				for _, key in ipairs(actions.Keys) do
					local crossed = key.Frame >= lo - 1e-9 and key.Frame <= hi + 1e-9
					if crossed then
						local action = (key.Data and key.Data.Action) or "Play"
						if not track._preview then
							local clone = track.Target:Clone()
							clone.Archivable = false
							clone.Parent = Ctx.AudioHost
							track._preview = clone
						end
						local s = track._preview
						if action == "Play" then
							s.TimePosition = (key.Data and key.Data.Offset) or 0
							s:Play()
						elseif action == "Stop" then
							s:Stop()
						elseif action == "Pause" then
							s:Pause()
						elseif action == "Resume" then
							s:Resume()
						end
					end
				end
			end
			-- volume / speed channels
			local vol = self:SampleChannel(track, "Volume", frame)
			if vol and track._preview then
				track._preview.Volume = vol
			end
			local spd = self:SampleChannel(track, "PlaybackSpeed", frame)
			if spd and track._preview then
				track._preview.PlaybackSpeed = spd
			end
			-- scrub-sync while playing
			local s = track._preview
			if s and s.IsPlaying then
				local playStart = 0
				if actions then
					for _, key in ipairs(actions.Keys) do
						if key.Frame <= frame and (key.Data and key.Data.Action) == "Play" then
							playStart = key.Frame
						end
					end
				end
				s.TimePosition = math.max(0, (frame - playStart) / math.max(self.Project.FPS, 1))
			end
		elseif track.Kind == "Particle" and track.Target and track.Target.Parent then
			local actions = track.Channels and track.Channels.Action
			if actions then
				for _, key in ipairs(actions.Keys) do
					local crossed = key.Frame >= lo - 1e-9 and key.Frame <= hi + 1e-9
					if crossed then
						local action = (key.Data and key.Data.Action) or "Emit"
						if action == "Emit" then
							track.Target:Emit((key.Data and key.Data.Count) or 20)
						else
							track.Target:Clear()
						end
					end
				end
			end
		end
	end
end

-- =====================================================================
-- Markers
-- =====================================================================
function TimelineEngine:BindOnMarker(fn)
	table.insert(self._markerCallbacks, fn)
end

-- =====================================================================
-- Evaluate
-- =====================================================================
function TimelineEngine:ActiveTracks()
	local anySolo = false
	for _, t in ipairs(self.Project.Tracks) do
		if t.Solo then
			anySolo = true
			break
		end
	end
	local out = {}
	for _, t in ipairs(self.Project.Tracks) do
		if not t.Muted and not t.ParentId then
			if not anySolo or t.Solo then
				table.insert(out, t)
			end
		end
	end
	return out
end

function TimelineEngine:EvaluateAtFrame(frame)
	if not self.Project then
		return
	end
	local prev = self._lastFrame or 0
	for _, track in ipairs(self:ActiveTracks()) do
		for channelName, channel in pairs(track.Channels) do
			if #channel.Keys > 0 then
				local value = self:SampleChannel(track, channelName, frame)
				if value ~= nil then
					-- record governing key Data for kinds that need it (subtitle/marker)
					if track.Kind == "Subtitle" or track.Kind == "Marker" then
						local governing = channel.Keys[1]
						for _, key in ipairs(channel.Keys) do
							if key.Frame <= frame then
								governing = key
							end
						end
						track._lastKeyData = governing.Data or {}
						track._lastKeyStart = governing.Frame
						local nextKey = nil
						for _, key in ipairs(channel.Keys) do
							if key.Frame > governing.Frame then
								nextKey = key
								break
							end
						end
						track._lastKeyEnd = nextKey and nextKey.Frame or (governing.Frame + self.Project.FPS)
					end
					if track.Kind ~= "Sound" and track.Kind ~= "Marker" then
						self:ApplyValue(track, channelName, value, frame)
					end
					-- subtitle via gizmo HUD
					if track.Kind == "Subtitle" and Gizmos then
						local data = track._lastKeyData or {}
						local text = tostring(data.Text or value)
						local cps = data.CPS or 15
						local elapsed = (frame - (track._lastKeyStart or 0)) / math.max(self.Project.FPS, 1)
						local visible = math.floor(elapsed * cps)
						local progress = #text > 0 and math.clamp(visible / #text, 0, 1) or 1
						Gizmos.ShowSubtitle(data, progress)
					end
				end
			end
		end
	end
	-- cinema accumulation across tracks
	local cinemaVals = nil
	for _, track in ipairs(self.Project.Tracks) do
		if track.Kind == "Cinema" and track._cinema and not track.Muted then
			cinemaVals = cinemaVals or { Letterbox = 0, Vignette = 0, Fade = 0 }
			for k, v in pairs(track._cinema) do
				cinemaVals[k] = v
			end
		end
	end
	if Gizmos then
		if cinemaVals then
			pcall(function()
				Gizmos.ShowCinema(cinemaVals.Letterbox or 0, cinemaVals.Vignette or 0, cinemaVals.Fade or 0)
			end)
		else
			pcall(function()
				Gizmos.ShowCinema(nil, nil, nil)
			end)
		end
	end
	-- marker crossings
	for _, track in ipairs(self.Project.Tracks) do
		local events = track.Channels and track.Channels.Events
		if events then
			for _, key in ipairs(events.Keys) do
				local id = track.Id .. "_" .. key.Id
				if key.Frame > prev - 1e-9 and key.Frame <= frame + 1e-9 and frame > prev then
					for _, fn in ipairs(self._markerCallbacks) do
						pcall(fn, track, key.Data or {}, key.Frame)
					end
				end
			end
		end
	end
	self._lastFrame = frame
	self.Project.PlaybackFrame = frame
	if Gizmos and Gizmos.Update then
		Gizmos.Update()
	end
	FireFrame(frame)
end

-- =====================================================================
-- Playback
-- =====================================================================
function TimelineEngine:Play()
	if not self.Project then
		return
	end
	if self.Playing then
		return
	end
	if not self._sceneSnapshot then
		self._sceneSnapshot = self:SnapshotScene()
	end
	self.Playing = true
	self.Project.Playing = true
	self.Connection = RunService.RenderStepped:Connect(function(dt)
		if not self.Playing then
			return
		end
		local prev = self.Frame
		local step = dt * self.Project.FPS * self.Speed
		self.Frame = self.Frame + step
		if self.Project.LoopEnabled then
			if self.Frame > self.Project.LoopOut then
				self.Frame = self.Project.LoopIn
			end
		elseif self.Frame >= self.Project.TotalFrames then
			self.Frame = self.Project.TotalFrames
			self:Pause()
		end
		self:EvaluateAtFrame(self.Frame)
		self:UpdateAudio(prev, self.Frame)
	end)
	FireChanged()
end

function TimelineEngine:Pause()
	local wasPlaying = self.Playing
	self.Playing = false
	if self.Project then
		self.Project.Playing = false
	end
	if self.Connection then
		self.Connection:Disconnect()
		self.Connection = nil
	end
	-- stop ON a frame so the next key doesn't land at 37.42
	if wasPlaying and self.Settings.SnapKeys and self.Project then
		local snapped = math.clamp(math.floor(self.Frame + 0.5), 0, self.Project.TotalFrames)
		if snapped ~= self.Frame then
			self.Frame = snapped
			self:EvaluateAtFrame(snapped)
		end
	end
	FireChanged()
end

function TimelineEngine:Stop()
	self:Pause()
	self:StopAudio()
	self:RestoreScene()
	if self.Project then
		self.Frame = 0
		self._lastFrame = 0
		self:EvaluateAtFrame(0)
	end
end

function TimelineEngine:SetFrame(frame)
	if self.Settings.SnapKeys then
		frame = math.floor(frame + 0.5)
	end
	frame = math.clamp(math.floor(frame * 1000 + 0.5) / 1000, 0, self.Project.TotalFrames)
	local prev = self.Frame
	self.Frame = frame
	self:EvaluateAtFrame(frame)
	self:UpdateAudio(prev, frame)
end

function TimelineEngine:SetSpeed(mult)
	self.Speed = mult
	if self.Project then
		self.Project.Speed = mult
	end
end

function TimelineEngine:IsPlaying()
	return self.Playing
end

function TimelineEngine:GetFrame()
	return self.Frame
end

-- =====================================================================
-- Scene snapshot / restore
-- =====================================================================
function TimelineEngine:SnapshotScene()
	local snap = { Parts = {}, Env = {}, Camera = nil }
	for _, track in ipairs(self.Project.Tracks) do
		local target = track.Target
		if target then
			if track.Kind == "Part" and target:IsA("BasePart") and target.Parent then
				table.insert(snap.Parts, {
					Instance = target,
					CFrame = target.CFrame,
					Size = target.Size,
					Color = target.Color,
					Transparency = target.Transparency,
					Reflectance = target.Reflectance,
					Material = target.Material,
					CastShadow = target.CastShadow,
					Anchored = target.Anchored,
				})
			elseif track.Kind == "Rig" and target:IsA("Model") then
				-- rig parts animated via C0; restore via RigController.ResetPose
				table.insert(snap, { Rig = target })
			elseif track.Kind == "GuiObject" and target.Parent then
				table.insert(snap.Parts, {
					Instance = target,
					IsGui = true,
					Position = target.Position,
					Size = target.Size,
					Rotation = target.Rotation,
					BackgroundTransparency = target.BackgroundTransparency,
					BackgroundColor3 = target.BackgroundColor3,
				})
			end
		end
	end
	local L = game:GetService("Lighting")
	snap.Env.Lighting = {
		ClockTime = L.ClockTime,
		Brightness = L.Brightness,
		Ambient = L.Ambient,
		OutdoorAmbient = L.OutdoorAmbient,
		FogStart = L.FogStart,
		FogEnd = L.FogEnd,
		FogColor = L.FogColor,
	}
	local cam = workspace.CurrentCamera
	if cam then
		snap.Camera = {
			CameraType = cam.CameraType,
			CFrame = cam.CFrame,
			FieldOfView = cam.FieldOfView,
		}
	end
	return snap
end

function TimelineEngine:RestoreScene()
	local snap = self._sceneSnapshot
	if not snap then
		return
	end
	for _, entry in ipairs(snap) do
		if entry.Rig and RigController then
			local rig = self:EnsureRig(entry.Rig)
			if rig then
				RigController.ResetPose(rig)
			end
		end
	end
	for _, part in ipairs(snap.Parts) do
		local t = part.Instance
		if t and t.Parent then
			if part.IsGui then
				pcall(function()
					t.Position = part.Position
					t.Size = part.Size
					t.Rotation = part.Rotation
					t.BackgroundTransparency = part.BackgroundTransparency
					t.BackgroundColor3 = part.BackgroundColor3
				end)
			else
				pcall(function()
					t.CFrame = part.CFrame
					t.Size = part.Size
					t.Color = part.Color
					t.Transparency = part.Transparency
					t.Reflectance = part.Reflectance
					t.Material = part.Material
					t.CastShadow = part.CastShadow
					t.Anchored = part.Anchored
				end)
			end
		end
	end
	if snap.Env.Lighting then
		local L = game:GetService("Lighting")
		local s = snap.Env.Lighting
		pcall(function()
			L.ClockTime = s.ClockTime
			L.Brightness = s.Brightness
			L.Ambient = s.Ambient
			L.OutdoorAmbient = s.OutdoorAmbient
			L.FogStart = s.FogStart
			L.FogEnd = s.FogEnd
			L.FogColor = s.FogColor
		end)
	end
	if snap.Camera and workspace.CurrentCamera then
		local cam = workspace.CurrentCamera
		pcall(function()
			cam.CameraType = snap.Camera.CameraType
			cam.CFrame = snap.Camera.CFrame
			cam.FieldOfView = snap.Camera.FieldOfView
		end)
	end
	if Gizmos then
		pcall(function()
			Gizmos.ShowCinema(nil, nil, nil)
		end)
	end
	self._sceneSnapshot = nil
end

-- =====================================================================
-- Undo (project snapshots via ProjectManager)
-- =====================================================================
function TimelineEngine:Snapshot()
	local ok, json = pcall(function()
		return ProjectManager.SerializeProject(self.Project)
	end)
	if ok then
		local ok2, tbl = pcall(function()
			return HttpService:JSONDecode(json)
		end)
		if ok2 then
			return tbl
		end
	end
	return nil
end

function TimelineEngine:Restore(snap)
	if not snap then
		return
	end
	local ok, project = pcall(function()
		return ProjectManager.DeserializeProject(HttpService:JSONEncode(snap))
	end)
	if ok and project then
		-- Re-attach the REAL instances by track id. Resolving by name path
		-- alone picks the wrong model when two share a name (e.g. "Rig").
		self._targetById = self._targetById or {}
		for _, t in ipairs(self.Project.Tracks) do
			if t.Target then
				self._targetById[t.Id] = t.Target
			end
		end
		for _, t in ipairs(project.Tracks or {}) do
			local known = self._targetById[t.Id]
			if known and known.Parent then
				t.Target = known
			end
		end
		-- undo/redo must NOT throw you back to frame 0
		self:LoadProjectTable(project, true)
	end
end

function TimelineEngine:PushUndo(label)
	local snap = self:Snapshot()
	if snap then
		ProjectManager.PushUndo(label, snap)
	end
end

function TimelineEngine:Undo()
	local cur = self:Snapshot()
	local prev = ProjectManager.Undo(cur)
	if prev then
		self:Restore(prev)
		Notify("Undo", "ok")
	else
		Notify("Nothing to undo", "warn")
	end
end

function TimelineEngine:Redo()
	local cur = self:Snapshot()
	local nxt = ProjectManager.Redo(cur)
	if nxt then
		self:Restore(nxt)
		Notify("Redo", "ok")
	else
		Notify("Nothing to redo", "warn")
	end
end

-- =====================================================================
-- Current-value readers (used by "key this channel" buttons)
-- =====================================================================
function TimelineEngine:ReadCurrentValue(track, channelName)
	local target = track.Target
	if track.Kind == "Rig" and target then
		local rig = self:EnsureRig(target)
		if not rig then
			return nil
		end
		local entry = rig.Joints[channelName]
		if entry and entry.Motor and entry.Motor.Parent then
			return RigController.GetJointTransform(entry)
		end
		local bone = rig.Bones[channelName]
		if bone and bone.Bone then
			return bone.Bone.Transform
		end
		if string.sub(channelName, 1, 5) == "Face/" and rig.FaceControls then
			local ok, v = pcall(function()
				return rig.FaceControls[string.sub(channelName, 6)]
			end)
			if ok then
				if typeof(v) == "boolean" then
					return v and 1 or 0
				end
				return v
			end
		end
		return nil
	end
	if not target and track.Kind ~= "Lighting" and track.Kind ~= "Terrain" then
		return nil
	end
	local ok, v = pcall(function()
		if channelName == "CFrame" then
			if target:IsA("Model") then
				return target:GetPivot()
			end
			return target.CFrame
		end
		local raw
		if track.Kind == "Lighting" then
			raw = (game:GetService("Lighting") :: any)[channelName]
		elseif track.Kind == "Terrain" then
			raw = (workspace.Terrain :: any)[channelName]
		else
			raw = (target :: any)[channelName]
		end
		if typeof(raw) == "EnumItem" then
			return raw.Name
		elseif typeof(raw) == "UDim2" then
			return Vector3.new(raw.X.Offset, raw.Y.Offset, 0)
		elseif typeof(raw) == "ColorSequence" then
			return raw.Keypoints[1].Value
		end
		return raw
	end)
	if ok then
		return v
	end
	return nil
end

-- Key ONE channel with whatever value it has right now in the scene.
function TimelineEngine:KeyChannel(trackId, channelName, frame)
	local track = self:GetTrack(trackId)
	if not track then
		return nil
	end
	local value = self:ReadCurrentValue(track, channelName)
	if value == nil then
		Notify("Cannot read a value for " .. tostring(channelName), "warn")
		return nil
	end
	self:PushUndo("Key Channel")
	return (self:_UserKey(trackId, channelName, value))
end

-- Key every channel of one track (Rig: only joints that are posed or already
-- animated, so the dope sheet does not fill up with useless keys).
function TimelineEngine:KeyTrack(trackId, frame)
	local track = self:GetTrack(trackId)
	if not track then
		return 0
	end
	frame = frame or self.Frame
	self:PushUndo("Key Track")
	self._suspendChanged = true
	local count = 0
	for _, channelName in ipairs(track.ChannelOrder or {}) do
		local channel = track.Channels[channelName]
		if channel and channelName ~= "Action" and channelName ~= "Events" and channelName ~= "Text" then
			local value = self:ReadCurrentValue(track, channelName)
			local worth = value ~= nil
			if worth and track.Kind == "Rig" and typeof(value) == "CFrame" and #channel.Keys == 0 then
				local ax, ay, az = value:ToEulerAnglesXYZ()
				worth = value.Position.Magnitude > 1e-4 or math.abs(ax) + math.abs(ay) + math.abs(az) > 1e-4
			end
			if worth then
				self:_UserKey(trackId, channelName, value)
				count += 1
			end
		end
	end
	self._suspendChanged = nil
	FireChanged()
	Notify(("Keyed %d channel(s) of %s at frame %d"):format(count, track.Name, math.floor(self:KeyFrameNow())), count > 0 and "ok" or "warn")
	return count
end

-- Apply an easing preset to all selected keys.
function TimelineEngine:SetSelectedEasing(easing, direction)
	local sel = self:SelectedKeys()
	if #sel == 0 then
		Notify("Select keys first", "warn")
		return
	end
	self:PushUndo("Set Easing")
	for _, s in ipairs(sel) do
		s.Key.Easing = easing
		if direction then
			s.Key.Direction = direction
		end
		if easing == "Bezier" and not s.Key.Bezier then
			s.Key.Bezier = { 0.25, 0.1, 0.75, 0.9 }
		elseif easing ~= "Bezier" then
			s.Key.Bezier = nil
		end
	end
	FireChanged()
	Notify(("Easing %s %s on %d key(s)"):format(easing, direction or "", #sel), "ok")
end

-- Select every key at (about) a frame, optionally only on one track.
function TimelineEngine:SelectKeysAtFrame(frame, trackId, additive)
	if not additive then
		self.Selection = {}
	end
	for _, track in ipairs(self.Project.Tracks) do
		if trackId == nil or track.Id == trackId then
			for channelName, channel in pairs(track.Channels) do
				for _, key in ipairs(channel.Keys) do
					if math.abs(key.Frame - frame) < 0.01 then
						self.Selection[track.Id .. "|" .. channelName .. "|" .. key.Id] = true
					end
				end
			end
		end
	end
	FireChanged()
end

function TimelineEngine:ClearSelection()
	self.Selection = {}
	FireChanged()
end

function TimelineEngine:LastKeyFrame()
	local last = 0
	for _, track in ipairs(self.Project.Tracks) do
		for _, channel in pairs(track.Channels) do
			local n = #channel.Keys
			if n > 0 then
				last = math.max(last, channel.Keys[n].Frame)
			end
		end
	end
	return last
end

-- =====================================================================
-- Relink a track whose object went missing (renamed / deleted / new place)
-- =====================================================================
function TimelineEngine:RelinkTrack(trackId, inst)
	local track = self:GetTrack(trackId)
	if not (track and inst) then
		return false
	end
	self:PushUndo("Relink Track")
	if track.Target then
		self._rigCache[track.Target] = nil
	end
	track.Target = inst
	track.TargetPath = ProjectManager.InstanceToPath(inst)
	self._targetById = self._targetById or {}
	self._targetById[track.Id] = inst
	if track.Kind == "Rig" then
		local rig = self:EnsureRig(inst)
		if rig then
			for _, jointName in ipairs(rig.Order) do
				if not track.Channels[jointName] then
					track.Channels[jointName] = { Name = jointName, Keys = {} }
				end
			end
			track.ChannelOrder = track.ChannelOrder or {}
			local known = {}
			for _, n in ipairs(track.ChannelOrder) do
				known[n] = true
			end
			for _, jointName in ipairs(rig.Order) do
				if not known[jointName] then
					table.insert(track.ChannelOrder, jointName)
				end
			end
		end
	end
	self:_RewireWatchers()
	FireChanged()
	self:EvaluateAtFrame(self.Frame)
	Notify("Relinked " .. track.Name .. " → " .. inst:GetFullName(), "ok")
	return true
end

function TimelineEngine:IsTrackMissing(track)
	if track.Kind == "Marker" or track.Kind == "Subtitle" or track.Kind == "Cinema" or track.Kind == "Lighting" or track.Kind == "Terrain" then
		return false
	end
	return not (track.Target and track.Target.Parent)
end

-- =====================================================================
-- Pose clipboard (whole rig): copy here, paste anywhere, optionally mirrored
-- =====================================================================
function TimelineEngine:CopyPose(trackId)
	local track = self:GetTrack(trackId)
	if not (track and track.Kind == "Rig" and track.Target) then
		Notify("Pick a rig first", "warn")
		return
	end
	local rig = self:EnsureRig(track.Target)
	if not rig then
		return
	end
	local pose = {}
	local n = 0
	for _, jointName in ipairs(rig.Order) do
		local v = self:ReadCurrentValue(track, jointName)
		if typeof(v) == "CFrame" then
			pose[jointName] = v
			n += 1
		end
	end
	self._poseClipboard = { Pose = pose, From = track.Name, Frame = self.Frame }
	Notify(("Copied pose of %s (%d joints) @ %d"):format(track.Name, n, math.floor(self.Frame)), "ok")
end

function TimelineEngine:HasPoseClipboard()
	return self._poseClipboard ~= nil
end

function TimelineEngine:PastePose(trackId, mirrored)
	local clip = self._poseClipboard
	local track = self:GetTrack(trackId)
	if not clip then
		Notify("Copy a pose first", "warn")
		return
	end
	if not (track and track.Kind == "Rig" and track.Target) then
		Notify("Pick a rig first", "warn")
		return
	end
	local rig = self:EnsureRig(track.Target)
	if not rig then
		return
	end
	self:PushUndo(mirrored and "Paste Mirrored Pose" or "Paste Pose")
	self._suspendChanged = true
	local count = 0
	for jointName, value in pairs(clip.Pose) do
		local dst, v = jointName, value
		if mirrored then
			dst = rig.Mirror[jointName] or jointName
			v = RigController.MirrorCFrame(value)
		end
		if rig.Joints[dst] and track.Channels[dst] then
			RigController.ApplyPose(rig, { [dst] = v }, true)
			local ax, ay, az = v:ToEulerAnglesXYZ()
			local posed = v.Position.Magnitude > 1e-4 or math.abs(ax) + math.abs(ay) + math.abs(az) > 1e-4
			if posed or #track.Channels[dst].Keys > 0 then
				self:_UserKey(track.Id, dst, v)
				count += 1
			end
		end
	end
	self._suspendChanged = nil
	FireChanged()
	if Gizmos and Gizmos.Update then
		Gizmos.Update()
	end
	Notify(("Pasted %spose → %d joint key(s) @ %d"):format(mirrored and "mirrored " or "", count, math.floor(self.Frame)), "ok")
end

-- =====================================================================
-- Import a Roblox KeyframeSequence (from AnimSaves, another plugin, or the
-- Toolbox) into a rig track as editable keys.
-- =====================================================================
local POSE_EASING_IN = {
	Linear = "Linear",
	Constant = "Constant",
	Cubic = "Cubic",
	CubicV2 = "Cubic",
	Elastic = "Elastic",
	Bounce = "Bounce",
}

function TimelineEngine:ImportKeyframeSequence(ks, trackId)
	local track = self:GetTrack(trackId)
	if not (ks and ks:IsA("KeyframeSequence")) then
		Notify("Select a KeyframeSequence first", "warn")
		return 0
	end
	if not (track and track.Kind == "Rig" and track.Target) then
		Notify("Add / pick a rig first", "warn")
		return 0
	end
	local rig = self:EnsureRig(track.Target)
	if not rig then
		return 0
	end
	-- part name -> joint name
	local jointByPart = {}
	for name, j in pairs(rig.Joints) do
		if j.Motor and j.Motor.Part1 then
			jointByPart[j.Motor.Part1.Name] = name
		end
	end
	self:PushUndo("Import Animation")
	self._suspendChanged = true
	local fps = self.Project.FPS
	local count, lastFrame = 0, 0
	local unknown = {}
	for _, kf in ipairs(ks:GetChildren()) do
		if kf:IsA("Keyframe") then
			local frame = math.floor(kf.Time * fps * 1000 + 0.5) / 1000
			lastFrame = math.max(lastFrame, frame)
			for _, pose in ipairs(kf:GetDescendants()) do
				if pose:IsA("Pose") and pose.Weight > 0 then
					local jointName = jointByPart[pose.Name]
					if jointName and track.Channels[jointName] then
						local style = POSE_EASING_IN[pose.EasingStyle.Name] or "Auto"
						-- Roblox pose directions are inverted vs. TweenService
						local dir = pose.EasingDirection.Name
						if dir == "In" then
							dir = "Out"
						elseif dir == "Out" then
							dir = "In"
						end
						self:AddKeyframe(track.Id, jointName, frame, pose.CFrame, { Easing = style, Direction = dir })
						count += 1
					else
						unknown[pose.Name] = true
					end
				end
			end
		end
	end
	self._suspendChanged = nil
	if lastFrame > self.Project.TotalFrames then
		self.Project.TotalFrames = math.ceil(lastFrame)
		self.Project.LoopOut = self.Project.TotalFrames
	end
	if ks.Loop then
		self.Project.LoopEnabled = true
	end
	pcall(function()
		self.Project.Priority = ks.Priority
	end)
	FireChanged()
	self:EvaluateAtFrame(self.Frame)
	local skipped = 0
	for _ in pairs(unknown) do
		skipped += 1
	end
	Notify(("Imported %d key(s) from %s%s"):format(count, ks.Name, skipped > 0 and ("  (" .. skipped .. " unknown part(s) skipped)") or ""), count > 0 and "ok" or "warn")
	return count
end

-- =====================================================================
-- Smart tools
-- =====================================================================
-- Breakdown ("tween machine"): pose = blend between the previous and the next
-- key of each animated channel at `weight` (0 = previous, 1 = next), keyed at
-- the playhead. onlyChannel limits it to one joint.
function TimelineEngine:Breakdown(trackId, weight, onlyChannel)
	local track = self:GetTrack(trackId)
	if not track then
		return 0
	end
	local frame = self.Frame
	self:PushUndo("Breakdown")
	self._suspendChanged = true
	local count = 0
	for name, channel in pairs(track.Channels) do
		if (onlyChannel == nil or name == onlyChannel) and #channel.Keys > 0 then
			local prev, nxt = nil, nil
			for _, k in ipairs(channel.Keys) do
				if k.Frame < frame - 0.01 then
					prev = k
				elseif k.Frame > frame + 0.01 and not nxt then
					nxt = k
				end
			end
			if prev and nxt then
				local v = Interpolation.LerpValue(prev.Value, nxt.Value, weight)
				self:_UserKey(track.Id, name, v)
				count += 1
			end
		end
	end
	self._suspendChanged = nil
	self:EvaluateAtFrame(frame)
	FireChanged()
	if count == 0 then
		Notify("Breakdown needs a key before AND after the playhead", "warn")
	else
		Notify(("Breakdown %d%% on %d channel(s)"):format(math.floor(weight * 100 + 0.5), count), "ok")
	end
	return count
end

-- Retime the selected keys around the earliest one (factor < 1 = faster)
function TimelineEngine:ScaleSelected(factor)
	local sel = self:SelectedKeys()
	if #sel < 2 then
		Notify("Select at least 2 keys to retime", "warn")
		return
	end
	self:PushUndo("Retime Keys")
	local anchor = math.huge
	for _, s in ipairs(sel) do
		anchor = math.min(anchor, s.Key.Frame)
	end
	local moving = {}
	for _, s in ipairs(sel) do
		moving[s.Key] = true
		s.Key.Frame = math.max(0, math.floor(anchor + (s.Key.Frame - anchor) * factor + 0.5))
	end
	for _, track in ipairs(self.Project.Tracks) do
		for _, channel in pairs(track.Channels) do
			-- drop unselected keys that a retimed key landed on
			for i = #channel.Keys, 1, -1 do
				local k = channel.Keys[i]
				if not moving[k] then
					for _, s in ipairs(sel) do
						if s.Track == track and channel.Keys ~= nil and track.Channels[s.Channel] == channel and math.abs(s.Key.Frame - k.Frame) < 0.01 then
							table.remove(channel.Keys, i)
							break
						end
					end
				end
			end
			table.sort(channel.Keys, function(a, b)
				return a.Frame < b.Frame
			end)
		end
	end
	FireChanged()
	Notify(factor < 1 and "Keys sped up" or "Keys slowed down", "ok")
end

-- Make every animated channel end where it started and loop the range, so a
-- cycle (walk, idle, spin) repeats without a pop. The spline wraps around.
function TimelineEngine:MakeSeamlessLoop()
	local endFrame = self:LastKeyFrame()
	if self.Project.LoopEnabled and self.Project.LoopOut > 0 then
		endFrame = self.Project.LoopOut
	end
	if endFrame <= 0 then
		Notify("Add keys first", "warn")
		return
	end
	self:PushUndo("Seamless Loop")
	self._suspendChanged = true
	local startFrame = math.huge
	local count = 0
	for _, track in ipairs(self.Project.Tracks) do
		for name, channel in pairs(track.Channels) do
			if #channel.Keys > 0 and name ~= "Events" and name ~= "Action" and name ~= "Text" then
				local first = channel.Keys[1]
				startFrame = math.min(startFrame, first.Frame)
				if first.Frame < endFrame - 0.5 then
					self:AddKeyframe(track.Id, name, endFrame, first.Value, {
						Easing = first.Easing,
						Direction = first.Direction,
						Bezier = first.Bezier,
					})
					count += 1
				end
			end
		end
	end
	self._suspendChanged = nil
	if startFrame == math.huge then
		startFrame = 0
	end
	self.Project.LoopIn = math.floor(startFrame)
	self.Project.LoopOut = math.floor(endFrame)
	self.Project.LoopEnabled = true
	FireChanged()
	Notify(("Seamless loop %d → %d (%d channel(s) closed)"):format(self.Project.LoopIn, self.Project.LoopOut, count), "ok")
end

-- Convert the selected keys (or all keys when none are selected) to Auto Smooth
function TimelineEngine:SmoothAll()
	local sel = self:SelectedKeys()
	local list = {}
	if #sel > 0 then
		for _, s in ipairs(sel) do
			table.insert(list, s.Key)
		end
	else
		for _, track in ipairs(self.Project.Tracks) do
			for name, channel in pairs(track.Channels) do
				if name ~= "Events" and name ~= "Action" and name ~= "Text" then
					for _, k in ipairs(channel.Keys) do
						table.insert(list, k)
					end
				end
			end
		end
	end
	if #list == 0 then
		Notify("No keys", "warn")
		return
	end
	self:PushUndo("Smooth Keys")
	for _, k in ipairs(list) do
		k.Easing = "Auto"
		k.Bezier = nil
	end
	FireChanged()
	self:EvaluateAtFrame(self.Frame)
	Notify(("%d key(s) set to Auto Smooth"):format(#list), "ok")
end

-- =====================================================================
-- Ops
-- =====================================================================
function TimelineEngine:KeyAllJoints(frame)
	self:PushUndo("Key All Joints")
	local count = 0
	for _, track in ipairs(self:ActiveTracks()) do
		if track.Kind == "Rig" and track.Target then
			local rig = self:EnsureRig(track.Target)
			if rig then
				for _, jointName in ipairs(rig.Order) do
					local entry = rig.Joints[jointName]
					if entry and entry.Motor and entry.Motor.Parent then
						local ok, t = pcall(function()
							return entry.Rest0:Inverse() * entry.Motor.C0
						end)
						if ok then
							self:AddKeyframe(track.Id, jointName, frame, t)
							count += 1
						end
					end
				end
				for boneName, entry in pairs(rig.Bones) do
					if not rig.Joints[boneName] then
						local ok, t = pcall(function()
							return entry.Bone.Transform
						end)
						if ok then
							self:AddKeyframe(track.Id, boneName, frame, t)
							count += 1
						end
					end
				end
			end
		end
	end
	Notify(("Keyed %d joints at frame %d"):format(count, math.floor(frame)), "ok")
end

-- Capture the CURRENT scene state of every active track at `frame`.
-- This is the "Save Position" step of the easy workflow:
--   select objects -> Add Selected -> move them -> Capture Pose.
-- It keys rigs, parts/models, cameras and the special property tracks so the
-- whole scene is snapshotted in one click.
function TimelineEngine:CapturePose(frame)
	frame = frame or self:GetFrame()
	self:PushUndo("Capture Pose")
	self._suspendChanged = true
	local count = 0
	local ease = { Easing = "Auto", Direction = "InOut" }
	for _, track in ipairs(self:ActiveTracks()) do
		local target = track.Target
		if track.Kind == "Rig" and target then
			-- smart: key joints that are posed or already animated, skip the
			-- untouched ones so the dope sheet stays clean
			local rig = self:EnsureRig(target)
			if rig then
				local names = {}
				for _, jointName in ipairs(rig.Order) do
					table.insert(names, jointName)
				end
				for boneName in pairs(rig.Bones) do
					if not rig.Joints[boneName] then
						table.insert(names, boneName)
					end
				end
				for _, name in ipairs(names) do
					local channel = track.Channels[name]
					local value = self:ReadCurrentValue(track, name)
					if channel and typeof(value) == "CFrame" then
						local ax, ay, az = value:ToEulerAnglesXYZ()
						local posed = value.Position.Magnitude > 1e-4 or math.abs(ax) + math.abs(ay) + math.abs(az) > 1e-4
						if posed or #channel.Keys > 0 then
							self:_UserKey(track.Id, name, value)
							count += 1
						end
					end
				end
			end
		elseif track.Kind == "Part" and target then
			local ok, cf = pcall(function()
				if target:IsA("Model") then
					return target:GetPivot()
				end
				return target.CFrame
			end)
			if ok and cf then
				self:_UserKey(track.Id, "CFrame", cf)
				count += 1
			end
		elseif track.Kind == "Camera" and target then
			local ok, cf = pcall(function()
				return target.CFrame
			end)
			if ok and cf then
				self:_UserKey(track.Id, "CFrame", cf)
				count += 1
			end
			local ok2, fov = pcall(function()
				return target.FieldOfView
			end)
			if ok2 and fov then
				self:_UserKey(track.Id, "FieldOfView", fov)
				count += 1
			end
		end
	end
	self._suspendChanged = nil
	FireChanged()
	Notify(("Keyed %d channel(s) at frame %d"):format(count, math.floor(self:KeyFrameNow())), count > 0 and "ok" or "warn")
	return count
end

function TimelineEngine:Split(atFrame)
	self:PushUndo("Split")
	local count = 0
	for _, sel in ipairs(self:SelectedKeys()) do
		if sel.Key.Frame < atFrame then
			local nxt = nil
			local channel = sel.Track.Channels[sel.Channel]
			for _, key in ipairs(channel.Keys) do
				if key.Frame > sel.Key.Frame and (nxt == nil or key.Frame < nxt.Frame) then
					nxt = key
				end
			end
			if nxt and atFrame < nxt.Frame then
				local value = Interpolation.Evaluate(sel.Key, nxt, atFrame)
				self:AddKeyframe(sel.TrackId, sel.Channel, atFrame, value, {
					Easing = sel.Key.Easing,
					Direction = sel.Key.Direction,
					Bezier = sel.Key.Bezier,
				})
				count += 1
			end
		end
	end
	Notify(("Split added %d keys at frame %d"):format(count, math.floor(atFrame)), "ok")
end

function TimelineEngine:Fill(startF, endF)
	self:PushUndo("Fill")
	local count = 0
	for _, sel in ipairs(self:SelectedKeys()) do
		for f = math.floor(startF), math.floor(endF) do
			local value = self:SampleChannel(sel.Track, sel.Channel, f)
			if value ~= nil then
				self:AddKeyframe(sel.TrackId, sel.Channel, f, value, {
					Easing = "Linear",
					Direction = "InOut",
				})
				count += 1
			end
		end
	end
	Notify(("Filled %d keys"):format(count), "ok")
end

function TimelineEngine:Looper()
	self:PushUndo("Looper")
	local a, b = self.Project.LoopIn, self.Project.LoopOut
	local span = b - a
	if span <= 0 then
		Notify("Set loop range first", "warn")
		return
	end
	local count = 0
	for _, track in ipairs(self:ActiveTracks()) do
		for channelName, channel in pairs(track.Channels) do
			local inRange = {}
			for _, key in ipairs(channel.Keys) do
				if key.Frame >= a and key.Frame <= b then
					table.insert(inRange, key)
				end
			end
			for _, key in ipairs(inRange) do
				if key.Frame + span <= self.Project.TotalFrames then
					local data = key.Data
					if data then
						local copy = {}
						for k, v in pairs(data) do
							copy[k] = v
						end
						data = copy
					end
					self:AddKeyframe(track.Id, channelName, key.Frame + span, key.Value, {
						Easing = key.Easing,
						Direction = key.Direction,
						Bezier = key.Bezier,
						Data = data,
					})
					count += 1
				end
			end
		end
	end
	Notify(("Looper appended %d keys"):format(count), "ok")
end

function TimelineEngine:MirrorPose()
	self:PushUndo("Mirror Pose")
	local count = 0
	for _, sel in ipairs(self:SelectedKeys()) do
		if sel.Track.Kind == "Rig" then
			local rig = self:EnsureRig(sel.Track.Target)
			if rig and rig.Mirror[sel.Channel] and typeof(sel.Key.Value) == "CFrame" then
				local mirrored = RigController.MirrorCFrame(sel.Key.Value)
				-- move key to the mirrored joint channel
				local srcChannel = sel.Track.Channels[sel.Channel]
				local dstChannel = sel.Track.Channels[rig.Mirror[sel.Channel]]
				if srcChannel and dstChannel then
					for i, key in ipairs(srcChannel.Keys) do
						if key.Id == sel.Key.Id then
							table.remove(srcChannel.Keys, i)
							break
						end
					end
					local newKey = {
						Id = NewId("k"),
						Frame = sel.Key.Frame,
						Value = mirrored,
						Easing = sel.Key.Easing,
						Direction = sel.Key.Direction,
						Bezier = sel.Key.Bezier,
						Data = sel.Key.Data,
					}
					table.insert(dstChannel.Keys, newKey)
					table.sort(dstChannel.Keys, function(a, b)
						return a.Frame < b.Frame
					end)
					count += 1
				end
			end
		end
	end
	Notify(("Mirrored %d keys"):format(count), "ok")
end

function TimelineEngine:TimeStretch(factor, anchorFrame)
	self:PushUndo("Time Stretch")
	for _, track in ipairs(self.Project.Tracks) do
		for _, channel in pairs(track.Channels) do
			for _, key in ipairs(channel.Keys) do
				key.Frame = math.max(0, math.floor((anchorFrame + (key.Frame - anchorFrame) * factor) * 1000 + 0.5) / 1000)
			end
			table.sort(channel.Keys, function(a, b)
				return a.Frame < b.Frame
			end)
		end
	end
	FireChanged()
	Notify("Time stretched x" .. tostring(factor), "ok")
end

function TimelineEngine:Offset(deltaFrames)
	self:PushUndo("Offset")
	for _, sel in ipairs(self:SelectedKeys()) do
		sel.Key.Frame = math.max(0, sel.Key.Frame + deltaFrames)
	end
	for _, track in ipairs(self.Project.Tracks) do
		for _, channel in pairs(track.Channels) do
			table.sort(channel.Keys, function(a, b)
				return a.Frame < b.Frame
			end)
		end
	end
	FireChanged()
end

function TimelineEngine:Reverse(rangeA, rangeB)
	self:PushUndo("Reverse")
	for _, track in ipairs(self.Project.Tracks) do
		for channelName, channel in pairs(track.Channels) do
			local inRange = {}
			for _, key in ipairs(channel.Keys) do
				if key.Frame >= rangeA and key.Frame <= rangeB then
					table.insert(inRange, key)
				end
			end
			for _, key in ipairs(inRange) do
				key.Frame = rangeA + (rangeB - key.Frame)
			end
			table.sort(channel.Keys, function(a, b)
				return a.Frame < b.Frame
			end)
		end
	end
	FireChanged()
end

function TimelineEngine:ApplyWiggle(config, frameA, frameB)
	self:PushUndo("Apply Wiggle")
	local seed = (config and config.Seed) or math.random(1, 100000)
	local count = 0
	for _, sel in ipairs(self:SelectedKeys()) do
		for f = math.floor(frameA), math.floor(frameB) do
			local base = self:SampleChannel(sel.Track, sel.Channel, f)
			if base ~= nil then
				local timeSec = (f - frameA) / math.max(self.Project.FPS, 1)
				local ok, wiggled = pcall(function()
					return Interpolation.SampleWiggle(base, timeSec, seed, config)
				end)
				if ok and wiggled ~= nil then
					self:AddKeyframe(sel.TrackId, sel.Channel, f, wiggled, {
						Easing = "Linear",
						Direction = "InOut",
					})
					count += 1
				end
			end
		end
	end
	Notify(("Wiggle baked onto %d keys"):format(count), "ok")
end

function TimelineEngine:SetDynamicParent(trackId, targetInstance, frameA, frameB)
	self:PushUndo("Set Dynamic Parent")
	local track = self:GetTrack(trackId)
	if not (track and targetInstance) then
		return
	end
	track.ParentBindings = track.ParentBindings or {}
	local worldA = nil
	pcall(function()
		worldA = targetInstance.CFrame
	end)
	for _, key in ipairs(track.Channels.CFrame.Keys or {}) do
		if key.Frame >= frameA and key.Frame <= frameB then
			local ok, rel = pcall(function()
				return worldA:Inverse() * key.Value
			end)
			if ok then
				key.Data = key.Data or {}
				key.Data.ParentRel = ProjectManager.SerializeValue(rel)
			end
		end
	end
	table.insert(track.ParentBindings, {
		TargetPath = ProjectManager.InstanceToPath(targetInstance),
		Target = targetInstance,
		FrameA = frameA,
		FrameB = frameB,
	})
	FireChanged()
	Notify("Dynamic parent set on " .. track.Name, "ok")
end

function TimelineEngine:Group()
	self:PushUndo("Group")
	local selectedTracks = {}
	local seen = {}
	for _, sel in ipairs(self:SelectedKeys()) do
		if not seen[sel.TrackId] then
			seen[sel.TrackId] = true
			table.insert(selectedTracks, sel.Track)
		end
	end
	if #selectedTracks < 2 then
		Notify("Select keys on 2+ tracks to group", "warn")
		return
	end
	local group = {
		Id = NewId("track"),
		Name = "Group",
		Kind = "Group",
		Category = "Group",
		TargetPath = nil,
		Target = nil,
		Children = {},
		ParentId = nil,
		Expanded = true,
		Solo = false,
		Muted = false,
		Locked = false,
		Color = Constants.TRACK_COLORS[1],
		Height = 32,
		Channels = {},
	}
	for _, track in ipairs(selectedTracks) do
		track.ParentId = group.Id
		table.insert(group.Children, track)
	end
	table.insert(self.Project.Tracks, group)
	FireChanged()
	Notify("Grouped " .. tostring(#selectedTracks) .. " tracks", "ok")
end

function TimelineEngine:Ungroup()
	self:PushUndo("Ungroup")
	local groups = {}
	for _, t in ipairs(self.Project.Tracks) do
		if t.Kind == "Group" then
			table.insert(groups, t)
		end
	end
	local count = 0
	for _, group in ipairs(groups) do
		for _, child in ipairs(group.Children) do
			child.ParentId = nil
		end
		for i = #self.Project.Tracks, 1, -1 do
			if self.Project.Tracks[i] == group then
				table.remove(self.Project.Tracks, i)
			end
		end
		count += 1
	end
	FireChanged()
	Notify(("Ungrouped %d groups"):format(count), "ok")
end

-- =====================================================================
-- Cleanup
-- =====================================================================
function TimelineEngine:Cleanup()
	self:Stop()
end

return TimelineEngine
