--!strict
-- ExpAnimator Studio — RigController: R6/R15/Motor6D/Bone/FaceControls, Edit-Mode C0 driver, mirror, 2-bone IK
local RigController = {}
local Ctx = nil

local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

function RigController:Init(pluginRef, ctx)
	Ctx = ctx
end

local function TryMirrorName(name)
	local swapped = name:gsub("Left", "Right")
	if swapped == name then
		swapped = name:gsub("Right", "Left")
	end
	return swapped ~= name and swapped or nil
end

-- DiscoverRig: joint hierarchy, bones, FaceControls, mirror map, rest C0 snapshots
function RigController.DiscoverRig(model)
	if not model or not model:IsA("Model") then
		return nil
	end
	local rig = {
		Model = model,
		RigType = "Custom",
		Joints = {},
		Bones = {},
		FaceControls = nil,
		Order = {},
		Mirror = {},
		Humanoid = model:FindFirstChildOfClass("Humanoid"),
	}
	if rig.Humanoid then
		rig.RigType = if rig.Humanoid.RigType == Enum.HumanoidRigType.R15 then "R15" else "R6"
	end
	local hasBones = false
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("Motor6D") then
			-- The rest C0 is remembered on the joint itself (attribute) so a rig
			-- that was saved mid-pose, or re-discovered after Undo / reopening
			-- the place, still resets to its TRUE rest pose instead of drifting.
			local rest0 = d.C0
			local okAttr, stored = pcall(function()
				return d:GetAttribute("ExpAnimRestC0")
			end)
			if okAttr and typeof(stored) == "CFrame" then
				rest0 = stored
			else
				pcall(function()
					d:SetAttribute("ExpAnimRestC0", d.C0)
				end)
			end
			rig.Joints[d.Name] = {
				Name = d.Name,
				Motor = d,
				Part0 = d.Part0,
				Part1 = d.Part1,
				Rest0 = rest0,
				Rest1 = d.C1,
			}
		elseif d:IsA("Bone") then
			hasBones = true
			rig.Bones[d.Name] = { Name = d.Name, Bone = d }
		end
	end
	if hasBones then
		rig.RigType = "Skinned"
	end
	local fc = nil
	for _, d in ipairs(model:GetDescendants()) do
		if d.Name == "FaceControls" then
			fc = d
			break
		end
	end
	rig.FaceControls = fc
	-- mirror map (only when counterpart exists)
	for name, _ in pairs(rig.Joints) do
		local counterpart = TryMirrorName(name)
		if counterpart and rig.Joints[counterpart] then
			rig.Mirror[name] = counterpart
			rig.Mirror[counterpart] = name
		end
	end
	for name, _ in pairs(rig.Bones) do
		local counterpart = TryMirrorName(name)
		if counterpart and rig.Bones[counterpart] then
			rig.Mirror[name] = counterpart
			rig.Mirror[counterpart] = name
		end
	end
	-- topological order (Part0 chains first)
	local visited = {}
	local order = {}
	local function visit(name, depth)
		if visited[name] or depth > 32 then
			return
		end
		visited[name] = true
		local j = rig.Joints[name]
		if j and j.Part0 then
			for parentName, parentJoint in pairs(rig.Joints) do
				if parentJoint.Part1 == j.Part0 then
					visit(parentName, depth + 1)
				end
			end
		end
		table.insert(order, name)
	end
	for name in pairs(rig.Joints) do
		visit(name, 0)
	end
	rig.Order = order
	return rig
end

-- ApplyPose: poseMap[jointName] = CFrame animTransform
-- editMode=true -> Motor.C0 = Rest0 * t (visible in Studio Edit Mode), Bone.Transform = t
-- editMode=false -> Motor.Transform = t (live game runtime)
function RigController.ApplyPose(rig, poseMap, editMode)
	if not rig or not poseMap then
		return
	end
	for name, t in pairs(poseMap) do
		local joint = rig.Joints[name]
		if joint and joint.Motor and joint.Motor.Parent then
			if editMode then
				pcall(function()
					joint.Motor.C0 = joint.Rest0 * t
				end)
			else
				pcall(function()
					joint.Motor.Transform = t
				end)
			end
		end
		local boneEntry = rig.Bones[name]
		if boneEntry and boneEntry.Bone then
			pcall(function()
				boneEntry.Bone.Transform = t
			end)
		end
	end
end

-- ResetPose: restore exact rest pose
function RigController.ResetPose(rig)
	if not rig then
		return
	end
	for _, joint in pairs(rig.Joints) do
		if joint.Motor and joint.Motor.Parent then
			pcall(function()
				joint.Motor.C0 = joint.Rest0
				joint.Motor.Transform = CFrame.identity
			end)
		end
	end
	for _, entry in pairs(rig.Bones) do
		pcall(function()
			entry.Bone.Transform = CFrame.identity
		end)
	end
end

-- World pivot of a joint (Edit mode: uses current C0)
function RigController.GetJointWorldPivot(jointEntry)
	local motor = jointEntry.Motor
	if not (motor and motor.Part0) then
		return CFrame.new()
	end
	return motor.Part0.CFrame * motor.C0
end

-- ComputeJointTransformFromWorld: desired Part1 world CFrame -> animTransform
-- Relation: Part1.CFrame = Part0.CFrame * Rest0 * T * C1:Inverse()
function RigController.ComputeJointTransformFromWorld(jointEntry, desiredWorldCFrame)
	local motor = jointEntry.Motor
	if not (motor and motor.Part0 and motor.Part1) then
		return CFrame.identity
	end
	local frame0 = motor.Part0.CFrame * jointEntry.Rest0
	local ok, t = pcall(function()
		return frame0:Inverse() * desiredWorldCFrame * motor.C1
	end)
	if ok then
		return t
	end
	return CFrame.identity
end

-- ComputeJointTransformFromPivot: desired JOINT PIVOT world CFrame -> animTransform
-- The pivot is what GetJointWorldPivot returns (Part0.CFrame * C0, C0 = Rest0 * T),
-- so T = (Part0.CFrame * Rest0):Inverse() * pivot. This is what the viewport
-- gizmo uses; the old code mixed pivot and Part1 spaces, which made limbs jump.
function RigController.ComputeJointTransformFromPivot(jointEntry, desiredPivot)
	local motor = jointEntry.Motor
	if not (motor and motor.Part0) then
		return CFrame.identity
	end
	local ok, t = pcall(function()
		return (motor.Part0.CFrame * jointEntry.Rest0):Inverse() * desiredPivot
	end)
	if ok then
		return t
	end
	return CFrame.identity
end

-- Current animTransform of a joint (edit-mode C0 driver)
function RigController.GetJointTransform(jointEntry)
	local motor = jointEntry.Motor
	if not motor then
		return CFrame.identity
	end
	local ok, t = pcall(function()
		return jointEntry.Rest0:Inverse() * motor.C0
	end)
	return ok and t or CFrame.identity
end

-- Find the joint that drives a given part (its Part1), used when the user clicks
-- a limb in the viewport.
function RigController.FindJointForPart(rig, part)
	if not (rig and part) then
		return nil
	end
	for name, j in pairs(rig.Joints) do
		if j.Motor and j.Motor.Part1 == part then
			return name
		end
	end
	return nil
end

-- Resolve anything the user clicked (a limb, accessory handle, bone, joint…)
-- to the rig Model that owns it. Returns nil when it is not part of a rig.
function RigController.FindRigModel(inst)
	if not inst then
		return nil
	end
	-- 1) the nearest model with a Humanoid / AnimationController wins
	local node = inst
	while node and node ~= game and node ~= workspace do
		if node:IsA("Model") and (node:FindFirstChildOfClass("Humanoid") or node:FindFirstChildOfClass("AnimationController")) then
			return node
		end
		node = node.Parent
	end
	-- 2) otherwise the OUTERMOST model (below workspace) that contains joints
	--    (custom rigs: Motor6Ds in folders, skinned meshes with Bones, …)
	local found = nil
	node = inst
	while node and node ~= game and node ~= workspace do
		if node:IsA("Model") then
			local ok, has = pcall(function()
				for _, d in ipairs(node:GetDescendants()) do
					if d:IsA("Motor6D") or d:IsA("Bone") then
						return true
					end
				end
				return false
			end)
			if ok and has then
				found = node
			end
		end
		node = node.Parent
	end
	return found
end

-- Smart limb detection for anything clicked on a rig:
--   * a Motor6D or Bone selected in the Explorer -> that joint
--   * a limb -> the Motor6D that drives it
--   * an accessory / welded prop -> follow welds to the limb it's attached to
--   * a skinned MeshPart -> the bone nearest to where you clicked
function RigController.FindJointForInstance(rig, inst, hitPos)
	if not (rig and inst) then
		return nil
	end
	if inst:IsA("Motor6D") and rig.Joints[inst.Name] then
		return inst.Name
	end
	if inst:IsA("Bone") and rig.Bones[inst.Name] then
		return inst.Name
	end
	if not inst:IsA("BasePart") then
		return nil
	end
	-- skinned mesh: nearest bone to the click
	if hitPos and next(rig.Bones) ~= nil then
		local best, bestD = nil, math.huge
		for name, entry in pairs(rig.Bones) do
			local ok, cf = pcall(function()
				return entry.Bone.TransformedWorldCFrame
			end)
			if ok and cf then
				local d = (cf.Position - hitPos).Magnitude
				if d < bestD then
					best, bestD = name, d
				end
			end
		end
		if best and not RigController.FindJointForPart(rig, inst) then
			return best
		end
	end
	local direct = RigController.FindJointForPart(rig, inst)
	if direct then
		return direct
	end
	-- follow welds (accessory handles, props) up to 4 hops
	local seen = { [inst] = true }
	local frontier = { inst }
	for _ = 1, 4 do
		local nextFrontier = {}
		for _, part in ipairs(frontier) do
			local ok, joints = pcall(function()
				return part:GetJoints()
			end)
			if ok and joints then
				for _, j in ipairs(joints) do
					local other = nil
					pcall(function()
						other = (j.Part0 == part) and j.Part1 or j.Part0
					end)
					if other and not seen[other] and other:IsA("BasePart") then
						seen[other] = true
						local name = RigController.FindJointForPart(rig, other)
						if name then
							return name
						end
						table.insert(nextFrontier, other)
					end
				end
			end
		end
		frontier = nextFrontier
	end
	return nil
end

function RigController.GetBoneWorldCF(boneEntry)
	local bone = boneEntry.Bone
	local ok, cf = pcall(function()
		return bone.TransformedWorldCFrame
	end)
	if ok then
		return cf
	end
	pcall(function()
		return bone.WorldCFrame
	end)
	return CFrame.new()
end

-- MirrorCFrame: reflect across root X axis (YZ-plane)
function RigController.MirrorCFrame(cf)
	local p = cf.Position
	local rx, ry, rz
	local ok = pcall(function()
		rx, ry, rz = cf:ToEulerAnglesXYZ()
	end)
	if not ok or not rx then
		rx, ry, rz = 0, 0, 0
	end
	return CFrame.new(-p.X, p.Y, p.Z) * CFrame.fromEulerAnglesXYZ(rx, -ry, -rz)
end

-- Analytical 2-bone IK (cosine law). Returns world-space joint rotation CFrames or nil.
function RigController.SolveTwoBoneIK(upperOrigin, upperLen, lowerLen, targetPos, polePos)
	local delta = targetPos - upperOrigin
	local d = delta.Magnitude
	local minLen = math.abs(upperLen - lowerLen) + 1e-4
	local maxLen = upperLen + lowerLen - 1e-4
	d = math.clamp(d, minLen, math.max(maxLen, 1e-6))
	if d < 1e-6 then
		return nil
	end
	local dir = delta.Unit
	-- pole projected perpendicular to dir
	local poleDelta = polePos - upperOrigin
	local onDir = poleDelta:Dot(dir)
	local perp = poleDelta - dir * onDir
	local bendAxis
	if perp.Magnitude < 1e-6 then
		bendAxis = dir:Cross(Vector3.yAxis)
		if bendAxis.Magnitude < 1e-6 then
			bendAxis = dir:Cross(Vector3.xAxis)
		end
		bendAxis = bendAxis.Unit
	else
		bendAxis = perp.Unit
	end
	-- cosine law
	local cosUpper = (upperLen * upperLen + d * d - lowerLen * lowerLen) / (2 * upperLen * d)
	local cosLower = (upperLen * upperLen + lowerLen * lowerLen - d * d) / (2 * upperLen * lowerLen)
	cosUpper = math.clamp(cosUpper, -1, 1)
	cosLower = math.clamp(cosLower, -1, 1)
	local aUpper = math.acos(cosUpper)
	local aLower = math.acos(cosLower)
	-- elbow position: rotate dir by -aUpper around bendAxis, scaled by upperLen
	local elbowCF = CFrame.new(upperOrigin) * CFrame.fromAxisAngle(bendAxis, -aUpper) * CFrame.new(0, 0, -upperLen)
	-- elbow->target direction
	local toTarget = (targetPos - elbowCF.Position)
	if toTarget.Magnitude < 1e-6 then
		return nil
	end
	local upperWorld = CFrame.lookAt(upperOrigin, elbowCF.Position, bendAxis)
	local lowerWorld = CFrame.lookAt(elbowCF.Position, elbowCF.Position + toTarget.Unit, bendAxis)
	return upperWorld, lowerWorld
end

-- ApplyTwoBoneIK: rotate upper + lower joints so the END of the lower limb
-- reaches targetWorld (bend plane chosen by poleWorld). Works on any chain of
-- two Motor6Ds (R6 has 1-part limbs, so it degrades to a simple aim).
-- Returns poseMap { [jointName] = animTransform } or nil.
local function AimRotation(fromPivot, fromPoint, toPoint)
	-- rotation (about fromPivot's position) that turns fromPoint onto toPoint
	local o = fromPivot.Position
	local a = fromPoint - o
	local b = toPoint - o
	if a.Magnitude < 1e-5 or b.Magnitude < 1e-5 then
		return CFrame.identity
	end
	a, b = a.Unit, b.Unit
	local axis = a:Cross(b)
	local dot = math.clamp(a:Dot(b), -1, 1)
	if axis.Magnitude < 1e-6 then
		return CFrame.identity
	end
	return CFrame.fromAxisAngle(axis.Unit, math.acos(dot))
end

local function WorldRotateJoint(rig, jointName, worldRot)
	local entry = rig.Joints[jointName]
	local pivot = RigController.GetJointWorldPivot(entry)
	local newPivot = CFrame.new(pivot.Position) * worldRot * pivot.Rotation
	local t = RigController.ComputeJointTransformFromPivot(entry, newPivot)
	RigController.ApplyPose(rig, { [jointName] = t }, true)
	return t
end

function RigController.ApplyTwoBoneIK(rig, upperName, lowerName, targetWorld, poleWorld)
	local jU = rig.Joints[upperName]
	local jL = rig.Joints[lowerName]
	if not (jU and jL and jU.Motor and jL.Motor and jL.Motor.Part1) then
		return nil
	end
	local endPart = jL.Motor.Part1
	local function endPoint()
		-- far end of the lower limb: the point of the end part farthest from its joint
		local elbow = RigController.GetJointWorldPivot(jL).Position
		local c = endPart.CFrame
		local half = endPart.Size / 2
		local best, bestD = c.Position, -1
		for _, v in ipairs({ Vector3.new(0, -half.Y, 0), Vector3.new(0, half.Y, 0), Vector3.new(half.X, 0, 0), Vector3.new(-half.X, 0, 0), Vector3.new(0, 0, half.Z), Vector3.new(0, 0, -half.Z) }) do
			local p = c * v
			local d = (p - elbow).Magnitude
			if d > bestD then
				best, bestD = p, d
			end
		end
		return best
	end
	local shoulder = RigController.GetJointWorldPivot(jU).Position
	local elbow = RigController.GetJointWorldPivot(jL).Position
	local tip = endPoint()
	local lenU = (elbow - shoulder).Magnitude
	local lenL = (tip - elbow).Magnitude
	if lenU < 1e-4 or lenL < 1e-4 then
		return nil
	end
	local toTarget = targetWorld - shoulder
	local d = math.clamp(toTarget.Magnitude, math.abs(lenU - lenL) + 1e-3, lenU + lenL - 1e-3)
	local dir = toTarget.Magnitude > 1e-5 and toTarget.Unit or Vector3.yAxis
	-- bend direction from pole (perpendicular to dir)
	local pole = (poleWorld or (elbow + (elbow - (shoulder + tip) / 2))) - shoulder
	local perp = pole - dir * pole:Dot(dir)
	if perp.Magnitude < 1e-5 then
		perp = dir:Cross(Vector3.xAxis)
		if perp.Magnitude < 1e-5 then
			perp = dir:Cross(Vector3.zAxis)
		end
	end
	perp = perp.Unit
	local cosA = math.clamp((lenU * lenU + d * d - lenL * lenL) / (2 * lenU * d), -1, 1)
	local a = math.acos(cosA)
	local desiredElbow = shoulder + (dir * math.cos(a) + perp * math.sin(a)) * lenU
	-- 1) aim the upper limb so the elbow lands on desiredElbow
	local poseU = WorldRotateJoint(rig, upperName, AimRotation(RigController.GetJointWorldPivot(jU), elbow, desiredElbow))
	-- 2) aim the lower limb so the tip lands on the target
	local pivotL = RigController.GetJointWorldPivot(jL)
	local poseL = WorldRotateJoint(rig, lowerName, AimRotation(pivotL, endPoint(), shoulder + dir * d))
	return { [upperName] = poseU, [lowerName] = poseL }
end

-- GetRigLayout: normalized 0..1 box layouts for the 2D Rig Map
local R6_LAYOUT = {
	{ Name = "Head", Pos = Vector2.new(0.38, 0.02), Size = Vector2.new(0.24, 0.14) },
	{ Name = "Torso", Pos = Vector2.new(0.35, 0.18), Size = Vector2.new(0.30, 0.34) },
	{ Name = "Left Arm", Pos = Vector2.new(0.04, 0.18), Size = Vector2.new(0.22, 0.34) },
	{ Name = "Right Arm", Pos = Vector2.new(0.74, 0.18), Size = Vector2.new(0.22, 0.34) },
	{ Name = "Left Leg", Pos = Vector2.new(0.35, 0.54), Size = Vector2.new(0.14, 0.42) },
	{ Name = "Right Leg", Pos = Vector2.new(0.51, 0.54), Size = Vector2.new(0.14, 0.42) },
}
local R15_LAYOUT = {
	{ Name = "Head", Pos = Vector2.new(0.38, 0.01), Size = Vector2.new(0.24, 0.13) },
	{ Name = "UpperTorso", Pos = Vector2.new(0.35, 0.16), Size = Vector2.new(0.30, 0.20) },
	{ Name = "LowerTorso", Pos = Vector2.new(0.37, 0.38), Size = Vector2.new(0.26, 0.14) },
	{ Name = "LeftUpperArm", Pos = Vector2.new(0.06, 0.17), Size = Vector2.new(0.16, 0.14) },
	{ Name = "LeftLowerArm", Pos = Vector2.new(0.06, 0.33), Size = Vector2.new(0.16, 0.14) },
	{ Name = "LeftHand", Pos = Vector2.new(0.06, 0.49), Size = Vector2.new(0.16, 0.12) },
	{ Name = "RightUpperArm", Pos = Vector2.new(0.78, 0.17), Size = Vector2.new(0.16, 0.14) },
	{ Name = "RightLowerArm", Pos = Vector2.new(0.78, 0.33), Size = Vector2.new(0.16, 0.14) },
	{ Name = "RightHand", Pos = Vector2.new(0.78, 0.49), Size = Vector2.new(0.16, 0.12) },
	{ Name = "LeftUpperLeg", Pos = Vector2.new(0.34, 0.54), Size = Vector2.new(0.15, 0.14) },
	{ Name = "LeftLowerLeg", Pos = Vector2.new(0.34, 0.70), Size = Vector2.new(0.15, 0.14) },
	{ Name = "LeftFoot", Pos = Vector2.new(0.34, 0.86), Size = Vector2.new(0.15, 0.10) },
	{ Name = "RightUpperLeg", Pos = Vector2.new(0.51, 0.54), Size = Vector2.new(0.15, 0.14) },
	{ Name = "RightLowerLeg", Pos = Vector2.new(0.51, 0.70), Size = Vector2.new(0.15, 0.14) },
	{ Name = "RightFoot", Pos = Vector2.new(0.51, 0.86), Size = Vector2.new(0.15, 0.10) },
}

function RigController.GetRigLayout(rigType)
	if rigType == "R15" then
		return R15_LAYOUT
	end
	return R6_LAYOUT
end

function RigController:Cleanup()
	-- rigs restore via TimelineEngine:RestoreScene; nothing cached here beyond Ctx
	Ctx = nil
end

return RigController



