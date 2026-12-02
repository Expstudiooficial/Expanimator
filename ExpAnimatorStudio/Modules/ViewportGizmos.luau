--!strict
-- ExpAnimator Studio — ViewportGizmos: CoreGui gizmos, proxy part, IK handles, onion, cinema, motion path
--
-- How the gizmo works:
--   * An invisible, non-archivable proxy part sits on the bound joint pivot
--     (or on the bound part / model pivot).
--   * Studio Handles (move) / ArcHandles (rotate) are adorned to that proxy.
--   * World axis  -> proxy has no rotation, handles align to the world.
--     Local axis  -> proxy copies the pivot rotation.
--   * Every drag is computed from the values captured on MouseButton1Down, so
--     there is no drift, and the result is pushed through
--     TimelineEngine:NotifyTransform (auto-key aware).
local RigController = require(script.Parent.RigController)

local CoreGui = game:GetService("CoreGui")
local RunService = game:GetService("RunService")

local ViewportGizmos = {}
local Ctx = nil
local TimelineEngine = nil
local Plugin = nil

local proxyPart: BasePart? = nil
local handles: Handles? = nil
local arcHandles: ArcHandles? = nil
local ikHandle: SphereHandleAdornment? = nil
local poleHandle: SphereHandleAdornment? = nil
local jointMarker: SphereHandleAdornment? = nil
local motionPath: WireframeHandleAdornment? = nil
local onionFolder: Folder? = nil
local cinemaGui: ScreenGui? = nil
local boundTrack = nil
local boundJoint = nil
local toolMode = "Rotate"
local axisWorld = false
local snapping = { Rot = 0, Move = 0 }
local dragState = nil
local cinemaVals = { Letterbox = 0, Vignette = 0, Fade = 0 }
local onionConfig = { Count = 3, Opacity = 0.5 }
local motionPathVisible = false
local connections = {}
local bindListeners = {}
local forceHidden = false

local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

local function GetProxy()
	if proxyPart and proxyPart.Parent then
		return proxyPart
	end
	local p = Instance.new("Part")
	p.Name = "ExpAnimatorProxy"
	p.Size = Vector3.new(1.5, 1.5, 1.5)
	p.Transparency = 1
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Anchored = true
	p.Archivable = false
	p.Locked = true
	p:SetAttribute("ExpAnimatorNonselectable", true)
	-- lives in the Camera: never saved, never clickable in the Explorer
	p.Parent = workspace.CurrentCamera or workspace.Terrain
	proxyPart = p
	return p
end

local AXIS_VECTORS = {
	[Enum.Axis.X] = Vector3.xAxis,
	[Enum.Axis.Y] = Vector3.yAxis,
	[Enum.Axis.Z] = Vector3.zAxis,
}

-- forward declarations
local StartDrag
local EndDrag

local function EnsureHandles()
	local proxy = GetProxy()
	if not (handles and handles.Parent) then
		handles = Instance.new("Handles")
		handles.Name = "ExpAnimatorHandles"
		handles.Color3 = Color3.fromRGB(255, 170, 60)
		handles.Style = Enum.HandlesStyle.Movement
		handles.Visible = false
		handles.MouseButton1Down:Connect(function()
			StartDrag()
		end)
		handles.MouseDrag:Connect(function(face, distance)
			if dragState and dragState.DragMove then
				dragState.DragMove(Vector3.FromNormalId(face), distance)
			end
		end)
		handles.MouseButton1Up:Connect(function()
			EndDrag()
		end)
		handles.Parent = CoreGui
	end
	handles.Adornee = proxy
	if not (arcHandles and arcHandles.Parent) then
		arcHandles = Instance.new("ArcHandles")
		arcHandles.Name = "ExpAnimatorArcHandles"
		arcHandles.Visible = false
		arcHandles.MouseButton1Down:Connect(function()
			StartDrag()
		end)
		arcHandles.MouseDrag:Connect(function(axis, angle)
			if dragState and dragState.DragRotate then
				dragState.DragRotate(AXIS_VECTORS[axis] or Vector3.yAxis, angle)
			end
		end)
		arcHandles.MouseButton1Up:Connect(function()
			EndDrag()
		end)
		arcHandles.Parent = CoreGui
	end
	arcHandles.Adornee = proxy
	if not (jointMarker and jointMarker.Parent) then
		jointMarker = Instance.new("SphereHandleAdornment")
		jointMarker.Name = "ExpAnimatorJointMarker"
		jointMarker.Radius = 0.18
		jointMarker.Color3 = Color3.fromRGB(56, 189, 248)
		jointMarker.AlwaysOnTop = true
		jointMarker.ZIndex = 3
		jointMarker.Transparency = 0.1
		jointMarker.Visible = false
		jointMarker.Parent = CoreGui
	end
	jointMarker.Adornee = proxy
	return handles, arcHandles
end

function ViewportGizmos:Init(pluginRef, ctx, deps)
	Plugin = pluginRef
	Ctx = ctx
	TimelineEngine = deps and deps.TimelineEngine or nil
end

-- listeners get (track, jointName) whenever the gizmo binding / mode changes
function ViewportGizmos.OnBindChanged(fn)
	table.insert(bindListeners, fn)
end

local function FireBind()
	for _, fn in ipairs(bindListeners) do
		pcall(fn, boundTrack, boundJoint)
	end
end

function ViewportGizmos.SetToolMode(mode)
	toolMode = mode
	ViewportGizmos.UpdateVisibility()
	FireBind()
end

function ViewportGizmos.GetToolMode()
	return toolMode
end

function ViewportGizmos.SetAxisSpace(world)
	axisWorld = world == true
	ViewportGizmos.Update()
	FireBind()
end

function ViewportGizmos.GetAxisSpace()
	return axisWorld
end

function ViewportGizmos.SetSnapping(cfg)
	for k, v in pairs(cfg or {}) do
		snapping[k] = v
	end
end

function ViewportGizmos.GetSnapping()
	return snapping
end

-- =====================================================================
-- Bind / Unbind
-- =====================================================================
function ViewportGizmos.BindTrack(track, jointName)
	boundTrack = track
	boundJoint = jointName
	forceHidden = false
	ViewportGizmos.UpdateVisibility()
	FireBind()
end

function ViewportGizmos.Unbind()
	boundTrack = nil
	boundJoint = nil
	dragState = nil
	ViewportGizmos.UpdateVisibility()
	FireBind()
end

function ViewportGizmos.GetBound()
	return boundTrack, boundJoint
end

function ViewportGizmos.ToggleVisible()
	forceHidden = not forceHidden
	ViewportGizmos.UpdateVisibility()
	Notify(forceHidden and "Gizmo hidden (Shift+H to show)" or "Gizmo visible", "ok")
end

local function GetBoundPart()
	if not boundTrack then
		return nil
	end
	if boundTrack.Kind == "Rig" and boundJoint and boundTrack.Target and TimelineEngine then
		local rig = TimelineEngine:EnsureRig(boundTrack.Target)
		local entry = rig and rig.Joints[boundJoint]
		return entry and entry.Motor and entry.Motor.Part1 or nil
	end
	local t = boundTrack.Target
	if t and t:IsA("BasePart") then
		return t
	end
	return nil
end

-- Compute the world pivot for the current bind
local function GetBindPivot()
	if not boundTrack then
		return nil
	end
	if boundTrack.Kind == "Rig" and boundJoint and boundTrack.Target then
		local rig = TimelineEngine and TimelineEngine:EnsureRig(boundTrack.Target)
		if rig then
			local entry = rig.Joints[boundJoint] or rig.Bones[boundJoint]
			if entry and entry.Motor then
				return RigController.GetJointWorldPivot(entry)
			elseif entry and entry.Bone then
				return RigController.GetBoneWorldCF(entry)
			end
		end
		return nil
	end
	local target = boundTrack.Target
	if target and target.Parent then
		if target:IsA("BasePart") then
			return target.CFrame
		elseif target:IsA("Model") then
			return target:GetPivot()
		elseif target:IsA("Camera") then
			return target.CFrame
		end
	end
	return nil
end

function ViewportGizmos.UpdateVisibility()
	local h, ah = EnsureHandles()
	local hasPivot = GetBindPivot() ~= nil
	local active = boundTrack ~= nil and hasPivot and not forceHidden and toolMode ~= "Select"
	h.Visible = active and (toolMode == "Move" or toolMode == "IK")
	h.Color3 = toolMode == "IK" and Color3.fromRGB(255, 90, 90) or Color3.fromRGB(255, 170, 60)
	ah.Visible = active and toolMode == "Rotate"
	if jointMarker then
		jointMarker.Visible = boundTrack ~= nil and hasPivot and not forceHidden
	end
	-- size the proxy so the handles are a usable size for the bound limb
	local part = GetBoundPart()
	local proxy = GetProxy()
	if part then
		local m = math.max(part.Size.X, part.Size.Y, part.Size.Z)
		local s = math.clamp(m * 0.8, 1, 6)
		proxy.Size = Vector3.new(s, s, s)
	elseif boundTrack and boundTrack.Target and boundTrack.Target:IsA("Model") then
		local okSize, size = pcall(function()
			return boundTrack.Target:GetExtentsSize()
		end)
		local m = okSize and math.max(size.X, size.Y, size.Z) or 2
		local s = math.clamp(m * 0.6, 1.5, 12)
		proxy.Size = Vector3.new(s, s, s)
	end
	ViewportGizmos.Update()
end

-- Apply a new world pivot to the bound object. commit=true on mouse release.
local function ApplyPivot(worldCFrame, commit)
	if not (boundTrack and TimelineEngine) then
		return
	end
	local engine = TimelineEngine
	if boundTrack.Kind == "Rig" and boundJoint and boundTrack.Target then
		local rig = engine:EnsureRig(boundTrack.Target)
		if rig then
			local entry = rig.Joints[boundJoint]
			if entry and entry.Motor then
				local t = RigController.ComputeJointTransformFromPivot(entry, worldCFrame)
				engine:NotifyTransform(boundTrack.Id, boundJoint, t, commit)
				return
			end
			local boneEntry = rig.Bones[boundJoint]
			if boneEntry and boneEntry.Bone then
				local bone = boneEntry.Bone
				local ok, t = pcall(function()
					-- TransformedWorldCFrame = parentWorld * bone.CFrame * Transform
					local base = bone.TransformedWorldCFrame * bone.Transform:Inverse()
					return base:Inverse() * worldCFrame
				end)
				if ok and t then
					engine:NotifyTransform(boundTrack.Id, boundJoint, t, commit)
				end
				return
			end
		end
		return
	end
	local target = boundTrack.Target
	if target and target.Parent then
		if target:IsA("Model") then
			target:PivotTo(worldCFrame)
		elseif target:IsA("BasePart") or target:IsA("Camera") then
			target.CFrame = worldCFrame
		end
		if boundTrack.Channels and boundTrack.Channels.CFrame then
			engine:NotifyTransform(boundTrack.Id, "CFrame", worldCFrame, commit)
		end
	end
end

-- =====================================================================
-- Drag
-- =====================================================================
local function ResolveIKChainFor(rig)
	-- lower = bound joint, upper = the joint that drives lower's Part0.
	-- If the bound part is a leaf (hand / foot) shift the chain up one level so
	-- clicking a hand bends shoulder + elbow.
	local function parentOf(name)
		local j = rig.Joints[name]
		if not (j and j.Motor) then
			return nil
		end
		for otherName, other in pairs(rig.Joints) do
			if other.Motor and other.Motor.Part1 == j.Motor.Part0 then
				return otherName
			end
		end
		return nil
	end
	local function hasChild(name)
		local j = rig.Joints[name]
		for _, other in pairs(rig.Joints) do
			if j and j.Motor and other.Motor and other.Motor.Part0 == j.Motor.Part1 then
				return true
			end
		end
		return false
	end
	if not (boundJoint and rig.Joints[boundJoint]) then
		return nil, nil
	end
	local lower = boundJoint
	local upper = parentOf(lower)
	if upper and not hasChild(lower) then
		local up2 = parentOf(upper)
		if up2 and parentOf(up2) then
			lower, upper = upper, up2
		end
	end
	if not upper then
		return nil, nil
	end
	return upper, lower
end

local function SnapAngle(angle)
	if snapping.Rot and snapping.Rot > 0 then
		return math.rad(math.floor(math.deg(angle) / snapping.Rot + 0.5) * snapping.Rot)
	end
	return angle
end

local function SnapDistance(d)
	if snapping.Move and snapping.Move > 0 then
		return math.floor(d / snapping.Move + 0.5) * snapping.Move
	end
	return d
end

local function LimbTip(rig, jointName)
	local entry = rig.Joints[jointName]
	local part = entry.Motor.Part1
	local pivot = RigController.GetJointWorldPivot(entry).Position
	local c, half = part.CFrame, part.Size / 2
	local best, bestD = c.Position, -1
	for _, v in ipairs({ Vector3.new(0, -half.Y, 0), Vector3.new(0, half.Y, 0) }) do
		local p = c * v
		local d = (p - pivot).Magnitude
		if d > bestD then
			best, bestD = p, d
		end
	end
	return best
end

StartDrag = function()
	if not (boundTrack and TimelineEngine) then
		return
	end
	local startPivot = GetBindPivot()
	if not startPivot then
		return
	end
	local proxy = GetProxy()
	local frame = proxy.CFrame -- the space the handle axes live in
	TimelineEngine:PushUndo("Gizmo")
	local state = {
		StartPivot = startPivot,
		Frame = frame,
		Last = nil,
		IKStart = nil,
		IKPose = nil,
	}
	state.DragRotate = function(axisVector, angle)
		local a = SnapAngle(angle)
		local rot = frame.Rotation * CFrame.fromAxisAngle(axisVector, a) * frame.Rotation:Inverse()
		local newPivot = CFrame.new(startPivot.Position) * rot * startPivot.Rotation
		state.Last = newPivot
		ApplyPivot(newPivot, false)
	end
	state.DragMove = function(dirVector, distance)
		local d = SnapDistance(distance)
		local worldDelta = frame.Rotation * (dirVector * d)
		if toolMode == "IK" and boundTrack.Kind == "Rig" then
			local rig = TimelineEngine:EnsureRig(boundTrack.Target)
			if not rig then
				return
			end
			local upper, lower = ResolveIKChainFor(rig)
			if not upper then
				return
			end
			if not state.IKStart then
				state.IKStart = LimbTip(rig, lower)
			end
			local poseMap = RigController.ApplyTwoBoneIK(rig, upper, lower, state.IKStart + worldDelta, nil)
			if poseMap then
				state.IKPose = poseMap
			end
			return
		end
		local newPivot = startPivot + worldDelta
		state.Last = newPivot
		ApplyPivot(newPivot, false)
		ViewportGizmos.Update()
	end
	dragState = state
end

EndDrag = function()
	local state = dragState
	dragState = nil
	if not (state and boundTrack and TimelineEngine) then
		return
	end
	if state.IKPose then
		for jointName, t in pairs(state.IKPose) do
			TimelineEngine:NotifyTransform(boundTrack.Id, jointName, t, true)
		end
	elseif state.Last then
		ApplyPivot(state.Last, true)
	end
	pcall(function()
		game:GetService("ChangeHistoryService"):SetWaypoint("ExpAnimator Pose")
	end)
	ViewportGizmos.Update()
end

-- legacy entry point (kept for callers / hotkeys)
function ViewportGizmos.ApplyIK(targetWorld)
	if not (boundTrack and boundTrack.Kind == "Rig" and boundTrack.Target and TimelineEngine) then
		return
	end
	local rig = TimelineEngine:EnsureRig(boundTrack.Target)
	if not rig then
		return
	end
	local upper, lower = ResolveIKChainFor(rig)
	if not upper then
		Notify("Bind a limb joint first (click a limb)", "warn")
		return
	end
	TimelineEngine:PushUndo("IK Pose")
	local poseMap = RigController.ApplyTwoBoneIK(rig, upper, lower, targetWorld, nil)
	if poseMap then
		for jointName, t in pairs(poseMap) do
			TimelineEngine:NotifyTransform(boundTrack.Id, jointName, t, true)
		end
	end
end

function ViewportGizmos.ResolveIKChain(rig)
	return ResolveIKChainFor(rig)
end

function ViewportGizmos.PickUnderMouse()
	if not Plugin then
		return nil
	end
	local mouse = Plugin:GetMouse()
	local target = mouse.Target
	if target == nil or target == workspace.Terrain then
		return nil
	end
	if target:GetAttribute("ExpAnimatorNonselectable") then
		return nil
	end
	return target
end

function ViewportGizmos.Update()
	-- keep the proxy on the bound pivot; while dragging only its position
	-- follows (the drag math uses the frame captured at mouse-down)
	local pivot = GetBindPivot()
	local proxy = GetProxy()
	if pivot then
		if dragState then
			proxy.CFrame = CFrame.new(pivot.Position) * dragState.Frame.Rotation
		else
			proxy.CFrame = axisWorld and CFrame.new(pivot.Position) or pivot
		end
	end
	if motionPath and not dragState then
		pcall(function()
			ViewportGizmos.ToggleMotionPath(motionPathVisible, true)
		end)
	end
end

function ViewportGizmos.IsDragging()
	return dragState ~= nil
end

-- =====================================================================
-- Motion path
-- =====================================================================
local function CatmullPoint(p0, p1, p2, p3, t)
	local t2 = t * t
	local t3 = t2 * t
	return 0.5 * ((2 * p1) + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
end

function ViewportGizmos.ToggleMotionPath(on, keep)
	motionPathVisible = if keep ~= nil then (on == true) else (not motionPathVisible)
	if motionPathVisible then
		if not motionPath then
			motionPath = Instance.new("WireframeHandleAdornment")
			motionPath.Name = "ExpAnimatorMotionPath"
			motionPath.Color3 = Color3.fromRGB(255, 200, 60)
			motionPath.Transparency = 0.2
			motionPath.AlwaysOnTop = true
			motionPath.ZIndex = -1 -- AlwaysOnTop adornments need negative ZIndex
			motionPath.Adornee = workspace.Terrain
			motionPath.Parent = workspace.Terrain
		end
		local points = {}
		if TimelineEngine then
			local sel = TimelineEngine:GetSelection()
			for _, track in ipairs(TimelineEngine:GetTracks()) do
				for channelName, channel in pairs(track.Channels) do
					local hasSel = false
					for _, key in ipairs(channel.Keys) do
						if sel[track.Id .. "|" .. channelName .. "|" .. key.Id] then
							hasSel = true
							break
						end
					end
					if hasSel and #channel.Keys >= 2 and typeof(channel.Keys[1].Value) == "CFrame" then
						local worldCFs = {}
						for _, key in ipairs(channel.Keys) do
							table.insert(worldCFs, key.Value)
						end
						for i = 2, #worldCFs do
							local p0 = worldCFs[math.max(1, i - 2)].Position
							local p1 = worldCFs[i - 1].Position
							local p2 = worldCFs[i].Position
							local p3 = worldCFs[math.min(#worldCFs, i + 1)].Position
							for s = 0, 7 do
								table.insert(points, CatmullPoint(p0, p1, p2, p3, s / 8))
							end
						end
					end
				end
			end
		end
		motionPath:Clear()
		for i = 2, #points do
			motionPath:AddLine(points[i - 1], points[i])
		end
		motionPath.Visible = true
	elseif motionPath then
		motionPath.Visible = false
		motionPath:Clear()
	end
end

-- =====================================================================
-- Onion skin
-- =====================================================================
local function TintClone(model, tint, opacity)
	if not model:IsA("Model") then
		return nil
	end
	local ok, clone = pcall(function()
		return model:Clone()
	end)
	if not ok or not clone then
		return nil
	end
	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Color = tint
			d.Transparency = 1 - opacity
			d.Massless = true
			d.Material = Enum.Material.Neon
		elseif d:IsA("Script") or d:IsA("LocalScript") then
			d:Destroy()
		end
	end
	clone.Name = "ExpAnimatorOnionClone"
	clone.Archivable = false
	return clone
end

function ViewportGizmos.ToggleOnion(on)
	if on then
		if not onionFolder then
			onionFolder = Instance.new("Folder")
			onionFolder.Name = "ExpAnimatorOnion"
			onionFolder.Parent = workspace.Terrain
		end
		ViewportGizmos.StampOnion()
	else
		ViewportGizmos.ClearOnion()
	end
end

function ViewportGizmos.SetOnionConfig(cfg)
	for k, v in pairs(cfg or {}) do
		onionConfig[k] = v
	end
end

function ViewportGizmos.StampOnion()
	ViewportGizmos.ClearOnion()
	if not (TimelineEngine and onionFolder) then
		return
	end
	local project = TimelineEngine:GetProject()
	local frame = TimelineEngine:GetFrame()
	for _, track in ipairs(TimelineEngine:GetTracks()) do
		if track.Kind == "Rig" and track.Target and track.Target:IsA("Model") then
			for i = 1, onionConfig.Count do
				local pastFrame = frame - i
				local futureFrame = frame + i
				if pastFrame >= 0 then
					TimelineEngine:EvaluateAtFrame(pastFrame)
					local clone = TintClone(track.Target, Color3.fromRGB(255, 60, 60), onionConfig.Opacity)
					if clone then
						clone.Parent = onionFolder
					end
				end
				if futureFrame <= project.TotalFrames then
					TimelineEngine:EvaluateAtFrame(futureFrame)
					local clone = TintClone(track.Target, Color3.fromRGB(60, 255, 90), onionConfig.Opacity)
					if clone then
						clone.Parent = onionFolder
					end
				end
			end
			TimelineEngine:EvaluateAtFrame(frame)
		end
	end
end

function ViewportGizmos.ClearOnion()
	if onionFolder then
		onionFolder:ClearAllChildren()
	end
end

-- =====================================================================
-- Cinema HUD (CoreGui ScreenGui)
-- =====================================================================
local function EnsureCinemaGui()
	if cinemaGui and cinemaGui.Parent then
		return cinemaGui
	end
	cinemaGui = Instance.new("ScreenGui")
	cinemaGui.Name = "ExpAnimatorCinema"
	cinemaGui.IgnoreGuiInset = true
	cinemaGui.ResetOnSpawn = false
	cinemaGui.DisplayOrder = 9999
	cinemaGui.Parent = CoreGui
	return cinemaGui
end

function ViewportGizmos.ShowCinema(letterbox, vignette, fade)
	if letterbox ~= nil then
		cinemaVals.Letterbox = letterbox
	end
	if vignette ~= nil then
		cinemaVals.Vignette = vignette
	end
	if fade ~= nil then
		cinemaVals.Fade = fade
	end
	local gui = EnsureCinemaGui()
	gui:ClearAllChildren()
	local vp = gui.AbsoluteSize
	if vp.X <= 0 then
		vp = Vector2.new(1280, 720)
	end
	local barHeight = math.floor(cinemaVals.Letterbox * 0.12 * vp.Y)
	if barHeight > 0 then
		local top = Instance.new("Frame")
		top.Name = "BarTop"
		top.Size = UDim2.new(1, 0, 0, barHeight)
		top.Position = UDim2.new(0, 0, 0, 0)
		top.BackgroundColor3 = Color3.new(0, 0, 0)
		top.BorderSizePixel = 0
		top.ZIndex = 5
		top.Parent = gui
		local bottom = top:Clone()
		bottom.Name = "BarBottom"
		bottom.Position = UDim2.new(0, 0, 1, -barHeight)
		bottom.Parent = gui
	end
	if cinemaVals.Vignette > 0 then
		local edges = {
			{ UDim2.new(1, 0, 0, math.floor(vp.Y * 0.25 * cinemaVals.Vignette)), UDim2.new(0, 0, 0, 0), Vector2.new(0.5, 0) },
			{ UDim2.new(1, 0, 0, math.floor(vp.Y * 0.25 * cinemaVals.Vignette)), UDim2.new(0, 0, 1, -math.floor(vp.Y * 0.25 * cinemaVals.Vignette)), Vector2.new(0.5, 1) },
		}
		for _, edge in ipairs(edges) do
			local f = Instance.new("Frame")
			f.Size = edge[1]
			f.Position = edge[2]
			f.BackgroundColor3 = Color3.new(0, 0, 0)
			f.BorderSizePixel = 0
			f.ZIndex = 4
			local g = Instance.new("UIGradient")
			g.Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 0),
				NumberSequenceKeypoint.new(1, 1),
			})
			g.Rotation = edge[3].Y == 0 and 90 or -90
			g.Parent = f
			f.Parent = gui
		end
	end
	if cinemaVals.Fade > 0 then
		local f = Instance.new("Frame")
		f.Size = UDim2.new(1, 0, 1, 0)
		f.BackgroundColor3 = Color3.new(0, 0, 0)
		f.BorderSizePixel = 0
		f.ZIndex = 6
		f.Transparency = math.clamp(1 - cinemaVals.Fade, 0, 1)
		f.Parent = gui
	end
end

-- =====================================================================
-- Subtitle HUD
-- =====================================================================
function ViewportGizmos.ShowSubtitle(props, progress)
	if not props or not props.Text or props.Text == "" then
		if cinemaGui then
			local sub = cinemaGui:FindFirstChild("Subtitle")
			if sub then
				sub:Destroy()
			end
		end
		return
	end
	local gui = EnsureCinemaGui()
	local sub = gui:FindFirstChild("Subtitle")
	if not sub then
		sub = Instance.new("TextLabel")
		sub.Name = "Subtitle"
		sub.AnchorPoint = Vector2.new(0.5, 0.5)
		sub.BackgroundTransparency = 1
		sub.Size = UDim2.new(0.8, 0, 0, 60)
		sub.Parent = gui
		local stroke = Instance.new("UIStroke")
		stroke.Thickness = 2
		stroke.Parent = sub
	end
	local text = tostring(props.Text)
	local visibleChars = math.floor(#text * math.clamp(progress or 1, 0, 1))
	sub.Text = string.sub(text, 1, visibleChars)
	sub.Font = Enum.Font[props.Font or "Gotham"]
	if props.TextColor then
		sub.TextColor3 = Color3.new(props.TextColor[1] or 1, props.TextColor[2] or 1, props.TextColor[3] or 1)
	end
	if props.StrokeColor then
		sub.UIStroke.Color = Color3.new(props.StrokeColor[1] or 0, props.StrokeColor[2] or 0, props.StrokeColor[3] or 0)
	end
	sub.TextSize = props.TextSize or 24
	sub.Position = UDim2.new(0.5, 0, 1, -(props.YOffset or 60))
	sub.TextXAlignment = props.Align == "Left" and Enum.TextXAlignment.Left
		or (props.Align == "Right" and Enum.TextXAlignment.Right or Enum.TextXAlignment.Center)
	sub.ZIndex = 7
end

-- =====================================================================
-- Camera frustum preview
-- =====================================================================
local frustum = nil

function ViewportGizmos.DrawCameraFrustum(cam)
	ViewportGizmos.ToggleFrustum(not (frustum and frustum.Visible), cam)
end

function ViewportGizmos.ToggleFrustum(on, cam)
	if on then
		if not frustum then
			frustum = Instance.new("WireframeHandleAdornment")
			frustum.Name = "ExpAnimatorFrustum"
			frustum.Color3 = Color3.fromRGB(80, 180, 255)
			frustum.Transparency = 0.2
			frustum.AlwaysOnTop = true
			frustum.ZIndex = -1
			frustum.Adornee = workspace.Terrain
			frustum.Parent = workspace.Terrain
		end
		local source = cam or workspace.CurrentCamera
		if source then
			local cf = source.CFrame
			local fov = math.rad(source.FieldOfView)
			local aspect = 16 / 9
			local dist = 12
			local halfH = math.tan(fov / 2) * dist
			local halfW = halfH * aspect
			-- near corners at dist, small; project from camera position
			local corners = {
				cf * CFrame.new(-halfW, halfH, -dist),
				cf * CFrame.new(halfW, halfH, -dist),
				cf * CFrame.new(halfW, -halfH, -dist),
				cf * CFrame.new(-halfW, -halfH, -dist),
			}
			frustum:Clear()
			frustum:AddLine(cf.Position, corners[1].Position)
			frustum:AddLine(cf.Position, corners[2].Position)
			frustum:AddLine(cf.Position, corners[3].Position)
			frustum:AddLine(cf.Position, corners[4].Position)
			for i = 1, 4 do
				frustum:AddLine(corners[i].Position, corners[(i % 4) + 1].Position)
			end
			frustum.Visible = true
		end
	elseif frustum then
		frustum.Visible = false
		frustum:Clear()
	end
end

-- =====================================================================
-- Limb picking (Moon-style): while a pose tool is active the plugin owns
-- the viewport mouse, so clicking a limb picks THAT limb instead of Studio
-- selecting the whole character model.
-- =====================================================================
local pickActive = false
local pickConns = {}
local hoverBox: SelectionBox? = nil
local pickResolver = nil -- function(part) -> (track, jointName) | nil
local pickListeners = {}

function ViewportGizmos.SetPickResolver(fn)
	pickResolver = fn
end

function ViewportGizmos.OnPick(fn)
	table.insert(pickListeners, fn)
end

local function EnsureHoverBox()
	if hoverBox and hoverBox.Parent then
		return hoverBox
	end
	local b = Instance.new("SelectionBox")
	b.Name = "ExpAnimatorHover"
	b.LineThickness = 0.03
	b.Color3 = Color3.fromRGB(56, 189, 248)
	b.SurfaceColor3 = Color3.fromRGB(56, 189, 248)
	b.SurfaceTransparency = 0.85
	b.Visible = false
	b.Parent = CoreGui
	hoverBox = b
	return b
end

local function DisconnectPick()
	for _, c in ipairs(pickConns) do
		pcall(function()
			c:Disconnect()
		end)
	end
	pickConns = {}
	if hoverBox then
		hoverBox.Visible = false
		hoverBox.Adornee = nil
	end
end

function ViewportGizmos.IsPicking()
	return pickActive
end

function ViewportGizmos.SetPicking(on)
	if not Plugin then
		return
	end
	if on == pickActive then
		return
	end
	pickActive = on
	DisconnectPick()
	if not on then
		pcall(function()
			Plugin:Deactivate()
		end)
		FireBind()
		return
	end
	local ok = pcall(function()
		Plugin:Activate(true)
	end)
	if not ok then
		pickActive = false
		FireBind()
		return
	end
	local mouse = Plugin:GetMouse()
	local box = EnsureHoverBox()
	pcall(function()
		mouse.TargetFilter = GetProxy()
	end)
	table.insert(pickConns, mouse.Move:Connect(function()
		if dragState then
			box.Visible = false
			return
		end
		local target = mouse.Target
		local track, joint = nil, nil
		if target and pickResolver then
			track, joint = pickResolver(target, mouse.Hit and mouse.Hit.Position or nil)
		end
		if track then
			box.Adornee = target
			box.Visible = true
		else
			box.Visible = false
			box.Adornee = nil
		end
	end))
	table.insert(pickConns, mouse.Button1Down:Connect(function()
		local target = mouse.Target
		local hitPos = mouse.Hit and mouse.Hit.Position or nil
		-- a click on a gizmo handle starts a drag in the same frame; give it
		-- priority over picking whatever is behind the handle
		task.defer(function()
			if dragState then
				return
			end
			local track, joint = nil, nil
			if target and pickResolver then
				track, joint = pickResolver(target, hitPos)
			end
			for _, fn in ipairs(pickListeners) do
				pcall(fn, target, track, joint)
			end
		end)
	end))
	FireBind()
end

-- Studio took the mouse back (user picked a Studio tool)
function ViewportGizmos.OnDeactivated()
	if pickActive then
		pickActive = false
		DisconnectPick()
		FireBind()
	end
end

-- =====================================================================
-- Cleanup
-- =====================================================================
function ViewportGizmos.Cleanup()
	DisconnectPick()
	if hoverBox then
		pcall(function()
			hoverBox:Destroy()
		end)
		hoverBox = nil
	end
	pickActive = false
	for _, c in ipairs(connections) do
		pcall(function()
			c:Disconnect()
		end)
	end
	connections = {}
	for _, inst in ipairs({ handles, arcHandles, ikHandle, poleHandle, jointMarker, motionPath, frustum }) do
		if inst then
			pcall(function()
				inst:Destroy()
			end)
		end
	end
	handles, arcHandles, ikHandle, poleHandle, jointMarker, motionPath, frustum = nil, nil, nil, nil, nil, nil, nil
	if onionFolder then
		pcall(function()
			onionFolder:Destroy()
		end)
		onionFolder = nil
	end
	if cinemaGui then
		pcall(function()
			cinemaGui:Destroy()
		end)
		cinemaGui = nil
	end
	if proxyPart then
		pcall(function()
			proxyPart:Destroy()
		end)
		proxyPart = nil
	end
end

return ViewportGizmos