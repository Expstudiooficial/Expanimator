--[[
    ExpAnimator Studio — RigController
    ------------------------------------------------------------------
    Owner of Section 1, Rule 3 — the Edit-Mode vs Runtime posing split.

    THE INVARIANTS (quoted where enforced):
      * Every Motor6D's true rest C0 is snapshotted ONCE at BindRig and is
        NEVER overwritten afterwards.
      * Edit Mode: motor.C0 = restC0 * animTransform   (moves parts instantly,
        since writing Transform alone does nothing outside simulation).
      * Play-test / runtime: motor.Transform = animTransform (C0 is sacred).
      * Skinned-mesh Bones: bone.Transform = animTransform in BOTH modes
        (Bone.Transform deforms immediately in Edit Mode).
      * Stop / Reset Bind Pose / Widget Close / plugin.Unloading restore
        motor.C0 = restC0, bone.Transform = CFrame.identity and animated
        part CFrames to their snapshots.
    License: MIT (see repository root)
]]

local RunService = game:GetService("RunService")

local Maid = require(script.Parent.Parent.Core.Maid)
local Util = require(script.Parent.Parent.Core.Util)

local RigController = {}
RigController.Name = "Rigs"

-- [rigId] = {
--   Model, Humanoid?, Motors = {display -> Motor6D}, Bones = {name -> Bone},
--   RestC0 = {display -> CFrame}, PartRest = {[partPath] -> CFrame},
--   JointCount, BoneCount, Maid
-- }
local _rigs = {}
local _maid = Maid.new("RigController")
local _services = nil
local _pluginRef = nil

-- ============================================================== lifecycle

function RigController.Init(pluginRef, services)
        _pluginRef = pluginRef
        _services = services
end

function RigController.Start()
        -- Clean up when a bound model is deleted under our feet.
        _maid:GiveTask(game.DescendantRemoving:Connect(function(descendant)
                for rigId, rig in pairs(_rigs) do
                        if descendant == rig.Model then
                                task.defer(function()
                                        RigController.UnbindRig(rigId)
                                end)
                        end
                end
        end))
end

function RigController.Destroy()
        RigController.UnbindAll()
        _maid:Clean()
end

-- ============================================================ bind / unbind

--- Bind a rig (nil => current filtered Selection). Returns rigId or (nil, error).
function RigController.BindRig(model)
        if model == nil then
                local filtered = _services.Selections and _services.Selections:GetFiltered() or {}
                for _, inst in ipairs(filtered) do
                        if Util.IsRigModel(inst) then
                                model = inst
                                break
                        end
                end
        end

        if model == nil then
                return nil, _services.L.Get("NotARig")
        end
        if not Util.IsRigModel(model) then
                return nil, _services.L.Get("NotARig")
        end

        -- Already bound? Return the existing id.
        for rigId, rig in pairs(_rigs) do
                if rig.Model == model then
                        return rigId
                end
        end

        local rigId = Util.NewId()
        local rig = {
                Id = rigId,
                Model = model,
                Motors = {},
                Bones = {},
                RestC0 = {},
                PartRest = {},
                JointCount = 0,
                BoneCount = 0,
                Maid = Maid.new("Rig " .. model.Name),
        }
        _rigs[rigId] = rig

        -- Stop any playing AnimationTracks so our C0 posing is not fought by the Animator.
        local humanoid = model:FindFirstChildOfClass("Humanoid") or model:FindFirstChildOfClass("AnimationController")
        if humanoid ~= nil then
                local animator = humanoid:FindFirstChildOfClass("Animator") or humanoid
                local ok = pcall(function()
                        for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
                                track:Stop(0)
                        end
                end)
                if not ok then
                        -- non-fatal
                end
        end

        -- [Rule 3] Snapshot every Motor6D's TRUE rest C0 exactly once, right here.
        for _, descendant in ipairs(model:GetDescendants()) do
                if descendant:IsA("Motor6D") then
                        local display = descendant.Name
                        if rig.Motors[display] ~= nil then
                                -- Duplicate motor names: suffix to keep pose keys unique.
                                local suffix = 2
                                while rig.Motors[display .. " (" .. suffix .. ")"] ~= nil do
                                        suffix += 1
                                end
                                display = display .. " (" .. suffix .. ")"
                        end
                        rig.Motors[display] = descendant
                        rig.RestC0[display] = descendant.C0
                        rig.JointCount += 1
                elseif descendant:IsA("Bone") then
                        rig.Bones[descendant.Name] = descendant
                        rig.BoneCount += 1
                end
        end

        -- Watch for the rig being destroyed mid-session.
        rig.Maid:GiveTask(model.Destroying:Connect(function()
                task.defer(function()
                        RigController.UnbindRig(rigId)
                end)
        end))

        -- Re-link any pre-existing tracks that target this model path.
        if _services.Engine then
                _services.Engine:LinkTracksForRig(rigId, model)
        end
        if _services.Engine then
                _services.Engine.RigsInvalidated:Fire()
        end
        return rigId
end

function RigController.GetRig(rigId)
        return _rigs[rigId]
end

function RigController.GetRigs()
        local out = {}
        for _, rig in pairs(_rigs) do
                table.insert(out, {
                        Id = rig.Id,
                        Model = rig.Model,
                        Name = rig.Model.Name,
                        JointCount = rig.JointCount,
                        BoneCount = rig.BoneCount,
                        Parts = rig.Model:GetDescendants(),
                })
        end
        table.sort(out, function(a, b)
                return a.Name < b.Name
        end)
        return out
end

function RigController.FindRigByInstance(inst)
        if inst == nil then
                return nil
        end
        local current = inst
        while current ~= nil do
                for rigId, rig in pairs(_rigs) do
                        if rig.Model == current then
                                return rigId
                        end
                end
                current = current.Parent
        end
        return nil
end

function RigController.UnbindRig(rigId)
        local rig = _rigs[rigId]
        if rig == nil then
                return
        end
        RigController.ResetBindPose(rigId)
        rig.Maid:Clean()
        _rigs[rigId] = nil
        if _services.Engine then
                _services.Engine.RigsInvalidated:Fire()
        end
end

--- Stop / Close / Unloading path (Rule 3 + Rule 6): restore EVERYTHING.
function RigController.UnbindAll()
        for rigId in pairs(_rigs) do
                RigController.UnbindRig(rigId)
        end
end

-- ============================================================== posing

function RigController.GetMode()
        return RunService:IsEditMode() and "Edit" or "Play"
end

function RigController.GetMotor(rigId, displayJointName)
        local rig = _rigs[rigId]
        if rig == nil then
                return nil
        end
        return rig.Motors[displayJointName]
end

function RigController.GetBone(rigId, boneName)
        local rig = _rigs[rigId]
        if rig == nil then
                return nil
        end
        return rig.Bones[boneName]
end

function RigController.GetMotors(rigId)
        local rig = _rigs[rigId]
        if rig == nil then
                return {}
        end
        local out = {}
        for _, motor in pairs(rig.Motors) do
                table.insert(out, motor)
        end
        table.sort(out, function(a, b)
                return a.Name < b.Name
        end)
        return out
end

function RigController.GetBones(rigId)
        local rig = _rigs[rigId]
        if rig == nil then
                return {}
        end
        local out = {}
        for _, bone in pairs(rig.Bones) do
                table.insert(out, bone)
        end
        table.sort(out, function(a, b)
                return a.Name < b.Name
        end)
        return out
end

function RigController.GetJointNames(rigId)
        local rig = _rigs[rigId]
        if rig == nil then
                return {}
        end
        return Util.Keys(rig.Motors)
end

function RigController.GetBoneNames(rigId)
        local rig = _rigs[rigId]
        if rig == nil then
                return {}
        end
        return Util.Keys(rig.Bones)
end

function RigController.GetRestC0(rigId, displayJointName)
        local rig = _rigs[rigId]
        if rig == nil then
                return nil
        end
        return rig.RestC0[displayJointName]
end

-- --------------------------------------------------------------- parts

--- Register an arbitrary part for animation: snapshot its rest CFrame
--- (Rule 6 pre-session state) so Stop/Unload can restore it.
function RigController.RegisterPart(rigId, part)
        local rig = _rigs[rigId]
        if rig == nil or part == nil or not part:IsA("BasePart") then
                return false
        end
        local path = Util.PathOf(part)
        if rig.PartRest[path] == nil then
                rig.PartRest[path] = part.CFrame
        end
        return true
end

function RigController.GetPartRest(rigId, part)
        local rig = _rigs[rigId]
        if rig == nil or part == nil then
                return nil
        end
        return rig.PartRest[Util.PathOf(part)]
end

-- ------------------------------------------------------------- apply

--- poseMap keys: "M:<jointDisplayName>" | "B:<boneName>" | "P:<partPath>".
--- Values: animTransform CFrames (relative joint offsets / part offsets).
function RigController.ApplyPose(rigId, poseMap)
        local rig = _rigs[rigId]
        if rig == nil or type(poseMap) ~= "table" then
                return
        end

        local isEdit = RunService:IsEditMode()

        for key, animTransform in pairs(poseMap) do
                if typeof(animTransform) == "CFrame" then
                        local prefix = string.sub(key, 1, 2)
                        local name = string.sub(key, 3)

                        if prefix == "M:" then
                                local motor = rig.Motors[name]
                                if motor ~= nil then
                                        local rest = rig.RestC0[name]
                                        if isEdit then
                                                -- [Rule 3] Edit Mode: animate via C0 relative to the frozen snapshot.
                                                -- The snapshot itself is NEVER written to — only read.
                                                if rest ~= nil then
                                                        motor.C0 = rest * animTransform
                                                end
                                        else
                                                -- Play-test: Transform is the runtime-correct channel.
                                                motor.Transform = animTransform
                                        end
                                end
                        elseif prefix == "B:" then
                                local bone = rig.Bones[name]
                                if bone ~= nil then
                                        -- [Rule 3] Bones deform immediately in Edit Mode via Transform.
                                        bone.Transform = animTransform
                                end
                        elseif prefix == "P:" then
                                local part = Util.GetInstance(name)
                                if part ~= nil and part:IsA("BasePart") then
                                        local rest = rig.PartRest[name]
                                        if rest ~= nil then
                                                part.CFrame = rest * animTransform
                                        end
                                end
                        end
                end
        end
end

--- Inverse sample: recover the animTransform currently applied to the rig.
function RigController.GetCurrentPose(rigId)
        local rig = _rigs[rigId]
        if rig == nil then
                return nil
        end

        local pose = {}
        local isEdit = RunService:IsEditMode()

        for display, motor in pairs(rig.Motors) do
                local rest = rig.RestC0[display]
                if isEdit then
                        if rest ~= nil then
                                pose["M:" .. display] = rest:Inverse() * motor.C0
                        end
                else
                        pose["M:" .. display] = motor.Transform
                end
        end
        for boneName, bone in pairs(rig.Bones) do
                pose["B:" .. boneName] = bone.Transform
        end
        for partPath in pairs(rig.PartRest) do
                local part = Util.GetInstance(partPath)
                local rest = rig.PartRest[partPath]
                if part ~= nil and rest ~= nil then
                        pose["P:" .. partPath] = rest:Inverse() * part.CFrame
                end
        end

        return pose
end

--- Aggregate every Motor/Bone track of this rig and blend them at `time`.
function RigController.SamplePoseAt(rigId, time)
        if _services.Engine == nil then
                return nil
        end
        local pose = {}
        for _, track in ipairs(_services.Engine:GetTracks()) do
                if track.Enabled and track.RigId == rigId and (track.Kind == "Motor" or track.Kind == "Bone") then
                        local value = track:Sample(time)
                        -- Guard the concat: a hand-edited project can carry a rig
                        -- track with a missing RigTarget, which would throw here.
                        if value ~= nil and track.RigTarget ~= nil then
                                pose[(track.Kind == "Motor" and "M:" or "B:") .. track.RigTarget] = value
                        end
                end
        end
        if next(pose) == nil then
                return nil
        end
        return pose
end

-- --------------------------------------------------------------- restore

--- [Rule 3] Reset Bind Pose: C0 back to snapshot, bones to identity.
function RigController.ResetBindPose(rigId)
        local rig = _rigs[rigId]
        if rig == nil then
                return
        end
        local isEdit = RunService:IsEditMode()

        for display, motor in pairs(rig.Motors) do
                local rest = rig.RestC0[display]
                if rest ~= nil then
                        if isEdit then
                                motor.C0 = rest
                        else
                                motor.Transform = CFrame.identity
                        end
                end
        end
        for _, bone in pairs(rig.Bones) do
                bone.Transform = CFrame.identity
        end
        for partPath, rest in pairs(rig.PartRest) do
                local part = Util.GetInstance(partPath)
                if part ~= nil then
                        part.CFrame = rest
                end
        end
end

function RigController.ResetAllBindPoses()
        for rigId in pairs(_rigs) do
                RigController.ResetBindPose(rigId)
        end
end

--- Applier hook for the Engine: samples every bound rig's tracks at `time`.
function RigController.ApplyAllAt(time, _mode)
        for _, rig in ipairs(RigController.GetRigs()) do
                local pose = RigController.SamplePoseAt(rig.Id, time)
                if pose ~= nil then
                        RigController.ApplyPose(rig.Id, pose)
                end
        end
end

return RigController
