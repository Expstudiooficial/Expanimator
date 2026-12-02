--!strict
-- ExpAnimator Studio — PoseLibrary: starter poses, custom pose save/load/apply with blending
local RigController = require(script.Parent.RigController)

local HttpService = game:GetService("HttpService")
local ServerStorage = game:GetService("ServerStorage")

local PoseLibrary = {}
local Ctx = nil
local TimelineEngine = nil

local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

function PoseLibrary:Init(pluginRef, ctx, deps)
	Ctx = ctx
	TimelineEngine = deps and deps.TimelineEngine or nil
end

-- =====================================================================
-- Starter poses
-- =====================================================================
local R6_TPOSE = {
	["Left Arm"] = CFrame.Angles(0, 0, math.rad(90)),
	["Right Arm"] = CFrame.Angles(0, 0, math.rad(-90)),
}
local R6_WAVE = {
	["Right Arm"] = CFrame.Angles(0, 0, math.rad(-160)),
}
local R6_RUN = {
	["Left Arm"] = CFrame.Angles(math.rad(70), 0, math.rad(5)),
	["Right Arm"] = CFrame.Angles(math.rad(-70), 0, math.rad(-5)),
	["Left Leg"] = CFrame.Angles(math.rad(-45), 0, 0),
	["Right Leg"] = CFrame.Angles(math.rad(45), 0, 0),
	["Torso"] = CFrame.Angles(math.rad(5), 0, 0),
}
local R6_SIT = {
	["Left Leg"] = CFrame.Angles(math.rad(-90), 0, 0),
	["Right Leg"] = CFrame.Angles(math.rad(-90), 0, 0),
	["Left Arm"] = CFrame.Angles(math.rad(-35), 0, math.rad(20)),
	["Right Arm"] = CFrame.Angles(math.rad(-35), 0, math.rad(-20)),
}
local R6_POINT = {
	["Right Arm"] = CFrame.Angles(math.rad(-90), 0, math.rad(-10)),
	["Torso"] = CFrame.Angles(0, math.rad(-20), 0),
}

local R15_TPOSE = {
	["LeftUpperArm"] = CFrame.Angles(0, 0, math.rad(70)),
	["RightUpperArm"] = CFrame.Angles(0, 0, math.rad(-70)),
}
local R15_WAVE = {
	["RightUpperArm"] = CFrame.Angles(0, 0, math.rad(-140)),
	["RightLowerArm"] = CFrame.Angles(0, 0, math.rad(-30)),
}
local R15_RUN = {
	["LeftUpperArm"] = CFrame.Angles(math.rad(70), 0, math.rad(5)),
	["RightUpperArm"] = CFrame.Angles(math.rad(-70), 0, math.rad(-5)),
	["LeftUpperLeg"] = CFrame.Angles(math.rad(-45), 0, 0),
	["RightUpperLeg"] = CFrame.Angles(math.rad(45), 0, 0),
	["LeftLowerLeg"] = CFrame.Angles(math.rad(45), 0, 0),
	["RightLowerLeg"] = CFrame.Angles(math.rad(-45), 0, 0),
	["UpperTorso"] = CFrame.Angles(math.rad(5), 0, 0),
}
local R15_SIT = {
	["LeftUpperLeg"] = CFrame.Angles(math.rad(-90), 0, 0),
	["RightUpperLeg"] = CFrame.Angles(math.rad(-90), 0, 0),
	["LeftLowerLeg"] = CFrame.Angles(math.rad(-90), 0, 0),
	["RightLowerLeg"] = CFrame.Angles(math.rad(-90), 0, 0),
	["LeftUpperArm"] = CFrame.Angles(math.rad(-35), 0, math.rad(20)),
	["RightUpperArm"] = CFrame.Angles(math.rad(-35), 0, math.rad(-20)),
}

function PoseLibrary.GetStarterPoses()
	return {
		{ Name = "T-Pose (R6)", RigType = "R6", Pose = R6_TPOSE },
		{ Name = "Wave (R6)", RigType = "R6", Pose = R6_WAVE },
		{ Name = "Run Mid-Stride (R6)", RigType = "R6", Pose = R6_RUN },
		{ Name = "Sit (R6)", RigType = "R6", Pose = R6_SIT },
		{ Name = "Point (R6)", RigType = "R6", Pose = R6_POINT },
		{ Name = "T-Pose (R15)", RigType = "R15", Pose = R15_TPOSE },
		{ Name = "Wave (R15)", RigType = "R15", Pose = R15_WAVE },
		{ Name = "Run (R15)", RigType = "R15", Pose = R15_RUN },
		{ Name = "Sit (R15)", RigType = "R15", Pose = R15_SIT },
	}
end

-- =====================================================================
-- Custom poses (ServerStorage.ExpAnimatorPoses)
-- =====================================================================
local function SerializePoseMap(poseMap)
	local out = {}
	for name, cf in pairs(poseMap) do
		local x, y, z, m11, m12, m13, m21, m22, m23, m31, m32, m33 = cf:GetComponents()
		out[name] = { p = { x, y, z }, r = { m11, m12, m13, m21, m22, m23, m31, m32, m33 } }
	end
	return out
end

local function DeserializePoseMap(data)
	local poseMap = {}
	for name, cf in pairs(data) do
		poseMap[name] = CFrame.new(cf.p[1], cf.p[2], cf.p[3], cf.r[1], cf.r[2], cf.r[3], cf.r[4], cf.r[5], cf.r[6], cf.r[7], cf.r[8], cf.r[9])
	end
	return poseMap
end

local function GetPosesRoot()
	local root = ServerStorage:FindFirstChild("ExpAnimatorPoses")
	if not root then
		root = Instance.new("Folder")
		root.Name = "ExpAnimatorPoses"
		root.Parent = ServerStorage
	end
	return root
end

function PoseLibrary:SaveCustomPose(name, rigData)
	if not (name and name ~= "" and rigData and rigData.Joints) then
		Notify("Enter a name and select a rig", "warn")
		return false
	end
	local poseMap = {}
	for jointName, entry in pairs(rigData.Joints) do
		if entry.Motor and entry.Motor.Parent then
			local ok, t = pcall(function()
				return entry.Rest0:Inverse() * entry.Motor.C0
			end)
			if ok then
				poseMap[jointName] = t
			end
		end
	end
	if next(poseMap) == nil then
		Notify("No joint data to save", "warn")
		return false
	end
	local root = GetPosesRoot()
	local existing = root:FindFirstChild(name)
	if existing then
		existing:Destroy()
	end
	local ms = Instance.new("ModuleScript")
	ms.Name = name
	ms.Source = "return '" .. HttpService:JSONEncode(SerializePoseMap(poseMap)):gsub("'", "\\'") .. "'"
	ms.Parent = root
	Notify("Saved pose: " .. name, "ok")
	return true
end

function PoseLibrary:ListPoses()
	local root = GetPosesRoot()
	local out = {}
	for _, starter in ipairs(PoseLibrary.GetStarterPoses()) do
		table.insert(out, { Name = starter.Name, IsCustom = false })
	end
	for _, child in ipairs(root:GetChildren()) do
		if child:IsA("ModuleScript") then
			table.insert(out, { Name = child.Name, IsCustom = true })
		end
	end
	return out
end

function PoseLibrary:LoadPose(name)
	for _, starter in ipairs(PoseLibrary.GetStarterPoses()) do
		if starter.Name == name then
			return starter.Pose
		end
	end
	local root = GetPosesRoot()
	local ms = root:FindFirstChild(name)
	if not ms or not ms:IsA("ModuleScript") then
		return nil
	end
	local ok, data = pcall(function()
		return require(ms)
	end)
	if not ok or type(data) ~= "string" then
		return nil
	end
	local ok2, decoded = pcall(function()
		return HttpService:JSONDecode(data)
	end)
	if not ok2 or type(decoded) ~= "table" then
		return nil
	end
	local ok3, poseMap = pcall(function()
		return DeserializePoseMap(decoded)
	end)
	return ok3 and poseMap or nil
end

function PoseLibrary:DeletePose(name)
	local root = GetPosesRoot()
	local ms = root:FindFirstChild(name)
	if ms then
		ms:Destroy()
		Notify("Deleted pose: " .. name, "ok")
		return true
	end
	return false
end

function PoseLibrary:ApplyPose(poseMap, opts)
	if not poseMap then
		return false
	end
	opts = opts or {}
	local blend = opts.Blend == nil and 1 or opts.Blend
	local mirror = opts.Mirror == true
	local onlyLimbs = opts.OnlyLimbs
	-- find the currently active rig track
	local rig = nil
	if TimelineEngine then
		for _, track in ipairs(TimelineEngine:GetTracks()) do
			if track.Kind == "Rig" and track.Target and track.Target.Parent then
				rig = TimelineEngine:EnsureRig(track.Target)
				break
			end
		end
	end
	if not rig then
		Notify("No rig track found", "warn")
		return false
	end
	local final = {}
	for _, jointName in pairs(poseMap) do
		local targetCF = poseMap[jointName]
		local applied = targetCF
		local applyName = jointName
		if mirror then
			local mirroredName = rig.Mirror[jointName]
			if mirroredName then
				applied = RigController.MirrorCFrame(targetCF)
				applyName = mirroredName
			end
		end
		if not onlyLimbs or table.find(onlyLimbs, applyName) then
			local entry = rig.Joints[applyName]
			if entry and entry.Motor then
				local current = entry.Rest0:Inverse() * entry.Motor.C0
				final[applyName] = current:Lerp(applied, blend)
			end
		end
	end
	RigController.ApplyPose(rig, final, true)
	Notify("Pose applied" .. (blend < 1 and (" (blend " .. tostring(math.floor(blend * 100)) .. "%)") or ""), "ok")
	return true
end

function PoseLibrary:Cleanup()
	-- nothing persistent
end

return PoseLibrary