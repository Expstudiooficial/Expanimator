--[[
    ExpAnimator Studio — PosingController
    ------------------------------------------------------------------
    FK posing controller: the single-joint viewport gizmo session. Owns
    the active rig/joint/mode state, starts and ends joint drag sessions,
    and routes every pose write through RigController:ApplyPose so the
    Edit-vs-Play split (Section 1, Rule 3) stays centralized. Gizmos
    always ride GizmoManager proxy parts (Rule 5 — Bones are not
    PVInstances) and every drag commits ONE coalesced undo command on the
    engine's internal stack (Rule 6). In IK mode joint drags delegate to
    IKController for the matching chain.
    License: MIT (see repository root)
]]

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Config = require(script.Parent.Parent.Core.Config)
local Maid = require(script.Parent.Parent.Core.Maid)
local Signal = require(script.Parent.Parent.Core.Signal)
local Util = require(script.Parent.Parent.Core.Util)

local Posing = {}
Posing.Name = "Posing"

--- Fired whenever SetActiveJoint records a target ("M:Name" / "B:Name" /
--- "P:partPath"). Payload: (rigId, target) — RigPanel listens to follow.
Posing.JointActivated = Signal.new()

local _services = nil
local _pluginRef = nil -- [Rule 1] injected reference; the global is never touched here
local _maid = Maid.new("PosingController")

local _activeRigId = nil
local _activeJoint = nil -- "M:Right Shoulder" | "B:BoneName" | "P:game.Workspace.Rig.Arm"
local _mode = "FK"       -- "FK" | "IK"

-- Live drag session (nil when idle):
--   { Kind = "Motor"|"Bone"|"Part", RigId, Target, Proxy, ProxyRole,
--     Arcs/Handles, Mouse, StartPose, StartAnim, PivotPos/PivotBase,
--     WorldRot | ProxyStart/WorldBase/Rest, Active, Maid }
-- or { Delegated = true, RigId, Target, ChainIndex, Maid } for IK sessions.
local _drag = nil

-- ============================================================== lifecycle

function Posing.Init(pluginRef, services)
        _pluginRef = pluginRef
        _services = services
end

function Posing.Start()
        -- Nothing global to wire: drag sessions own their connections and
        -- release everything through the session Maid in EndJointDrag.
end

function Posing.Destroy()
        -- [Rule 5] no orphaned gizmos across the plugin.Unloading path.
        Posing:EndJointDrag()
        _maid:Clean()
        Posing.JointActivated:Destroy() -- Signal.Destroy == DisconnectAll
end

-- ================================================================ helpers

local function logWarn(message)
        warn("[ExpAnimator Studio] Posing: " .. tostring(message))
end

--- Both gizmo services must exist before any drag can be built.
local function servicesReady()
        return _services ~= nil and _services.Rigs ~= nil and _services.Gizmos ~= nil
end

--- Resolve a rigId into its RigController record (nil-safe; warns upstream).
local function resolveRig(rigId)
        if _services == nil or _services.Rigs == nil then
                return nil
        end
        local ok, rig = pcall(function()
                return _services.Rigs.GetRig(rigId)
        end)
        if ok then
                return rig
        end
        return nil
end

--- Split a posing target into (prefix, name). Prefix is one of the frozen
--- currencies: "M:" motor display name, "B:" bone name, "P:" absolute part
--- path. Returns (nil, nil) for anything else.
local function splitTarget(target)
        if type(target) ~= "string" or #target < 3 then
                return nil, nil
        end
        local prefix = string.sub(target, 1, 2)
        if prefix ~= "M:" and prefix ~= "B:" and prefix ~= "P:" then
                return nil, nil
        end
        return prefix, string.sub(target, 3)
end

--- Handles.MouseAxisDrag / ArcHandles.MouseArcDrag axis -> world Vector3.
--- Enum.NormalId (Handles) and Enum.Axis (ArcHandles) share X/Y/Z names;
--- string fallbacks keep this tolerant across Studio builds (mirrors IK).
local function axisVectorFromId(axis)
        local name = tostring(axis)
        if name == "Enum.Axis.X" or name == "Enum.NormalId.X" or name == "X"
                or axis == Enum.Axis.X or axis == Enum.NormalId.X then
                return Vector3.xAxis
        elseif name == "Enum.Axis.Y" or name == "Enum.NormalId.Y" or name == "Y"
                or axis == Enum.Axis.Y or axis == Enum.NormalId.Y then
                return Vector3.yAxis
        elseif name == "Enum.Axis.Z" or name == "Enum.NormalId.Z" or name == "Z"
                or axis == Enum.Axis.Z or axis == Enum.NormalId.Z then
                return Vector3.zAxis
        end
        return nil
end

--- Incremental ray-plane intersection (same math as IKController): keeps
--- translation jumps free no matter where the gesture started.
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

-- ===================================================== rig / joint / mode

function Posing:SetMode(mode)
        if mode ~= "FK" and mode ~= "IK" then
                logWarn("SetMode: unsupported mode '" .. tostring(mode) .. "' — expected \"FK\" or \"IK\"")
                return
        end
        if _mode == mode then
                return
        end
        if _drag ~= nil then
                -- A live gizmo session never survives a mode switch: FK rides
                -- the joint-pivot proxy, IK rides its own end-effector proxy.
                Posing:EndJointDrag()
        end
        _mode = mode
end

function Posing:GetMode()
        return _mode
end

function Posing:SetActiveRig(rigId)
        if rigId ~= nil and resolveRig(rigId) == nil then
                logWarn("SetActiveRig: rig '" .. tostring(rigId) .. "' is not bound — ignored")
                return
        end
        if _activeRigId ~= rigId and _drag ~= nil then
                -- The proxy/handles adorn the old rig's joint; start clean.
                Posing:EndJointDrag()
        end
        _activeRigId = rigId
end

function Posing:GetActiveRig()
        return _activeRigId
end

function Posing:SetActiveJoint(target)
        local prefix = splitTarget(target)
        if prefix == nil then
                logWarn("SetActiveJoint: unsupported target '"
                        .. tostring(target) .. "' — expected \"M:Joint\", \"B:Bone\" or \"P:partPath\"")
                return
        end
        if _activeRigId == nil then
                -- State is still recorded (the panel highlight must not drift
                -- from GetActiveJoint); BeginJointDrag re-guards the pair.
                logWarn("SetActiveJoint: no active rig yet — call SetActiveRig first")
        end
        _activeJoint = target
        Posing.JointActivated:Fire(_activeRigId, target)
end

function Posing:GetActiveJoint()
        return _activeJoint
end

--- Convenience for callers that want to check before re-beginning a session.
function Posing:IsDragging()
        return _drag ~= nil
end

--- Current animTransform for a target whose key already carries its prefix
--- ("M:..."). Read-only inverse sample through RigController — [Rule 3]:
--- the frozen restC0 snapshot is only ever read, never rewritten.
function Posing:GetCurrentAnim(rigId, target)
        if _services == nil or _services.Rigs == nil then
                return nil
        end
        if splitTarget(target) == nil then
                logWarn("GetCurrentAnim: unsupported target '" .. tostring(target) .. "'")
                return nil
        end
        local pose = nil
        local ok, err = pcall(function()
                pose = _services.Rigs.GetCurrentPose(rigId)
        end)
        if not ok then
                logWarn("GetCurrentAnim: " .. tostring(err))
                return nil
        end
        if pose == nil then
                logWarn("GetCurrentAnim: rig '" .. tostring(rigId) .. "' is not bound")
                return nil
        end
        return pose[target]
end

-- =================================================== FK drag session parts

--- Resolve the active rig + joint pair into concrete posing inputs.
--- Returns (rigId, rig, target, prefix, name) or (nil, ...) after a warn.
local function resolveDraggingTarget()
        local rigId = _activeRigId
        if rigId == nil then
                logWarn("BeginJointDrag: no active rig — pick a rig row first")
                return nil
        end
        local target = _activeJoint
        if target == nil then
                logWarn("BeginJointDrag: no active joint — pick a joint/bone row first")
                return nil
        end
        local rig = resolveRig(rigId)
        if rig == nil then
                logWarn("BeginJointDrag: active rig '" .. tostring(rigId) .. "' is no longer bound")
                return nil
        end
        local prefix, name = splitTarget(target)
        if prefix == nil or name == nil or name == "" then
                logWarn("BeginJointDrag: malformed target '" .. tostring(target) .. "'")
                return nil
        end
        return rigId, rig, target, prefix, name
end

--- Motor target setup. [Rule 3] Edit Mode poses via C0 = restC0 * anim, so
--- Util.GetMotorWorldPivot ALREADY contains the live anim offset (Edit reads
--- C0, Play reads Transform) and the drag only ever writes new animTransforms
--- through Rigs:ApplyPose — the frozen restC0 snapshot is never rewritten.
local function beginMotorDrag(rigId, rig, target, jointName, mouse)
        local motor = _services.Rigs.GetMotor(rigId, jointName)
        if motor == nil then
                logWarn("BeginJointDrag: no Motor6D '" .. jointName .. "' on the active rig")
                return nil
        end

        local pivot = nil
        local okPivot, errPivot = pcall(function()
                pivot = Util.GetMotorWorldPivot(motor)
        end)
        if not okPivot or pivot == nil then
                logWarn("BeginJointDrag: cannot resolve the world pivot of '"
                        .. jointName .. "': " .. tostring(errPivot))
                return nil
        end

        -- [Rule 5] gizmos ride the reusable invisible "JointPivot" proxy part
        -- (CoreGui-hosted folder, workspace.CurrentCamera-parented proxy).
        local proxy = _services.Gizmos.AcquireProxy("JointPivot")
        if proxy == nil then
                return nil
        end
        proxy.CFrame = pivot

        -- [Rule 5] rotation arcs are CoreGui adornments on that proxy.
        local arcs = _services.Gizmos.GetArcHandles({ Adornee = proxy })
        if arcs == nil then
                _services.Gizmos.ReleaseProxy("JointPivot")
                return nil
        end

        local startPose = _services.Rigs.GetCurrentPose(rigId) or {}
        local restC0 = _services.Rigs.GetRestC0(rigId, jointName)
        local isEdit = RunService:IsEditMode()

        -- [Rule 3] The frame that carries anim is Part0.CFrame * restC0 (Edit)
        -- or Part0.CFrame (Play). Its rotation Q is the conjugation frame the
        -- arc drag below uses to map world rotations into anim space.
        local pivotBase
        if isEdit then
                pivotBase = motor.Part0.CFrame * (restC0 or CFrame.identity)
        else
                pivotBase = motor.Part0.CFrame
        end

        return {
                Kind = "Motor",
                RigId = rigId,
                Target = target,
                Proxy = proxy,
                ProxyRole = "JointPivot",
                Arcs = arcs,
                Mouse = mouse,
                StartPose = startPose,
                StartAnim = startPose[target] or CFrame.identity,
                PivotPos = pivot.Position,
                PivotBase = pivotBase,
                WorldRot = CFrame.identity,
                Active = false,
                Maid = Maid.new("Posing drag " .. jointName),
        }
end

--- Bone target setup. [Rule 5] the "BoneProxy" role exists precisely because
--- Bones (Attachment descendants) cannot be gizmo adornees.
local function beginBoneDrag(rigId, rig, target, boneName, mouse)
        local bone = _services.Rigs.GetBone(rigId, boneName)
        if bone == nil then
                logWarn("BeginJointDrag: no Bone '" .. boneName .. "' on the active rig")
                return nil
        end
        if mouse == nil then
                logWarn("BeginJointDrag: plugin mouse unavailable — bone drag needs it for ray-plane math")
                return nil
        end

        local world = nil
        local okWorld, errWorld = pcall(function()
                world = Util.GetBoneWorld(bone)
        end)
        if not okWorld or world == nil then
                logWarn("BeginJointDrag: cannot resolve the world transform of bone '"
                        .. boneName .. "': " .. tostring(errWorld))
                return nil
        end

        -- [Rule 5] proxy part + translation Handles, both GizmoManager-owned.
        local proxy = _services.Gizmos.AcquireProxy("BoneProxy")
        if proxy == nil then
                return nil
        end
        proxy.CFrame = world

        local handles = _services.Gizmos.GetHandles({ Adornee = proxy })
        if handles == nil then
                _services.Gizmos.ReleaseProxy("BoneProxy")
                return nil
        end

        local startPose = _services.Rigs.GetCurrentPose(rigId) or {}
        local startAnim = startPose[target] or CFrame.identity
        -- [Rule 3] bone.Transform deforms immediately in BOTH modes, and the
        -- drag writes animTransforms through Rigs:ApplyPose. Recover the
        -- animated-parent base as world * anim⁻¹ so translation deltas can be
        -- conjugated into anim space below.
        local worldBase = world * startAnim:Inverse()

        return {
                Kind = "Bone",
                RigId = rigId,
                Target = target,
                Proxy = proxy,
                ProxyRole = "BoneProxy",
                Handles = handles,
                Mouse = mouse,
                StartPose = startPose,
                StartAnim = startAnim,
                ProxyStart = world,
                WorldBase = worldBase,
                LastPlanePoint = nil,
                Active = false,
                Maid = Maid.new("Posing drag " .. boneName),
        }
end

--- Part target setup. [Rule 6] RegisterPart snapshots the rest CFrame exactly
--- once (the Stop/Unload restore path replays it); RigController composes
--- part.CFrame = rest * anim ([Rule 3] Edit-style absolute posing).
local function beginPartDrag(rigId, rig, target, partPath, mouse)
        local part = Util.GetInstance(partPath)
        if part == nil or not part:IsA("BasePart") then
                logWarn("BeginJointDrag: target part '" .. tostring(partPath) .. "' does not resolve to a BasePart")
                return nil
        end
        if mouse == nil then
                logWarn("BeginJointDrag: plugin mouse unavailable — part drag needs it for ray-plane math")
                return nil
        end

        local okReg, errReg = pcall(function()
                _services.Rigs.RegisterPart(rigId, part)
        end)
        if not okReg then
                logWarn("BeginJointDrag: RegisterPart failed: " .. tostring(errReg))
                return nil
        end
        local rest = _services.Rigs.GetPartRest(rigId, part)
        if rest == nil then
                logWarn("BeginJointDrag: part '" .. partPath .. "' has no rest snapshot")
                return nil
        end

        -- Parts ARE PVInstances and could be adorned directly, but routing the
        -- gizmo through the shared proxy keeps every FK session on one
        -- acquisition/release lifecycle ([Rule 5] hygiene).
        local proxy = _services.Gizmos.AcquireProxy("JointPivot")
        if proxy == nil then
                return nil
        end
        proxy.CFrame = part.CFrame

        local handles = _services.Gizmos.GetHandles({ Adornee = proxy })
        if handles == nil then
                _services.Gizmos.ReleaseProxy("JointPivot")
                return nil
        end

        local startPose = _services.Rigs.GetCurrentPose(rigId) or {}
        return {
                Kind = "Part",
                RigId = rigId,
                Target = target,
                Proxy = proxy,
                ProxyRole = "JointPivot",
                Handles = handles,
                Mouse = mouse,
                StartPose = startPose,
                -- RegisterPart just snapshotted the rest, so a first-time part
                -- reads anim = identity; previously registered parts keep
                -- their existing anim offset.
                StartAnim = startPose[target] or CFrame.identity,
                ProxyStart = part.CFrame,
                Rest = rest,
                LastPlanePoint = nil,
                Active = false,
                Maid = Maid.new("Posing drag " .. part.Name),
        }
end

-- ================================================= FK drag frame appliers

--- Rotate the motor joint about the world axis through its pivot.
--- ArcHandles.MouseArcDrag(axis, deltaAngle) feeds one increment at a time;
--- successive events may switch arcs, so the world rotation accumulates as a
--- running product instead of a single scalar angle.
--- [Rule 3] task shorthand "newAnim = deltaWorld * originalAnim" is exact
--- once the world rotation R is conjugated into the anim carrier frame:
---   pivotWorld = (Part0.CFrame * restC0) * anim   (Edit; Transform in Play)
--- so rotating the pivot about a world axis R through the pivot point maps to
---   anim' = (Q⁻¹ R Q) applied to anim's rotation, anim.Position preserved
--- with Q = pivotBase.Rotation. Recomputed from the drag-start anim each
--- frame — drift-free, no accumulated float error.
local function applyMotorRotation(drag, axisVec, deltaAngle)
        local rotInc = CFrame.fromAxisAngle(axisVec, deltaAngle)
        drag.WorldRot = rotInc * drag.WorldRot

        -- [Rule 5] the proxy stays PINNED at the pivot: orientation rotates in
        -- place so the arcs keep reading the same world position.
        drag.Proxy.CFrame = CFrame.new(drag.PivotPos) * rotInc * drag.Proxy.CFrame.Rotation

        local q = drag.PivotBase.Rotation
        local rotLocal = q:Inverse() * drag.WorldRot * q
        local anim = CFrame.new(drag.StartAnim.Position) * rotLocal * drag.StartAnim.Rotation
        -- [Rule 3] viewport follows every frame: Edit writes C0 = restC0 * anim
        -- (RigController), Play writes Transform. Snapshot is never touched.
        _services.Rigs.ApplyPose(drag.RigId, { [drag.Target] = anim })
end

--- Translate a Bone/Part target by the accumulated world delta.
---   Bone: world = worldBase * anim  =>  anim' = anim + (Qb⁻¹ · d)
---   Part: part.CFrame = rest * anim =>  anim' = anim + (Qr⁻¹ · d)
--- (pure world translation conjugated by the carrier frame's rotation; the
--- rotation part of anim is untouched). Also drift-free: computed from the
--- drag-start anim with the total delta each frame.
local function applyTranslation(drag, totalDelta)
        if totalDelta.Magnitude < 1e-8 then
                return
        end
        -- [Rule 5] the proxy mirrors the pointer exactly.
        drag.Proxy.CFrame = drag.ProxyStart + totalDelta

        local anim
        if drag.Kind == "Bone" then
                anim = drag.StartAnim + (drag.WorldBase.Rotation:Inverse() * totalDelta)
        else
                anim = drag.StartAnim + (drag.Rest.Rotation:Inverse() * totalDelta)
        end
        -- [Rule 3] bones deform via Transform in both modes; parts composite
        -- part.CFrame = rest * anim (rest snapshot is never rewritten).
        _services.Rigs.ApplyPose(drag.RigId, { [drag.Target] = anim })
end

-- ================================================= FK drag wiring (inputs)

local function connectRotationHandlers(drag)
        local arcs = drag.Arcs
        if arcs == nil then
                return
        end

        -- The drag only becomes live once an arc is actually grabbed.
        drag.Maid:GiveTask(arcs.MouseButton1Down:Connect(function(_axis)
                drag.Active = true
        end))

        -- Frozen contract: ArcHandles.MouseArcDrag(axis, deltaAngle). MouseDrag
        -- is only a fallback for Studio builds lacking MouseArcDrag.
        if arcs.MouseArcDrag ~= nil then
                drag.Maid:GiveTask(arcs.MouseArcDrag:Connect(function(axis, deltaAngle)
                        if not drag.Active then
                                return
                        end
                        local axisVec = axisVectorFromId(axis)
                        if axisVec == nil or type(deltaAngle) ~= "number" then
                                return
                        end
                        applyMotorRotation(drag, axisVec, deltaAngle)
                end))
        elseif arcs.MouseDrag ~= nil then
                drag.Maid:GiveTask(arcs.MouseDrag:Connect(function(axis, deltaAngle)
                        if not drag.Active then
                                return
                        end
                        local axisVec = axisVectorFromId(axis)
                        if axisVec == nil or type(deltaAngle) ~= "number" then
                                return
                        end
                        applyMotorRotation(drag, axisVec, deltaAngle)
                end))
        end
end

local function connectTranslationHandlers(drag)
        local handles = drag.Handles
        local mouse = drag.Mouse
        if handles == nil or mouse == nil then
                return
        end

        drag.Maid:GiveTask(handles.MouseButton1Down:Connect(function()
                drag.Active = true
                drag.LastPlanePoint = mouse.Hit.Position
        end))

        -- Free-plane drag: Handles.MouseDrag hands us the active plane normal;
        -- incremental ray-plane intersection moves the proxy jump-free
        -- (mirrors IKController's translation math).
        drag.Maid:GiveTask(handles.MouseDrag:Connect(function(_plane, planeNormal)
                if not drag.Active then
                        return
                end
                local point = rayPlaneIntersect(mouse.UnitRay, drag.Proxy.Position, planeNormal)
                if point == nil then
                        return
                end
                if drag.LastPlanePoint ~= nil then
                        drag.Proxy.CFrame = drag.Proxy.CFrame + (point - drag.LastPlanePoint)
                end
                drag.LastPlanePoint = point
                applyTranslation(drag, drag.Proxy.Position - drag.ProxyStart.Position)
        end))

        -- Axis-constrained drag along the grabbed handle axis.
        drag.Maid:GiveTask(handles.MouseAxisDrag:Connect(function(axis, _relative)
                if not drag.Active then
                        return
                end
                local axisVec = axisVectorFromId(axis)
                if axisVec == nil then
                        return
                end
                local hit = mouse.Hit.Position
                if drag.LastPlanePoint == nil then
                        drag.LastPlanePoint = hit
                end
                local delta = hit - drag.LastPlanePoint
                local along = axisVec * delta.Dot(axisVec)
                drag.Proxy.CFrame = drag.Proxy.CFrame + along
                drag.LastPlanePoint = hit
                applyTranslation(drag, drag.Proxy.Position - drag.ProxyStart.Position)
        end))
end

local function connectDragGuards(drag)
        -- Drag end detection lives in the 3D VIEWPORT: Handles/ArcHandles are
        -- Studio-owned viewport surfaces, so UserInputService is the legitimate
        -- channel here. Section 1 Rule 2 only reroutes WIDGET-surface input
        -- through Widget:BindInput — viewport gizmos are outside that scope
        -- (same approach as IKController; MouseButton1Up on the handles is
        -- unreliable across Studio builds, hence the global release watch).
        drag.Maid:GiveTask(UserInputService.InputEnded:Connect(function(input)
                if drag.Active and input.UserInputType == Enum.UserInputType.MouseButton1 then
                        drag.Active = false
                        Posing:EndJointDrag()
                end
        end))

        -- Rig unbound mid-drag (or the rebind/relink burst it triggers): tear
        -- the session down before proxy/handles adorn destroyed instances.
        local engine = _services.Engine
        if engine ~= nil and engine.RigsInvalidated ~= nil then
                drag.Maid:GiveTask(engine.RigsInvalidated:Connect(function()
                        Posing:EndJointDrag()
                end))
        end
end

-- ======================================================== IK delegation

--- IK mode: delegate the drag to IKController for the chain that owns this
--- joint (effector match first, then any joint of the chain). pcall-guarded
--- per the frozen contract; returns false so the caller may fall back to FK.
local function beginIKDelegatedDrag(rigId, rig, target, jointName)
        local ik = _services.IK
        if ik == nil then
                logWarn("BeginJointDrag: IK mode selected but services.IK is unavailable")
                return false
        end

        local chains = {}
        local okChains, listed = pcall(function()
                return ik.GetChains(rigId)
        end)
        if okChains and type(listed) == "table" then
                chains = listed
        end

        local chainIndex = nil
        for index, chain in ipairs(chains) do
                if chain.Effector == jointName then
                        chainIndex = index
                        break
                end
        end
        if chainIndex == nil then
                for index, chain in ipairs(chains) do
                        for _, joint in ipairs(chain.Joints or {}) do
                                if joint == jointName then
                                        chainIndex = index
                                        break
                                end
                        end
                        if chainIndex ~= nil then
                                break
                        end
                end
        end
        if chainIndex == nil then
                logWarn("BeginJointDrag: no IK chain owns '" .. jointName .. "' — using the FK pivot gizmo instead")
                return false
        end

        local ok, started, err = pcall(function()
                return ik:BeginDrag(rigId, chainIndex)
        end)
        if not ok or started ~= true then
                logWarn("BeginJointDrag: IK:BeginDrag declined (" .. tostring(err or started) .. ")")
                return false
        end

        _drag = {
                Delegated = true,
                RigId = rigId,
                Target = target,
                ChainIndex = chainIndex,
                Maid = Maid.new("Posing IK delegation"),
        }
        return true
end

-- ==================================================== public drag control

--- Begin a joint drag session for the active rig + joint.
--- * IK mode delegates to services.IK:BeginDrag for the matching chain.
--- * FK mode: Motor -> JointPivot proxy + ArcHandles (rotate about the pivot);
---   Bone -> BoneProxy proxy + Handles (translate); Part -> proxy + Handles
---   (translate part.CFrame = rest * anim). [Rule 5] throughout.
--- Returns true when a session is live.
function Posing:BeginJointDrag()
        if not servicesReady() then
                logWarn("BeginJointDrag: Rigs/Gizmos services are not initialised yet")
                return false
        end
        if _drag ~= nil then
                Posing:EndJointDrag() -- exactly one live session at a time
        end

        local rigId, rig, target, prefix, jointName = resolveDraggingTarget()
        if rigId == nil then
                return false
        end

        if _mode == "IK" and beginIKDelegatedDrag(rigId, rig, target, jointName) then
                return true
        end
        -- (IK fall-through: joints outside every chain stay FK-posable.)

        local mouse = nil
        if _pluginRef ~= nil then
                pcall(function()
                        mouse = _pluginRef:GetMouse()
                end)
        end

        local drag = nil
        if prefix == "M:" then
                drag = beginMotorDrag(rigId, rig, target, jointName, mouse)
        elseif prefix == "B:" then
                drag = beginBoneDrag(rigId, rig, target, jointName, mouse)
        else
                drag = beginPartDrag(rigId, rig, target, jointName, mouse)
        end
        if drag == nil then
                return false
        end

        _drag = drag

        if drag.Kind == "Motor" then
                connectRotationHandlers(drag)
        else
                connectTranslationHandlers(drag)
        end
        connectDragGuards(drag)
        return true
end

--- End the live drag session: release Gizmos ([Rule 5]) and commit ONE
--- coalesced undo command covering the whole gesture ([Rule 6], Busy-guarded).
function Posing:EndJointDrag()
        local drag = _drag
        if drag == nil then
                return
        end
        _drag = nil

        if drag.Delegated then
                -- IK owns its proxy/handles and its own undo commit ([Rule 5]
                -- lifecycle stays inside IKController).
                if _services ~= nil and _services.IK ~= nil then
                        pcall(function()
                                _services.IK:EndDrag()
                        end)
                end
                if drag.Maid ~= nil then
                        drag.Maid:Clean()
                end
                return
        end

        if drag.Maid ~= nil then
                drag.Maid:Clean()
        end

        -- [Rule 5] release in reverse acquisition order: handles first, then
        -- the proxy part — no orphaned adornments or proxy parts remain.
        if _services ~= nil and _services.Gizmos ~= nil then
                pcall(function()
                        _services.Gizmos.ReleaseHandles()
                end)
                pcall(function()
                        _services.Gizmos.ReleaseProxy(drag.ProxyRole)
                end)
        end

        if _services == nil or _services.Rigs == nil or drag.RigId == nil then
                return
        end

        local endPose = nil
        local okPose, pose = pcall(function()
                return _services.Rigs.GetCurrentPose(drag.RigId)
        end)
        if okPose then
                endPose = pose
        end
        local startPose = drag.StartPose or {}
        if endPose == nil then
                return
        end

        -- Changed-keys subset only: the undo command must not stomp joints the
        -- user posed in earlier, separate gestures.
        local changedKeys = {}
        for key, endValue in pairs(endPose) do
                local startValue = startPose[key]
                if startValue == nil or not Util.DeepEquals(startValue, endValue) then
                        table.insert(changedKeys, key)
                end
        end
        if #changedKeys == 0 then
                return
        end

        local engine = _services.Engine
        if engine == nil or engine.Undo == nil then
                return
        end

        local undoPose, redoPose = {}, {}
        for _, key in ipairs(changedKeys) do
                undoPose[key] = startPose[key] or CFrame.identity
                redoPose[key] = endPose[key]
        end

        -- Busy-guarded (matches Engine's pushUndo helper): never push while an
        -- Undo()/Redo() replay is running.
        if not engine.Undo.Busy then
                engine.Undo:Push({
                        Name = "Pose Joint",
                        Tag = "pose-joint",
                        CoalesceWindow = Config.DRAG_COALESCE_WINDOW,
                        Undo = function()
                                _services.Rigs.ApplyPose(drag.RigId, undoPose)
                        end,
                        Redo = function()
                                _services.Rigs.ApplyPose(drag.RigId, redoPose)
                        end,
                })
        end
end

return Posing
