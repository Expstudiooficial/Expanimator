--!strict
-- ExpAnimator Studio — CurveEditorUI: graph editor for the active channel
local UIBuilder = require(script.Parent.UIBuilder)
local Constants = require(script.Parent.Constants)
local Interpolation = require(script.Parent.Interpolation)

local CurveEditorUI = {}
local Ctx = nil
local TimelineEngine = nil
local ParentFrame = nil

local view = { startFrame = 0, pxPerFrame = 6, minY = 0, maxY = 1 }
local shownTrackId = nil
local shownChannel = nil
local canvas = nil
local toolbar = nil
local dragKey = nil
local dragTangent = nil
local curveBound = nil

local function Notify(msg, kind)
	if Ctx and Ctx.Notify then
		Ctx.Notify(msg, kind)
	end
end

function CurveEditorUI:Init(pluginRef, ctx, deps)
	Ctx = ctx
	TimelineEngine = deps and deps.TimelineEngine or nil
	ParentFrame = deps and deps.parentFrame or nil
	if ParentFrame then
		CurveEditorUI:_BindInputs()
	end
end

function CurveEditorUI:SetParentFrame(frame)
	ParentFrame = frame
	if ParentFrame then
		CurveEditorUI:_BindInputs()
	end
end

function CurveEditorUI:_BindInputs()
	if not ParentFrame or curveBound then
		return
	end
	curveBound = true
	ParentFrame.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			CurveEditorUI._BeginDrag(input.Position.X, input.Position.Y)
		end
	end)
	ParentFrame.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			CurveEditorUI._DragMove(input.Position.X, input.Position.Y)
		end
	end)
	ParentFrame.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			CurveEditorUI._DragEnd()
		end
	end)
	ParentFrame.MouseWheelForward:Connect(function()
		local center = view.startFrame + ParentFrame.AbsoluteSize.X / view.pxPerFrame / 2
		view.pxPerFrame = math.clamp(view.pxPerFrame * 1.15, 0.5, 120)
		CurveEditorUI.Refresh()
	end)
	ParentFrame.MouseWheelBackward:Connect(function()
		view.pxPerFrame = math.clamp(view.pxPerFrame / 1.15, 0.5, 120)
		CurveEditorUI.Refresh()
	end)
end

function CurveEditorUI:Show(trackId, channelName)
	shownTrackId = trackId
	shownChannel = channelName
	if ParentFrame then
		ParentFrame.Visible = true
	end
	if toolbar then
		toolbar.Visible = true
	end
	if canvas then
		canvas:Destroy()
		canvas = nil
	end
	CurveEditorUI.Refresh()
end

function CurveEditorUI.Hide()
	shownTrackId = nil
	shownChannel = nil
	if canvas then
		canvas:ClearAllChildren()
	end
	if toolbar then
		toolbar.Visible = false
	end
	if ParentFrame then
		ParentFrame.Visible = false
	end
	if CurveEditorUI.OnHide then
		CurveEditorUI.OnHide()
	end
end

-- value -> normalized 0..1 Y position
local function ValueToY(value)
	local ty = typeof(value)
	if ty == "number" then
		local lo, hi = view.minY, view.maxY
		if hi - lo < 1e-9 then
			return 0.5
		end
		return math.clamp((value - lo) / (hi - lo), -0.2, 1.2)
	elseif ty == "Vector3" then
		return math.clamp((value.Y - view.minY) / math.max(view.maxY - view.minY, 1e-9), -0.2, 1.2)
	elseif ty == "CFrame" then
		local x, y, z = value:ToEulerAnglesXYZ()
		local deg = math.deg(x)
		return math.clamp((deg + 180) / 360, 0, 1)
	end
	return 0.5
end

local function FrameToX(frame)
	return (frame - view.startFrame) * view.pxPerFrame
end

local function XToFrame(x)
	return view.startFrame + x / view.pxPerFrame
end

function CurveEditorUI.Refresh()
	if not (ParentFrame and shownTrackId and TimelineEngine) then
		return
	end
	local track = TimelineEngine:GetTrack(shownTrackId)
	if not track then
		return
	end
	local channel = track.Channels[shownChannel]
	if not channel then
		return
	end
	-- fit Y range to keys
	local minV, maxV = math.huge, -math.huge
	for _, key in ipairs(channel.Keys) do
		if typeof(key.Value) == "number" then
			minV = math.min(minV, key.Value)
			maxV = math.max(maxV, key.Value)
		end
	end
	if minV ~= math.huge then
		local pad = math.max((maxV - minV) * 0.15, 0.01)
		view.minY = minV - pad
		view.maxY = maxV + pad
	elseif shownChannel and string.sub(shownChannel, 1, 5) == "Face/" then
		view.minY, view.maxY = 0, 1
	end
	if canvas then
		canvas:Destroy()
	end
	canvas = Instance.new("Frame")
	canvas.Name = "CurveCanvas"
	canvas.Size = UDim2.new(1, 0, 1, -28)
	canvas.Position = UDim2.new(0, 0, 0, 28)
	canvas.BackgroundTransparency = 1
	canvas.ClipsDescendants = true
	canvas.Parent = ParentFrame
	local h = canvas.AbsoluteSize.Y
	-- grid lines (every 30 frames)
	local gridStep = 30
	local pxStep = gridStep * view.pxPerFrame
	if pxStep < 24 then
		gridStep = 100
		pxStep = gridStep * view.pxPerFrame
	end
	if pxStep < 24 then
		gridStep = 500
		pxStep = gridStep * view.pxPerFrame
	end
	local x = 0
	local firstGrid = math.floor(view.startFrame / gridStep) * gridStep
	local idx = 0
	while true do
		local f = firstGrid + idx * gridStep
		local gx = FrameToX(f)
		if gx > canvas.AbsoluteSize.X then
			break
		end
		if gx >= 0 and idx < 200 then
			local line = Instance.new("Frame")
			line.Size = UDim2.new(0, 1, 1, 0)
			line.Position = UDim2.new(0, gx, 0, 0)
			line.BackgroundColor3 = Constants.Theme.Border
			line.BackgroundTransparency = 0.7
			line.BorderSizePixel = 0
			line.Parent = canvas
			local label = Instance.new("TextLabel")
			label.Size = UDim2.new(0, 40, 0, 14)
			label.Position = UDim2.new(0, gx + 3, 1, -16)
			label.BackgroundTransparency = 1
			label.Text = tostring(f)
			label.TextColor3 = Constants.Theme.TextDim
			label.TextSize = 11
			label.Font = Enum.Font.Code
			label.TextXAlignment = Enum.TextXAlignment.Left
			label.Parent = canvas
		end
		idx += 1
		if idx > 400 then
			break
		end
	end
	-- horizontal grid (Y range)
	for i = 0, 4 do
		local gy = h * i / 4
		local line = Instance.new("Frame")
		line.Size = UDim2.new(1, 0, 0, 1)
		line.Position = UDim2.new(0, 0, 0, gy)
		line.BackgroundColor3 = Constants.Theme.Border
		line.BackgroundTransparency = 0.8
		line.BorderSizePixel = 0
		line.Parent = canvas
		local v = view.maxY - (view.maxY - view.minY) * i / 4
		local label = Instance.new("TextLabel")
		label.Size = UDim2.new(0, 60, 0, 14)
		label.Position = UDim2.new(0, 2, 0, gy + 2)
		label.BackgroundTransparency = 1
		label.Text = string.format("%.2f", v)
		label.TextColor3 = Constants.Theme.TextDim
		label.TextSize = 11
		label.Font = Enum.Font.Code
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.Parent = canvas
	end
	-- segments + keys
	local keys = channel.Keys
	for i, key in ipairs(keys) do
		local x1 = FrameToX(key.Frame)
		local y1 = (1 - ValueToY(key.Value)) * h
		if i < #keys then
			local key2 = keys[i + 1]
			local x2 = FrameToX(key2.Frame)
			local y2 = (1 - ValueToY(key2.Value)) * h
			if key.Easing == "Bezier" and key.Bezier then
				-- bezier segment as polyline
				local pts = {}
				for s = 0, 12 do
					local t = s / 12
					local alpha = Interpolation.BezierTransform(key.Bezier[1], key.Bezier[2], key.Bezier[3], key.Bezier[4], t)
					local v = Interpolation.LerpValue(key.Value, key2.Value, alpha)
					table.insert(pts, Vector2.new(x1 + (x2 - x1) * t, (1 - ValueToY(v)) * h))
				end
				UIBuilder.DrawLineSeq(canvas, pts, 2, Color3.fromRGB(90, 200, 255))
			else
				UIBuilder.DrawLineSeq(canvas, { Vector2.new(x1, y1), Vector2.new(x2, y2) }, 2, Color3.fromRGB(90, 200, 255))
			end
		end
		-- key dot
		local dot = Instance.new("Frame")
		dot.Name = "Key_" .. key.Id
		dot.Size = UDim2.new(0, 10, 0, 10)
		dot.Position = UDim2.new(0, x1 - 5, 0, y1 - 5)
		dot.BackgroundColor3 = TimelineEngine:IsSelected(shownTrackId, shownChannel, key.Id) and Constants.Theme.Accent or Constants.Theme.Text
		dot.BorderSizePixel = 0
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = dot
		dot.Parent = canvas
	end
	if toolbar then
		toolbar.Visible = true
	end
end

-- =====================================================================
-- Drag interactions
-- =====================================================================
function CurveEditorUI._BeginDrag(px, py)
	if not (canvas and TimelineEngine) then
		return
	end
	local localPos = Vector2.new(px - canvas.AbsolutePosition.X, py - canvas.AbsolutePosition.Y)
	-- nearest key within 12px
	local track = TimelineEngine:GetTrack(shownTrackId)
	if not track then
		return
	end
	local channel = track.Channels[shownChannel]
	if not channel then
		return
	end
	local best, bestDist = nil, 14
	for _, key in ipairs(channel.Keys) do
		local kx = FrameToX(key.Frame)
		local ky = (1 - ValueToY(key.Value)) * canvas.AbsoluteSize.Y
		local d = (Vector2.new(kx, ky) - localPos).Magnitude
		if d < bestDist then
			best = key
			bestDist = d
		end
	end
	if best then
		if not TimelineEngine:IsSelected(shownTrackId, shownChannel, best.Id) then
			TimelineEngine:ToggleSelected(shownTrackId, shownChannel, best.Id, false)
		end
		dragKey = { Key = best, StartPos = localPos, StartFrame = best.Frame, StartValue = best.Value }
	end
end

function CurveEditorUI._DragMove(px, py)
	if not (dragKey and canvas and TimelineEngine) then
		return
	end
	local localPos = Vector2.new(px - canvas.AbsolutePosition.X, py - canvas.AbsolutePosition.Y)
	local newFrame = math.max(0, XToFrame(localPos.X))
	local yNorm = 1 - localPos.Y / math.max(canvas.AbsoluteSize.Y, 1)
	local newValue = view.minY + (view.maxY - view.minY) * yNorm
	if typeof(dragKey.StartValue) == "number" then
		dragKey.Key.Value = newValue
	end
	dragKey.Key.Frame = newFrame
	TimelineEngine:ApplyValue(TimelineEngine:GetTrack(shownTrackId), shownChannel, dragKey.Key.Value, TimelineEngine:GetFrame())
end

function CurveEditorUI._DragEnd()
	if not (dragKey and TimelineEngine) then
		return
	end
	local key = dragKey.Key
	dragKey = nil
	-- commit: re-sort and key at final position
	local track = TimelineEngine:GetTrack(shownTrackId)
	if track then
		local channel = track.Channels[shownChannel]
		if channel then
			table.sort(channel.Keys, function(a, b)
				return a.Frame < b.Frame
			end)
		end
	end
	TimelineEngine:AddKeyframe(shownTrackId, shownChannel, key.Frame, key.Value, {
		Easing = key.Easing,
		Direction = key.Direction,
		Bezier = key.Bezier,
	})
	CurveEditorUI.Refresh()
end

-- =====================================================================
-- Toolbar row (tangent modes)
-- =====================================================================
local tangentMode = "Auto-Smooth"

function CurveEditorUI.GetTangentMode()
	return tangentMode
end

function CurveEditorUI.SetTangentMode(mode)
	tangentMode = mode
	-- apply to selected keys
	if TimelineEngine then
		for _, sel in ipairs(TimelineEngine:SelectedKeys()) do
			if mode == "Linear" then
				sel.Key.Easing = "Linear"
				sel.Key.Bezier = nil
			elseif mode == "Constant" then
				sel.Key.Easing = "Constant"
				sel.Key.Bezier = nil
			elseif mode == "Auto-Smooth" then
				sel.Key.Easing = "Sine"
				sel.Key.Bezier = nil
			elseif mode == "Aligned" or mode == "Broken" then
				sel.Key.Easing = "Bezier"
				sel.Key.Bezier = sel.Key.Bezier or { 0.25, 0.1, 0.75, 0.9 }
			end
		end
		CurveEditorUI.Refresh()
	end
end

function CurveEditorUI:BuildToolbar()
	if not ParentFrame then
		return
	end
	toolbar = Instance.new("Frame")
	toolbar.Name = "CurveToolbar"
	toolbar.Size = UDim2.new(1, 0, 0, 28)
	toolbar.BackgroundColor3 = Constants.Theme.Panel
	toolbar.BorderSizePixel = 0
	toolbar.Parent = ParentFrame
	local modes = { "Auto-Smooth", "Aligned", "Broken", "Linear", "Constant" }
	local x = 4
	for _, mode in ipairs(modes) do
		UIBuilder.Button(toolbar, mode, {
			Position = UDim2.new(0, x, 0, 3),
			Size = UDim2.new(0, 86, 0, 22),
			OnClick = function()
				CurveEditorUI.SetTangentMode(mode)
				Notify("Tangent mode: " .. mode, "ok")
			end,
		})
		x += 90
	end
	UIBuilder.Button(toolbar, "✕ Close", {
		Position = UDim2.new(1, -62, 0, 3),
		Size = UDim2.new(0, 58, 0, 22),
		TextSize = 11,
		OnClick = function()
			CurveEditorUI.Hide()
		end,
	})
	toolbar.Visible = false
end

function CurveEditorUI:Cleanup()
	-- nothing persistent
end

return CurveEditorUI