--!strict
-- ExpAnimator Studio — Exporter: KeyframeSequence, CurveAnimation, Cutscene Package
local Constants = require(script.Parent.Constants)
local Interpolation = require(script.Parent.Interpolation)
local CutscenePlayerTemplate = require(script.Parent.CutscenePlayerTemplate)
local RigController = require(script.Parent.RigController)

local HttpService = game:GetService("HttpService")
local ChangeHistoryService = game:GetService("ChangeHistoryService")

local Exporter = {}
local clamp = math.clamp

function Exporter:Init(pluginRef, ctx, deps)
	-- Exporter is stateless: every export receives the project explicitly.
	-- Init exists for the uniform injection contract.
	Exporter._ctx = ctx
	Exporter._deps = deps
end

-- =====================================================================
-- ChangeHistory wrapper (non-destructive)
-- =====================================================================
function Exporter._BeginRecording(name: string): (string?, boolean)
	local ok, id = pcall(function()
		return ChangeHistoryService:TryBeginRecording(name, "ExpAnimator: " .. name)
	end)
	if ok and id then
		return id, true
	end
	return nil, false
end

function Exporter._Finish(id: string?, commit: boolean)
	if id then
		pcall(function()
			ChangeHistoryService:FinishRecording(id, commit and Enum.FinishRecordingOperation.Commit or Enum.FinishRecordingOperation.Cancel)
		end)
	else
		pcall(function()
			ChangeHistoryService:SetWaypoint(commit and "ExpAnimator change" or "ExpAnimator cancel")
		end)
	end
end

-- =====================================================================
-- Easing maps (Pose semantics are INVERTED vs TweenService)
-- =====================================================================
local POSE_STYLE_MAP = {
	Linear = Enum.PoseEasingStyle.Linear,
	Constant = Enum.PoseEasingStyle.Constant,
	Elastic = Enum.PoseEasingStyle.Elastic,
	Bounce = Enum.PoseEasingStyle.Bounce,
}

local function MapPoseDirection(dir: string): Enum.PoseEasingDirection
	if dir == "In" then
		return Enum.PoseEasingDirection.Out
	elseif dir == "Out" then
		return Enum.PoseEasingDirection.In
	else
		return Enum.PoseEasingDirection.InOut
	end
end

local function MapFloatInterp(easing: string): Enum.KeyInterpolationMode
	if easing == "Constant" then
		return Enum.KeyInterpolationMode.Constant
	elseif easing == "Linear" then
		return Enum.KeyInterpolationMode.Linear
	else
		return Enum.KeyInterpolationMode.Cubic
	end
end

-- Numeric tangent per second for a bezier/eased segment (numeric approximation)
local function SegmentSlope(kfA, kfB, frameTime: number): number
	local span = math.max(kfB.Frame - kfA.Frame, 1e-6)
	local h = 0.25
	local v1 = Interpolation.Evaluate(kfA, kfB, math.max(kfA.Frame, frameTime - h))
	local v2 = Interpolation.Evaluate(kfA, kfB, math.min(kfB.Frame, frameTime + h))
	if typeof(v1) ~= "number" or typeof(v2) ~= "number" then
		return 0
	end
	local dt = (math.min(kfB.Frame, frameTime + h) - math.max(kfA.Frame, frameTime - h)) / span
	if dt <= 0 then
		return 0
	end
	return (v2 - v1) / dt
end

-- =====================================================================
-- KeyframeSequence export
-- =====================================================================
local function GetAnimSaves(rig: Instance): Folder
	local saves = rig:FindFirstChild("AnimSaves")
	if not saves then
		saves = Instance.new("Folder")
		saves.Name = "AnimSaves"
		saves.Parent = rig
	end
	return saves :: Folder
end

-- Roblox animations address joints by the PART hierarchy
-- (HumanoidRootPart > LowerTorso > UpperTorso > RightUpperArm …), NOT by
-- Motor6D names. Returns the part-name chain from the root down to the part
-- the joint moves, e.g. { "HumanoidRootPart", "LowerTorso", "UpperTorso", "RightUpperArm" }.
local function PartPath(rigInfo, jointName: string): {string}?
	local joint = rigInfo and rigInfo.Joints[jointName]
	if not (joint and joint.Motor and joint.Motor.Part0 and joint.Motor.Part1) then
		return nil
	end
	local parentOf = {}
	for _, j in pairs(rigInfo.Joints) do
		if j.Motor and j.Motor.Part0 and j.Motor.Part1 then
			parentOf[j.Motor.Part1] = j.Motor.Part0
		end
	end
	local chain = {}
	local part = joint.Motor.Part1
	local guard = 0
	while part and guard < 64 do
		table.insert(chain, 1, part.Name)
		part = parentOf[part]
		guard += 1
	end
	return chain
end

-- Roblox's own easings cannot express the Auto Smooth spline, so segments
-- that use it are baked: one Linear key per frame (per 2 frames above 30fps)
-- sampled from the exact same spline the editor plays. Non-Auto segments are
-- exported untouched.
local function DensifyKeys(keys, fps: number, cyclic: boolean?)
	local n = #keys
	if n == 0 then
		return keys
	end
	local hasAuto = false
	for i = 1, n - 1 do
		if keys[i].Easing == "Auto" then
			hasAuto = true
			break
		end
	end
	if not hasAuto then
		return keys
	end
	local step = math.max(1, math.floor(fps / 30 + 0.5))
	local out = {}
	for i = 1, n do
		local a = keys[i]
		local copy = table.clone(a)
		if a.Easing == "Auto" then
			copy.Easing = "Linear"
		end
		table.insert(out, copy)
		local b = keys[i + 1]
		if b and a.Easing == "Auto" then
			local f = a.Frame + step
			while f < b.Frame - 1e-3 do
				table.insert(out, {
					Id = tostring(a.Id) .. "_b" .. tostring(f),
					Frame = f,
					Value = Interpolation.SampleKeys(keys, f, cyclic),
					Easing = "Linear",
					Direction = "InOut",
				})
				f += step
			end
		end
	end
	return out
end
Exporter.DensifyKeys = DensifyKeys

-- Resample a segment into stepped linear keys when the easing is not directly mappable
local function BuildPoses(kfA, kfB, jointName: string, fps: number): {Pose}
	local poses = {}
	local direct = POSE_STYLE_MAP[kfA.Easing]
	local span = kfB.Frame - kfA.Frame
	local needsBake = false
	if not direct or kfA.Easing == "Bezier" then
		needsBake = true
	elseif kfA.Bezier then
		needsBake = true
	end
	if not needsBake or span < 1.5 then
		local pose = Instance.new("Pose")
		pose.Name = jointName
		pose.CFrame = kfA.Value
		pose.EasingStyle = direct or Enum.PoseEasingStyle.CubicV2
		pose.EasingDirection = MapPoseDirection(kfA.Direction or "InOut")
		pose.Weight = 1
		table.insert(poses, pose)
		return poses
	end
	-- bake: resample at target fps with Linear steps
	local stepFrames = math.max(1, 1 / math.max(fps, 1) * 1)
	local f = kfA.Frame
	while f < kfB.Frame do
		local value = Interpolation.Evaluate(kfA, kfB, f)
		local pose = Instance.new("Pose")
		pose.Name = jointName
		pose.CFrame = value
		pose.EasingStyle = Enum.PoseEasingStyle.Linear
		pose.EasingDirection = Enum.PoseEasingDirection.Out
		pose.Weight = 1
		table.insert(poses, pose)
		f = math.min(f + stepFrames, kfB.Frame)
	end
	return poses
end

function Exporter.ExportKeyframeSequence(project, rigTrackId)
	local track = nil
	for _, t in ipairs(project.Tracks) do
		if t.Id == rigTrackId then
			track = t
			break
		end
	end
	if not track or track.Kind ~= "Rig" or not track.Target then
		return nil, "No rig track with a target found"
	end
	local recId, usedRecording = Exporter._BeginRecording("ExportKeyframeSequence")
	local ok, result = pcall(function()
		local rig = track.Target
		local saves = GetAnimSaves(rig)
		local fps = project.FPS or 30
		local ks = Instance.new("KeyframeSequence")
		ks.Name = (project.Name or "Cutscene") .. "_" .. track.Name
		ks.Loop = project.LoopEnabled -- property name is Loop (NOT Looped)
		ks.Priority = project.Priority or Enum.AnimationPriority.Action
		-- gather all frames that have rig keys
		local framesByFrame = {}
		local allFrames = {}
		for channelName, channel in pairs(track.Channels) do
			if string.sub(channelName, 1, 5) ~= "Face/" then
				local cyclic = project.LoopEnabled and Interpolation.IsCycle(channel.Keys) or false
				for _, key in ipairs(DensifyKeys(channel.Keys, fps, cyclic)) do
					if not framesByFrame[key.Frame] then
						framesByFrame[key.Frame] = {}
						table.insert(allFrames, key.Frame)
					end
					table.insert(framesByFrame[key.Frame], { Channel = channelName, Key = key })
				end
			end
		end
		table.sort(allFrames, function(a, b)
			return a < b
		end)
		local rootPoseName = "HumanoidRootPart"
		local humanoid = rig:FindFirstChildOfClass("Humanoid")
		if humanoid then
			local hrp = rig:FindFirstChild("HumanoidRootPart")
			if hrp then
				rootPoseName = "HumanoidRootPart"
			end
		end
		local rigInfo = RigController.DiscoverRig(rig)
		local skipped = {}
		for _, frame in ipairs(allFrames) do
			local keyframe = Instance.new("Keyframe")
			keyframe.Time = frame / fps
			-- path "A/B/C" -> Pose, created on demand; ancestors get Weight 0
			-- so they don't override joints that are not keyed on this frame
			local posesByPath = {}
			local function ensurePose(chain, depth)
				local path = table.concat(chain, "/", 1, depth)
				local existing = posesByPath[path]
				if existing then
					return existing
				end
				local pose = Instance.new("Pose")
				pose.Name = chain[depth]
				pose.CFrame = CFrame.identity
				pose.EasingStyle = Enum.PoseEasingStyle.Linear
				pose.Weight = 0
				pose.Parent = depth == 1 and keyframe or ensurePose(chain, depth - 1)
				posesByPath[path] = pose
				return pose
			end
			for _, entry in ipairs(framesByFrame[frame]) do
				local chain = PartPath(rigInfo, entry.Channel)
				if chain and typeof(entry.Key.Value) == "CFrame" then
					local built = BuildPoses(entry.Key, entry.Key, entry.Channel, fps)[1]
					local pose = ensurePose(chain, #chain)
					pose.CFrame = entry.Key.Value
					pose.EasingStyle = built.EasingStyle
					pose.EasingDirection = built.EasingDirection
					pose.Weight = 1
					built:Destroy()
				else
					skipped[entry.Channel] = true
				end
				-- next-key pose: add the following key's value as its own Keyframe later
				-- markers on rig keys
				local marker = entry.Key.Data
				if marker and marker.Name then
					local km = Instance.new("KeyframeMarker")
					km.Name = tostring(marker.Name)
					km.Value = tonumber(marker.Value) or 0
					keyframe:AddMarker(km)
				end
			end
			keyframe.Parent = ks
		end
		-- FaceControls folder under the Head pose of the first keyframe
		local faceFolderChannels = {}
		for channelName, channel in pairs(track.Channels) do
			if string.sub(channelName, 1, 5) == "Face/" then
				table.insert(faceFolderChannels, { Channel = channelName, Keys = channel.Keys })
			end
		end
		if #faceFolderChannels > 0 then
			local headKeyframe = nil
			for _, kf in ipairs(ks:GetChildren()) do
				if kf:IsA("Keyframe") then
					if not headKeyframe or kf.Time < headKeyframe.Time then
						headKeyframe = kf
					end
				end
			end
			if headKeyframe then
				local headPose = headKeyframe:FindFirstChild("Head")
				local target = headPose or headKeyframe:FindFirstChildOfClass("Pose")
				if target then
					local fcFolder = Instance.new("Folder")
					fcFolder.Name = "FaceControls"
					fcFolder.Parent = target
					for _, faceChannel in ipairs(faceFolderChannels) do
						for _, key in ipairs(faceChannel.Keys) do
							local np = Instance.new("NumberPose")
							np.Name = string.sub(faceChannel.Channel, 6)
							np.Value = clamp(tonumber(key.Value) or 0, 0, 1)
							np.EasingStyle = Enum.PoseEasingStyle.Linear
							np.EasingDirection = Enum.PoseEasingDirection.Out
							np.Weight = 1
							np.Parent = fcFolder
						end
					end
				end
			end
		end
		-- marker-only frames (Marker track)
		ks.Parent = saves
		return ks
	end)
	Exporter._Finish(recId, ok)
	if ok then
		return result, nil
	end
	return nil, tostring(result)
end

-- =====================================================================
-- CurveAnimation export
-- =====================================================================
local function EnsureFloatCurve(parent: Instance, name: string): FloatCurve
	local fc = parent:FindFirstChild(name)
	if not fc or not fc:IsA("FloatCurve") then
		fc = Instance.new("FloatCurve")
		fc.Name = name
		fc.Parent = parent
	end
	return fc :: FloatCurve
end

function Exporter.ExportCurveAnimation(project, rigTrackId)
	local track = nil
	for _, t in ipairs(project.Tracks) do
		if t.Id == rigTrackId then
			track = t
			break
		end
	end
	if not track or track.Kind ~= "Rig" or not track.Target then
		return nil, "No rig track with a target found"
	end
	local recId, usedRecording = Exporter._BeginRecording("ExportCurveAnimation")
	local ok, result = pcall(function()
		local rig = track.Target
		local saves = GetAnimSaves(rig)
		local fps = project.FPS or 30
		local ca = Instance.new("CurveAnimation")
		ca.Name = (project.Name or "Cutscene") .. "_" .. track.Name .. "_Curves"
		ca.Loop = project.LoopEnabled
		ca.Priority = project.Priority or Enum.AnimationPriority.Action
		local curveRig = RigController.DiscoverRig(rig)
		for channelName, channel in pairs(track.Channels) do
			if string.sub(channelName, 1, 5) == "Face/" then
				local fcFolder = ca:FindFirstChild("FaceControls")
				if not fcFolder then
					fcFolder = Instance.new("Folder")
					fcFolder.Name = "FaceControls"
					fcFolder.Parent = ca
				end
				local fc = EnsureFloatCurve(fcFolder :: Instance, string.sub(channelName, 6))
				local keys = {}
				for _, key in ipairs(channel.Keys) do
					local fk = FloatCurveKey.new(key.Frame / fps, clamp(tonumber(key.Value) or 0, 0, 1), MapFloatInterp(key.Easing))
					table.insert(keys, fk)
				end
				pcall(function()
					fc:SetKeys(keys)
				end)
			elseif PartPath(curveRig, channelName) and #channel.Keys > 0 then
				-- nested folders by part name: HumanoidRootPart/LowerTorso/…
				local jointFolder: Instance = ca
				for _, partName in ipairs(PartPath(curveRig, channelName) :: {string}) do
					local nextFolder = jointFolder:FindFirstChild(partName)
					if not nextFolder then
						nextFolder = Instance.new("Folder")
						nextFolder.Name = partName
						nextFolder.Parent = jointFolder
					end
					jointFolder = nextFolder :: Instance
				end
				local vecCurve = Instance.new("Vector3Curve")
				vecCurve.Name = "Position"
				vecCurve.Parent = jointFolder
				local rotCurve = Instance.new("EulerRotationCurve")
				rotCurve.Name = "Rotation"
				rotCurve.RotationOrder = Enum.RotationOrder.XYZ
				rotCurve.Parent = jointFolder
				local posCurves = {
					X = EnsureFloatCurve(vecCurve, "X"),
					Y = EnsureFloatCurve(vecCurve, "Y"),
					Z = EnsureFloatCurve(vecCurve, "Z"),
				}
				local rotCurves = {
					X = EnsureFloatCurve(rotCurve, "X"),
					Y = EnsureFloatCurve(rotCurve, "Y"),
					Z = EnsureFloatCurve(rotCurve, "Z"),
				}
				local posKeys = { X = {}, Y = {}, Z = {} }
				local rotKeys = { X = {}, Y = {}, Z = {} }
				local keys = DensifyKeys(channel.Keys, fps, project.LoopEnabled and Interpolation.IsCycle(channel.Keys) or false)
				for i, key in ipairs(keys) do
					local cf = key.Value
					if typeof(cf) ~= "CFrame" then
						continue
					end
					local timeSec = key.Frame / fps
					local rx, ry, rz
					pcall(function()
						rx, ry, rz = cf:ToEulerAnglesXYZ()
					end)
					if not rx then
						rx, ry, rz = cf:ToOrientation()
					end
					local pos = cf.Position
					local interp = MapFloatInterp(key.Easing)
					local isCubic = interp == Enum.KeyInterpolationMode.Cubic
					local slope = 0
					local nxt = keys[i + 1]
					if isCubic and nxt then
						slope = SegmentSlope(key, nxt, key.Frame + 0.5) / math.max(fps, 1)
					end
					local function add(map, comp, value, tang)
						local fk = FloatCurveKey.new(timeSec, value, interp)
						if isCubic then
							pcall(function()
								fk.RightTangent = tang
							end)
							pcall(function()
								fk.LeftTangent = tang
							end)
						end
						table.insert(map, fk)
					end
					add(posKeys.X, "X", pos.X, slope)
					add(posKeys.Y, "Y", pos.Y, slope)
					add(posKeys.Z, "Z", pos.Z, slope)
					add(rotKeys.X, "X", rx, 0) -- EulerRotationCurve stores radians
					add(rotKeys.Y, "Y", ry, 0)
					add(rotKeys.Z, "Z", rz, 0)
				end
				for _, axis in ipairs({ "X", "Y", "Z" }) do
					pcall(function()
						posCurves[axis]:SetKeys(posKeys[axis])
					end)
					pcall(function()
						rotCurves[axis]:SetKeys(rotKeys[axis])
					end)
				end
			end
		end
		-- MarkerCurve
		for _, t in ipairs(project.Tracks) do
			if t.Kind == "Marker" and t.Channels.Events then
				local mc = Instance.new("MarkerCurve")
				mc.Name = "Markers"
				mc.Parent = ca
				for _, key in ipairs(t.Channels.Events.Keys) do
					local markerText = (key.Data and (key.Data.Name or key.Data.Event)) or "Marker"
					markerText = string.sub(tostring(markerText):gsub("[^%w%p%s]", ""), 1, 64)
					pcall(function()
						mc:InsertMarkerAtTime(key.Frame / fps, markerText)
					end)
				end
				break
			end
		end
		ca.Parent = saves
		return ca
	end)
	Exporter._Finish(recId, ok)
	if ok then
		return result, nil
	end
	return nil, tostring(result)
end

-- =====================================================================
-- Cutscene runtime package
-- =====================================================================
local function QuoteSource(str: string): string
	if not string.find(str, "]==]", 1, true) and not string.find(str, "\n]==]", 1, true) then
		return "[==[" .. str .. "]==]"
	end
	-- escaped quote form
	local escaped = str:gsub("\\", "\\\\"):gsub("'", "\\'"):gsub("\n", "\\n"):gsub("\r", "")
	return "'" .. escaped .. "'"
end

function Exporter.ExportCutscenePackage(project)
	local ProjectManager = require(script.Parent.ProjectManager)
	local recId, usedRecording = Exporter._BeginRecording("ExportCutscenePackage")
	local ok, result = pcall(function()
		local old = game:GetService("ReplicatedStorage"):FindFirstChild("ExpCutscenes")
		if old then
			old:Destroy()
		end
		local folder = Instance.new("Folder")
		folder.Name = "ExpCutscenes"
		-- bake Auto Smooth segments so the runtime player (which only knows the
		-- classic easings) plays exactly what the editor shows
		local saved = {}
		for _, track in ipairs(project.Tracks) do
			for _, channel in pairs(track.Channels) do
				local cyclic = project.LoopEnabled and Interpolation.IsCycle(channel.Keys) or false
				local dense = DensifyKeys(channel.Keys, project.FPS or 30, cyclic)
				if dense ~= channel.Keys then
					table.insert(saved, { channel, channel.Keys })
					channel.Keys = dense
				end
			end
		end
		local okJson, json = pcall(ProjectManager.SerializeProject, project)
		for _, pair in ipairs(saved) do
			pair[1].Keys = pair[2]
		end
		if not okJson then
			error(json)
		end
		local scene = Instance.new("ModuleScript")
		scene.Name = "SceneData"
		scene.Source = "return " .. QuoteSource(json)
		scene.Parent = folder
		local player = Instance.new("ModuleScript")
		player.Name = "ExpCutscenePlayer"
		player.Source = CutscenePlayerTemplate.GetSource()
		player.Parent = folder
		folder.Parent = game:GetService("ReplicatedStorage")
		return folder
	end)
	Exporter._Finish(recId, ok)
	if ok then
		return result, nil
	end
	return nil, tostring(result)
end

return Exporter

