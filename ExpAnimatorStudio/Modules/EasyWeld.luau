--!strict
-- ExpAnimator Studio — EasyWeld: Clean, Weld, Join, Join-in-Place, quick prop attach
local ChangeHistoryService = game:GetService("ChangeHistoryService")

local EasyWeld = {}
local Ctx = nil
local Deps = {}

local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

local function Begin(name)
	local ok, id = pcall(function()
		return ChangeHistoryService:TryBeginRecording(name, "ExpAnimator: " .. name)
	end)
	if ok and id then
		return id
	end
	return nil
end

local function Finish(id, commit)
	if id then
		pcall(function()
			ChangeHistoryService:FinishRecording(id, commit and Enum.FinishRecordingOperation.Commit or Enum.FinishRecordingOperation.Cancel)
		end)
	else
		pcall(function()
			ChangeHistoryService:SetWaypoint("ExpAnimator")
		end)
	end
end

function EasyWeld:Init(pluginRef, ctx, deps)
	Ctx = ctx
	Deps = deps or {}
end

local function GetRoot(model)
	if model.PrimaryPart then
		return model.PrimaryPart
	end
	local hrp = model:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then
		return hrp
	end
	local largest, vol = nil, -1
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") then
			local v = d.Size.X * d.Size.Y * d.Size.Z
			if v > vol then
				vol, largest = v, d
			end
		end
	end
	return largest
end

function EasyWeld.Clean(model)
	if not model or not model:IsA("Model") then
		Notify("Clean needs a Model", "danger")
		return false
	end
	local recId = Begin("Clean Model")
	local ok = pcall(function()
		for _, d in ipairs(model:GetDescendants()) do
			if d:IsA("Script") or d:IsA("LocalScript") then
				d:Destroy()
			elseif d:IsA("Weld") or d:IsA("WeldConstraint") or d:IsA("Snap") then
				d:Destroy()
			end
		end
		local root = GetRoot(model)
		for _, d in ipairs(model:GetDescendants()) do
			if d:IsA("BasePart") then
				d.Massless = true
				d.CanCollide = (d ~= root)
			end
		end
	end)
	Finish(recId, ok)
	Notify(ok and "Model cleaned" or "Clean failed", ok and "ok" or "danger")
	return ok
end

function EasyWeld.Weld(partA, partB)
	if not (partA and partB and partA:IsA("BasePart") and partB:IsA("BasePart")) then
		Notify("Select two BaseParts", "danger")
		return nil
	end
	local recId = Begin("Weld")
	local ok = pcall(function()
		local w = Instance.new("WeldConstraint")
		w.Name = "ExpWeld_" .. partB.Name
		w.Part0 = partA
		w.Part1 = partB
		w.Parent = partA
	end)
	Finish(recId, ok)
	Notify(ok and ("Welded " .. partA.Name .. " -> " .. partB.Name) or "Weld failed", ok and "ok" or "danger")
	return ok
end

function EasyWeld.Join(partA, partB)
	if not (partA and partB and partA:IsA("BasePart") and partB:IsA("BasePart")) then
		Notify("Select two BaseParts", "danger")
		return nil
	end
	local recId = Begin("Join")
	local motor = nil
	local ok = pcall(function()
		motor = Instance.new("Motor6D")
		motor.Name = "ExpJoint_" .. partB.Name
		motor.Part0 = partA
		motor.Part1 = partB
		motor.C0 = partA.CFrame:ToObjectSpace(partB.CFrame)
		motor.C1 = CFrame.identity
		motor.Parent = partA
	end)
	Finish(recId, ok)
	Notify(ok and ("Joined " .. partB.Name .. " to " .. partA.Name) or "Join failed", ok and "ok" or "danger")
	return motor
end

function EasyWeld.JoinInPlace(partA, partB)
	if not (partA and partB and partA:IsA("BasePart") and partB:IsA("BasePart")) then
		Notify("Select two BaseParts", "danger")
		return nil
	end
	local recId = Begin("Join In Place")
	local motor = nil
	local ok = pcall(function()
		local worldCF = partB.CFrame
		motor = Instance.new("Motor6D")
		motor.Name = "ExpJoint_" .. partB.Name
		motor.Part0 = partA
		motor.Part1 = partB
		motor.C0 = partA.CFrame:ToObjectSpace(worldCF)
		motor.C1 = CFrame.identity
		motor.Parent = partA
		partB.CFrame = worldCF
	end)
	Finish(recId, ok)
	Notify(ok and ("Joined in place: " .. partB.Name) or "Join failed", ok and "ok" or "danger")
	return motor
end

local LIMB_MAP = {
	RightHand = { "RightHand", "Right Arm" },
	LeftHand = { "LeftHand", "Left Arm" },
	Torso = { "UpperTorso", "Torso" },
	Head = { "Head" },
}

function EasyWeld.AttachProp(prop, character, limbName, autoAdd)
	if not (prop and prop:IsA("BasePart") and character and character:IsA("Model")) then
		Notify("Select a prop part and a character", "danger")
		return nil
	end
	local limb = nil
	for _, candidate in ipairs(LIMB_MAP[limbName] or { limbName }) do
		limb = character:FindFirstChild(candidate, true)
		if limb then
			break
		end
	end
	if not (limb and limb:IsA("BasePart")) then
		Notify("Limb not found: " .. tostring(limbName), "danger")
		return nil
	end
	prop.CFrame = limb.CFrame * CFrame.new(0, 0, -1)
	local motor = EasyWeld.JoinInPlace(limb, prop)
	if motor and autoAdd and Deps.TimelineEngine then
		Deps.TimelineEngine:AddTrack(prop, "Part")
	end
	return motor
end

return EasyWeld


