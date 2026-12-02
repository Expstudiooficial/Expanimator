--!strict
-- ExpAnimator Studio — CharacterInserter: spawn R6/R15/Block rigs, fetch avatars by user id/name
local RigController = require(script.Parent.RigController)

local ChangeHistoryService = game:GetService("ChangeHistoryService")
local Players = game:GetService("Players")

local CharacterInserter = {}
local Ctx = nil

local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

function CharacterInserter:Init(pluginRef, ctx, deps)
	Ctx = ctx
end

local function GetSpawnPosition(position)
	if position then
		return position
	end
	local cam = workspace.CurrentCamera
	local focus = cam and cam.Focus.Position or Vector3.new(0, 5, 0)
	local ahead = focus + (cam and cam.CFrame.LookVector or Vector3.new(0, 0, -1)) * 8
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = {}
	local origin = ahead + Vector3.new(0, 50, 0)
	local result = workspace:Raycast(origin, Vector3.new(0, -200, 0), params)
	if result then
		return result.Position + Vector3.new(0, 3, 0)
	end
	return ahead + Vector3.new(0, 3, 0)
end

local LIMBS = {
	R6 = {
		{ Name = "Head", Size = Vector3.new(2, 1, 1), Offset = Vector3.new(0, 3.5, 0) },
		{ Name = "Torso", Size = Vector3.new(2, 2, 1), Offset = Vector3.new(0, 2, 0) },
		{ Name = "Left Arm", Size = Vector3.new(1, 2, 1), Offset = Vector3.new(-1.5, 2, 0) },
		{ Name = "Right Arm", Size = Vector3.new(1, 2, 1), Offset = Vector3.new(1.5, 2, 0) },
		{ Name = "Left Leg", Size = Vector3.new(1, 2, 1), Offset = Vector3.new(-0.5, 0, 0) },
		{ Name = "Right Leg", Size = Vector3.new(1, 2, 1), Offset = Vector3.new(0.5, 0, 0) },
		{ Name = "HumanoidRootPart", Size = Vector3.new(2, 2, 1), Offset = Vector3.new(0, 2, 0), Invisible = true },
	},
	R15 = {
		{ Name = "Head", Size = Vector3.new(2, 1, 1), Offset = Vector3.new(0, 3.5, 0) },
		{ Name = "UpperTorso", Size = Vector3.new(2, 1.6, 1), Offset = Vector3.new(0, 2.4, 0) },
		{ Name = "LowerTorso", Size = Vector3.new(2, 0.4, 1), Offset = Vector3.new(0, 1.4, 0) },
		{ Name = "LeftUpperArm", Size = Vector3.new(1, 1.2, 1), Offset = Vector3.new(-1.6, 2.4, 0) },
		{ Name = "LeftLowerArm", Size = Vector3.new(1, 1.2, 1), Offset = Vector3.new(-1.6, 1.2, 0) },
		{ Name = "LeftHand", Size = Vector3.new(1, 0.6, 1), Offset = Vector3.new(-1.6, 0.3, 0) },
		{ Name = "RightUpperArm", Size = Vector3.new(1, 1.2, 1), Offset = Vector3.new(1.6, 2.4, 0) },
		{ Name = "RightLowerArm", Size = Vector3.new(1, 1.2, 1), Offset = Vector3.new(1.6, 1.2, 0) },
		{ Name = "RightHand", Size = Vector3.new(1, 0.6, 1), Offset = Vector3.new(1.6, 0.3, 0) },
		{ Name = "LeftUpperLeg", Size = Vector3.new(1, 1.2, 1), Offset = Vector3.new(-0.4, 0.8, 0) },
		{ Name = "LeftLowerLeg", Size = Vector3.new(1, 1.2, 1), Offset = Vector3.new(-0.4, -0.4, 0) },
		{ Name = "LeftFoot", Size = Vector3.new(1, 0.6, 1), Offset = Vector3.new(-0.4, -1.3, 0) },
		{ Name = "RightUpperLeg", Size = Vector3.new(1, 1.2, 1), Offset = Vector3.new(0.4, 0.8, 0) },
		{ Name = "RightLowerLeg", Size = Vector3.new(1, 1.2, 1), Offset = Vector3.new(0.4, -0.4, 0) },
		{ Name = "RightFoot", Size = Vector3.new(1, 0.6, 1), Offset = Vector3.new(0.4, -1.3, 0) },
		{ Name = "HumanoidRootPart", Size = Vector3.new(2, 2, 1), Offset = Vector3.new(0, 1.8, 0), Invisible = true },
	},
}

-- Joint wiring: {Name, ParentLimb, ChildLimb}
local JOINTS = {
	R6 = {
		{ Name = "Neck", ParentLimb = "Torso", ChildLimb = "Head", C0 = Vector3.new(0, 1, 0) },
		{ Name = "Left Shoulder", ParentLimb = "Torso", ChildLimb = "Left Arm", C0 = Vector3.new(-1, 0.5, 0) },
		{ Name = "Right Shoulder", ParentLimb = "Torso", ChildLimb = "Right Arm", C0 = Vector3.new(1, 0.5, 0) },
		{ Name = "RootJoint", ParentLimb = "HumanoidRootPart", ChildLimb = "Torso", C0 = Vector3.new(0, 0, 0) },
		{ Name = "Left Hip", ParentLimb = "Torso", ChildLimb = "Left Leg", C0 = Vector3.new(-0.5, -1, 0) },
		{ Name = "Right Hip", ParentLimb = "Torso", ChildLimb = "Right Leg", C0 = Vector3.new(0.5, -1, 0) },
	},
	R15 = {
		{ Name = "Neck", ParentLimb = "UpperTorso", ChildLimb = "Head", C0 = Vector3.new(0, 0.9, 0) },
		{ Name = "RootJoint", ParentLimb = "HumanoidRootPart", ChildLimb = "LowerTorso", C0 = Vector3.new(0, 0, 0) },
		{ Name = "Waist", ParentLimb = "LowerTorso", ChildLimb = "UpperTorso", C0 = Vector3.new(0, 0.2, 0) },
		{ Name = "LeftShoulder", ParentLimb = "UpperTorso", ChildLimb = "LeftUpperArm", C0 = Vector3.new(-1.1, 0.4, 0) },
		{ Name = "LeftElbow", ParentLimb = "LeftUpperArm", ChildLimb = "LeftLowerArm", C0 = Vector3.new(0, -0.6, 0) },
		{ Name = "LeftWrist", ParentLimb = "LeftLowerArm", ChildLimb = "LeftHand", C0 = Vector3.new(0, -0.6, 0) },
		{ Name = "RightShoulder", ParentLimb = "UpperTorso", ChildLimb = "RightUpperArm", C0 = Vector3.new(1.1, 0.4, 0) },
		{ Name = "RightElbow", ParentLimb = "RightUpperArm", ChildLimb = "RightLowerArm", C0 = Vector3.new(0, -0.6, 0) },
		{ Name = "RightWrist", ParentLimb = "RightLowerArm", ChildLimb = "RightHand", C0 = Vector3.new(0, -0.6, 0) },
		{ Name = "LeftHip", ParentLimb = "LowerTorso", ChildLimb = "LeftUpperLeg", C0 = Vector3.new(-0.4, -0.2, 0) },
		{ Name = "LeftKnee", ParentLimb = "LeftUpperLeg", ChildLimb = "LeftLowerLeg", C0 = Vector3.new(0, -0.6, 0) },
		{ Name = "LeftAnkle", ParentLimb = "LeftLowerLeg", ChildLimb = "LeftFoot", C0 = Vector3.new(0, -0.6, 0) },
		{ Name = "RightHip", ParentLimb = "LowerTorso", ChildLimb = "RightUpperLeg", C0 = Vector3.new(0.4, -0.2, 0) },
		{ Name = "RightKnee", ParentLimb = "RightUpperLeg", ChildLimb = "RightLowerLeg", C0 = Vector3.new(0, -0.6, 0) },
		{ Name = "RightAnkle", ParentLimb = "RightLowerLeg", ChildLimb = "RightFoot", C0 = Vector3.new(0, -0.6, 0) },
	},
}

local function BuildBlockRig(rigType, position)
	local model = Instance.new("Model")
	model.Name = "ExpRig_" .. rigType
	local limbDefs = LIMBS[rigType] or LIMBS.R6
	local parts = {}
	for _, def in ipairs(limbDefs) do
		local part = Instance.new("Part")
		part.Name = def.Name
		part.Size = def.Size
		part.Anchored = true
		part.CanCollide = def.Name ~= "HumanoidRootPart"
		if def.Invisible then
			part.Transparency = 1
		end
		part.CFrame = CFrame.new(position + def.Offset)
		part.Parent = model
		parts[def.Name] = part
	end
	model.PrimaryPart = parts.HumanoidRootPart
	local jointDefs = JOINTS[rigType] or JOINTS.R6
	for _, jd in ipairs(jointDefs) do
		local parentLimb = parts[jd.ParentLimb]
		local childLimb = parts[jd.ChildLimb]
		if parentLimb and childLimb then
			local motor = Instance.new("Motor6D")
			motor.Name = jd.Name
			motor.Part0 = parentLimb
			motor.Part1 = childLimb
			motor.C0 = parentLimb.CFrame:ToObjectSpace(CFrame.new(parentLimb.Position + jd.C0))
			motor.C1 = childLimb.CFrame:ToObjectSpace(CFrame.new(parentLimb.Position + jd.C0))
			motor.Parent = parentLimb
		end
	end
	local humanoid = Instance.new("Humanoid")
	humanoid.RigType = rigType == "R15" and Enum.HumanoidRigType.R15 or Enum.HumanoidRigType.R6
	humanoid.HipHeight = 0
	humanoid.Parent = model
	model:PivotTo(CFrame.new(position))
	return model
end

function CharacterInserter:SpawnRig(rigType, position)
	local recId = nil
	pcall(function()
		recId = ChangeHistoryService:TryBeginRecording("SpawnRig", "ExpAnimator: Spawn Rig")
	end)
	local ok, model = pcall(function()
		local pos = GetSpawnPosition(position)
		local model = nil
		if rigType == "Block" then
			model = BuildBlockRig("R6", pos)
		else
			model = BuildBlockRig(rigType, pos)
		end
		model.Parent = workspace
		return model
	end)
	if recId then
		pcall(function()
			ChangeHistoryService:FinishRecording(recId, ok and Enum.FinishRecordingOperation.Commit or Enum.FinishRecordingOperation.Cancel)
		end)
	end
	if ok and model then
		Notify("Spawned " .. rigType .. " rig", "ok")
		return model
	end
	Notify("Spawn failed", "danger")
	return nil
end

function CharacterInserter:SpawnAvatar(query, rigType)
	if not query or query == "" then
		Notify("Enter a username or user id", "warn")
		return nil
	end
	Notify("Fetching avatar...", "ok")
	task.spawn(function()
		local recId = nil
		pcall(function()
			recId = ChangeHistoryService:TryBeginRecording("SpawnAvatar", "ExpAnimator: Spawn Avatar")
		end)
		local ok, model = pcall(function()
			local userId = tonumber(query)
			if not userId then
				userId = Players:GetUserIdFromNameAsync(query)
			end
			local desc = Players:GetHumanoidDescriptionFromUserIdAsync(userId)
			local rigEnum = rigType == "R6" and Enum.HumanoidRigType.R6 or Enum.HumanoidRigType.R15
			local model = Players:CreateHumanoidModelFromDescriptionAsync(desc, rigEnum)
			model.Name = query
			local pos = GetSpawnPosition(nil)
			model.Parent = workspace
			model:PivotTo(CFrame.new(pos))
			return model
		end)
		if recId then
			pcall(function()
				ChangeHistoryService:FinishRecording(recId, ok and Enum.FinishRecordingOperation.Commit or Enum.FinishRecordingOperation.Cancel)
			end)
		end
		if ok and model then
			Notify("Avatar loaded: " .. model.Name, "ok")
		else
			Notify("Avatar fetch failed (check username / internet)", "danger")
		end
	end)
	return nil
end

function CharacterInserter:Cleanup()
	-- nothing persistent
end

return CharacterInserter