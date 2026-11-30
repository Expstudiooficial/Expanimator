--[[
    ExpAnimator Studio — IKController
    ------------------------------------------------------------------
    Inverse-kinematics posing: analytic two-bone solver (arms/legs) with
    pole-vector hints plus FABRIK fallback for longer chains. The user
    drags an end-effector that rides the invisible CoreGui proxy part
    (Section 1, Rule 5); every drag frame re-solves and applies through
    RigController so the whole pipeline stays Edit-Mode-correct (Rule 3).
    License: MIT (see repository root)
]]

local UserInputService = game:GetService("UserInputService")

local Maid = require(script.Parent.Parent.Core.Maid)
local Util = require(script.Parent.Parent.Core.Util)

local IK = {}
IK.Name = "IK"

local _services = nil
local _pluginRef = nil
local _maid = Maid.new("IKController")
local _chains = {} -- [rigId] = { chain, ... }
local _drag = nil
local _activeChain = {} -- [rigId] -> index

-- ============================================================== lifecycle

function IK.Init(pluginRef, services)
        _pluginRef = pluginRef
        _services = services
end

function IK.Start() end

function IK.Destroy()
        IK:EndDrag()
        _maid:Clean()
end

-- ============================================================ chain model

local function motorToDisplayMap(rigId)
        local map = {}
        for display, motor in pairs(_services.Rigs.GetRig(rigId).Motors) do
                map[motor] = display
        end
        return map
end

--- Auto-build IK chains from the rig's leaf Motor6Ds (root → effector).
function IK.GetChains(rigId)
        local cached = _chains[rigId]
        if cached ~= nil then
                return cached
        end

        local rig = _services.Rigs.GetRig(rigId)
        if rig == nil then
                return {}
        end

        local display = motorToDisplayMap(rigId)
        local leafMotors = Util.GetLeafMotors(rig.Model)
        local rootPart = rig.Model:FindFirstChild("HumanoidRootPart") or rig.Model.PrimaryPart

        local chains = {}
        for _, leaf in ipairs(leafMotors) do
                local joints = { display[leaf] }
                local current = leaf
                local depth = 0
                while depth < 5 do
                        local parentMotor = nil
                        for motor in pairs(display) do
                                if motor ~= current and motor.Part1 == current.Part0 then
                                        parentMotor = motor
                                        break
                                end
                        end
                        if parentMotor == nil then
                                break
                        end
                        if rootPart ~= nil and parentMotor.Part0 == rootPart then
                                table.insert(joints, 1, display[parentMotor])
                                break
                        end
                        table.insert(joints, 1, display[parentMotor])
                        current = parentMotor
                        depth += 1
                end

                local chain = {
                        Name = leaf.Part1 ~= nil and leaf.Part1.Name or leaf.Name,
                        Joints = joints,
                        Effector = display[leaf],
                        Pole = nil, -- nil = preserve the current natural bend direction
                }
                table.insert(chains, chain)
        end

        table.sort(chains, function(a, b)
                return a.Name < b.Name
        end)
        _chains[rigId] = chains
        return chains
end

function IK:SetActiveChain(rigId, index)
        _activeChain[rigId] = index
end

function IK:GetActiveChain(rigId)
        return _activeChain[rigId]
end

function IK:SetPoleHint(rigId, chainIndex, worldPos)
        local chains = IK.GetChains(rigId)
        local chain = chains[chainIndex]
        if chain ~= nil then
                chain.Pole = worldPos
        end
end

-- ================================================================ solver

local function chainWorldPivots(rigId, chain)
        local pivots = {}
        for _, jointName in ipairs(chain.Joints) do
                local motor = _services.Rigs.GetMotor(rigId, jointName)
                if motor == nil then
                        return nil
                end
                local pivot = Util.GetMotorWorldPivot(motor)
                if pivot == nil then
                        return nil
                end
                table.insert(pivots, pivot)
        end
        return pivots
end

--- Analytic two-bone: root J0 → elbow J1 → effector J2 with pole hint.
local function solveTwoBone(pivots, target, polePos)
        local P0, P1, P2 = pivots[1], pivots[2], pivots[3]
        local L1 = (P1.Position - P0.Position).Magnitude
        local L2 = (P2.Position - P1.Position).Magnitude

        local toTarget = target.Position - P0.Position
        local d = toTarget.Magnitude
        if d < 1e-4 then
                return pivots
        end

        -- Clamp into the reachable annulus (standard two-bone constraint).
        d = math.clamp(d, math.abs(L1 - L2) + 1e-3, L1 + L2 - 1e-3)

        local dir = toTarget.Unit

        -- Pole hint: prefer explicit pole; otherwise keep the current bend side.
        local bendRef = polePos or P1.Position
        local toBend = bendRef - P0.Position
        local along = toBend.Dot(dir)
        local perpendicular = toBend - dir * along
        if perpendicular.Magnitude < 1e-3 then
                -- Degenerate (straight chain): pick any stable perpendicular.
                perpendicular = dir:Cross(Vector3.yAxis)
                if perpendicular.Magnitude < 1e-3 then
                        perpendicular = dir:Cross(Vector3.xAxis)
                end
        end
        local poleDir = perpendicular.Unit

        local a = (L1 * L1 - L2 * L2 + d * d) / (2 * d)
        local h = math.sqrt(math.max(0, L1 * L1 - a * a))

        local P0new = P0.Position
        local elbow = P0new + dir * a + poleDir * h
        local effector = P0new + dir * d

        return { P0, CFrame.new(elbow), CFrame.new(effector) }
end

--- FABRIK for chains with more than two segments.
local function solveFabrik(pivots, target, iterations)
        local n = #pivots
        local positions = {}
        local lengths = {}
        for i = 1, n do
                positions[i] = pivots[i].Position
        end
        for i = 1, n - 1 do
                lengths[i] = (positions[i + 1] - positions[i]).Magnitude
        end

        local rootPos = positions[1]

        for _ = 1, iterations or 10 do
                -- Backward pass: pull the effector to the target, drag the rest inward.
                positions[n] = target.Position
                for i = n - 1, 1, -1 do
                        local dir = positions[i] - positions[i + 1]
                        local len = dir.Magnitude
                        if len > 1e-6 then
                                positions[i] = positions[i + 1] + dir.Unit * lengths[i]
                        end
                end
                -- Forward pass: pin the root, push the rest back out.
                positions[1] = rootPos
                for i = 1, n - 1 do
                        local dir = positions[i + 1] - positions[i]
                        local len = dir.Magnitude
                        if len > 1e-6 then
                                positions[i + 1] = positions[i] + dir.Unit * lengths[i]
                        end
                end
        end

        local out = {}
        for i = 1, n do
                out[i] = CFrame.new(positions[i])
        end
        return out
end

--- Convert solved world pivot CFrames into per-joint animTransforms and
--- apply them (Rule 3 pipeline: RigController owns C0-vs-Transform).
local function applySolvedChain(rigId, chain, solvedPivots)
        local pose = {}
        for index, jointName in ipairs(chain.Joints) do
                local motor = _services.Rigs.GetMotor(rigId, jointName)
                local rest = _services.Rigs.GetRestC0(rigId, jointName)
                if motor ~= nil and rest ~= nil and motor.Part0 ~= nil then
                        local jointWorld = solvedPivots[index]
                        local part0CFrame = motor.Part0.CFrame
                        local anim = (part0CFrame * rest):Inverse() * jointWorld
                        pose["M:" .. jointName] = anim
                end
        end
        _services.Rigs.ApplyPose(rigId, pose)
        return pose
end

--- Full solve entry point: returns the pose map applied (nil on failure).
function IK:SolveTo(rigId, chainIndex, targetCFrame, poleWorld)
        local chains = IK.GetChains(rigId)
        local chain = chains[chainIndex]
        if chain == nil then
                return nil
        end

        local pivots = chainWorldPivots(rigId, chain)
        if pivots == nil or #pivots < 2 then
                return nil
        end

        local pole = poleWorld or chain.Pole
        local solved
        if #pivots == 3 then
                solved = solveTwoBone(pivots, targetCFrame, pole and CFrame.new(pole) or nil)
        else
                solved = solveFabrik(pivots, targetCFrame, 12)
                -- Orient pass: aim each joint along its segment, keep effector twist.
                for i = 1, #solved - 1 do
                        local up = pivots[i].UpVector
                        local nextPos = solved[i + 1].Position
                        local curPos = solved[i].Position
                        if (nextPos - curPos).Magnitude > 1e-4 then
                                solved[i] = CFrame.lookAt(curPos, nextPos, up)
                        end
                end
                local last = #solved
                solved[last] = solved[last - 1] * (pivots[last - 1]:Inverse() * pivots[last])
        end

        return applySolvedChain(rigId, chain, solved)
end

-- ============================================================ drag session

function IK:BeginDrag(rigId, chainIndex)
        if _drag ~= nil then
                IK:EndDrag()
        end

        local chains = IK.GetChains(rigId)
        local chain = chains[chainIndex]
        if chain == nil then
                return false
        end

        local pivots = chainWorldPivots(rigId, chain)
        if pivots == nil then
                return false
        end

        local effectorWorld = pivots[#pivots]
        local proxy = _services.Gizmos.AcquireProxy("IKEndEffector")
        if proxy == nil then
                return false
        end
        proxy.CFrame = effectorWorld

        local handles = _services.Gizmos.GetHandles({ Adornee = proxy })
        if handles == nil then
                _services.Gizmos.ReleaseProxy("IKEndEffector")
                return false
        end

        local drag = {
                RigId = rigId,
                ChainIndex = chainIndex,
                Proxy = proxy,
                StartPose = _services.Rigs.GetCurrentPose(rigId) or {},
                Handles = handles,
                Mouse = _pluginRef:GetMouse(),
                LastPlanePoint = nil,
                Active = false,
                Maid = Maid.new("IKDrag"), -- per-drag connections; cleaned in EndDrag
        }
        _drag = drag

        -- Drag plane math: incremental ray-plane intersection gives jump-free
        -- movement regardless of where the gesture started (viewport input —
        -- Rule 2 confines widget-surface routing to the widget itself).
        drag.Maid:GiveTask(handles.MouseButton1Down:Connect(function()
                drag.Active = true
                drag.ProxyStart = proxy.CFrame
                drag.LastPlanePoint = drag.Mouse.Hit.Position
        end))

        drag.Maid:GiveTask(handles.MouseDrag:Connect(function(first, second)
                if not drag.Active then
                        return
                end
                -- Defensive plane-normal resolution across Studio builds: some
                -- pass (Enum.NormalId, ...) — others (Vector3 normal, ...).
                local planeNormal = axisVectorFromId(first)
                if planeNormal == nil then
                        if typeof(first) == "Vector3" then
                                planeNormal = first
                        elseif typeof(second) == "Vector3" then
                                planeNormal = second
                        end
                end
                if planeNormal == nil then
                        return
                end
                local ray = drag.Mouse.UnitRay
                local point = rayPlaneIntersect(ray, proxy.Position, planeNormal)
                if point == nil then
                        return
                end
                if drag.LastPlanePoint ~= nil then
                        proxy.CFrame = proxy.CFrame + (point - drag.LastPlanePoint)
                end
                drag.LastPlanePoint = point
                IK:SolveTo(rigId, chainIndex, proxy.CFrame)
        end))

        drag.Maid:GiveTask(handles.MouseAxisDrag:Connect(function(axis, _relative)
                if not drag.Active then
                        return
                end
                local axisVector = axisVectorFromId(axis)
                if axisVector == nil then
                        return
                end
                local hit = drag.Mouse.Hit.Position
                if drag.LastPlanePoint == nil then
                        drag.LastPlanePoint = hit
                end
                local delta = hit - drag.LastPlanePoint
                local along = axisVector * delta.Dot(axisVector)
                proxy.CFrame = proxy.CFrame + along
                drag.LastPlanePoint = hit
                IK:SolveTo(rigId, chainIndex, proxy.CFrame)
        end))

        -- Drag end detection in the 3D viewport (not the widget surface).
        drag.Maid:GiveTask(UserInputService.InputEnded:Connect(function(input)
                if drag.Active and input.UserInputType == Enum.UserInputType.MouseButton1 then
                        drag.Active = false
                        IK:EndDrag()
                end
        end))

        return true
end

local function rayPlaneIntersect(ray, planePoint, planeNormal)
        local denom = ray.Direction.Dot(planeNormal)
        if math.abs(denom) < 1e-6 then
                return nil
        end
        local t = (planePoint - ray.Origin).Dot(planeNormal) / denom
        if t < 0 then
                return nil
        end
        return ray.Origin + ray.Direction.Unit * t
end

local function axisVectorFromId(axis)
        -- Handles.MouseAxisDrag passes Enum.NormalId on current Studio builds;
        -- accept string fallbacks defensively across versions.
        local name = tostring(axis)
        if name == "Enum.NormalId.X" or name == "X" or axis == Enum.NormalId.X then
                return Vector3.xAxis
        elseif name == "Enum.NormalId.Y" or name == "Y" or axis == Enum.NormalId.Y then
                return Vector3.yAxis
        elseif name == "Enum.NormalId.Z" or name == "Z" or axis == Enum.NormalId.Z then
                return Vector3.zAxis
        end
        return nil
end

function IK:EndDrag()
        if _drag == nil then
                return
        end
        local drag = _drag
        _drag = nil

        -- Drop this session's connections first so no handler fires against
        -- released gizmos (each BeginDrag previously leaked its listeners into
        -- the controller-wide Maid for the rest of the plugin session).
        if drag.Maid ~= nil then
                drag.Maid:Clean()
        end

        if drag.Handles ~= nil then
                _services.Gizmos.ReleaseHandles()
        end
        _services.Gizmos.ReleaseProxy("IKEndEffector")

        -- Commit the drag as ONE undo command (Rule 6 internal stack).
        local endPose = _services.Rigs.GetCurrentPose(drag.RigId) or {}
        local startPose = drag.StartPose
        if not Util.DeepEquals(startPose, endPose) then
                local jointKeys = {}
                for key in pairs(endPose) do
                        if startPose[key] ~= nil and not Util.DeepEquals(startPose[key], endPose[key]) then
                                table.insert(jointKeys, key)
                        end
                end
                if #jointKeys > 0 then
                        _services.Engine.Undo:Push({
                                Name = "IK Drag",
                                Tag = "ik-drag",
                                Undo = function()
                                        local pose = {}
                                        for _, key in ipairs(jointKeys) do
                                                pose[key] = startPose[key]
                                        end
                                        _services.Rigs.ApplyPose(drag.RigId, pose)
                                end,
                                Redo = function()
                                        local pose = {}
                                        for _, key in ipairs(jointKeys) do
                                                pose[key] = endPose[key]
                                        end
                                        _services.Rigs.ApplyPose(drag.RigId, pose)
                                end,
                        })
                end
        end
end

function IK:IsDragging()
        return _drag ~= nil
end

return IK
