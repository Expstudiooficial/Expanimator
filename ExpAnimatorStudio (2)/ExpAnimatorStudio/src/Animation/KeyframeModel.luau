--[[
    ExpAnimator Studio — KeyframeModel
    ------------------------------------------------------------------
    A single keyframe: time, typed value (CFrame | number | Color3 |
    string), interpolation mode and easing payload. Keyframes are the
    atomic unit of every undo command in the suite.
    License: MIT (see repository root)
]]

local Signal = require(script.Parent.Parent.Core.Signal)
local Util = require(script.Parent.Parent.Core.Util)

local KeyframeModel = {}
KeyframeModel.__index = KeyframeModel

local _counter = 0

function KeyframeModel.new(props)
	props = props or {}
	local self = setmetatable({}, KeyframeModel)
	_counter += 1
	self.Id = props.Id or string.format("K%06d", _counter)
	self.Time = props.Time or 0
	self.Value = props.Value
	self.Interpolation = props.Interpolation or "Easing"
	self.EasingStyle = props.EasingStyle or "Cubic"
	self.EasingDirection = props.EasingDirection or "Out"
	self.BezierIn = props.BezierIn or Vector2.new(0.4, 0)
	self.BezierOut = props.BezierOut or Vector2.new(0.6, 1)
	self.Data = (props.Data ~= nil) and table.clone(props.Data) or nil
	self.Changed = Signal.new()
	self._alive = true
	return self
end

local function touch(key)
	if key._alive then
		key.Changed:Fire(key)
	end
end

function KeyframeModel:SetTime(t)
	t = tonumber(t) or 0
	if t ~= self.Time then
		self.Time = t
		touch(self)
	end
end

function KeyframeModel:SetValue(v)
	self.Value = v
	touch(self)
end

function KeyframeModel:SetEasing(style, direction)
	self.EasingStyle = style or self.EasingStyle
	self.EasingDirection = direction or self.EasingDirection
	touch(self)
end

function KeyframeModel:SetInterpolation(mode)
	self.Interpolation = mode or "Easing"
	touch(self)
end

function KeyframeModel:SetBezier(inV2, outV2)
	if inV2 ~= nil then
		self.BezierIn = inV2
	end
	if outV2 ~= nil then
		self.BezierOut = outV2
	end
	touch(self)
end

function KeyframeModel:SetData(data)
	self.Data = (data ~= nil) and table.clone(data) or nil
	touch(self)
end

function KeyframeModel:Clone()
	local copy = KeyframeModel.new({
		Time = self.Time,
		Value = self.Value,
		Interpolation = self.Interpolation,
		EasingStyle = self.EasingStyle,
		EasingDirection = self.EasingDirection,
		BezierIn = self.BezierIn,
		BezierOut = self.BezierOut,
		Data = self.Data,
	})
	return copy
end

-- ------------------------------------------------------------- serialization

--- CFrame / Color3 values are packed into tagged tables; numbers and plain
--- strings serialize verbatim. The runtime decoder mirrors this layout.
function KeyframeModel.SerializeValue(value)
	if typeof(value) == "CFrame" then
		return { _t = "cf", cf = Util.CFrameToTable(value) }
	elseif typeof(value) == "Color3" then
		return { _t = "col", col = Util.ColorToTable(value) }
	elseif typeof(value) == "Vector3" then
		return { _t = "v3", x = value.X, y = value.Y, z = value.Z }
	end
	return value -- number | string | nil pass through (JSON-safe)
end

function KeyframeModel.DeserializeValue(value)
	if type(value) == "table" then
		if value._t == "cf" then
			return Util.TableToCFrame(value.cf)
		elseif value._t == "col" then
			return Util.ColorFromTable(value.col)
		elseif value._t == "v3" then
			return Vector3.new(value.x or 0, value.y or 0, value.z or 0)
		end
	end
	return value
end

function KeyframeModel:Serialize()
	local out = {
		Id = self.Id,
		Time = self.Time,
		Value = KeyframeModel.SerializeValue(self.Value),
		Interpolation = self.Interpolation,
		EasingStyle = self.EasingStyle,
		EasingDirection = self.EasingDirection,
	}
	if self.BezierIn ~= nil then
		out.BezierIn = { self.BezierIn.X, self.BezierIn.Y }
	end
	if self.BezierOut ~= nil then
		out.BezierOut = { self.BezierOut.X, self.BezierOut.Y }
	end
	if self.Data ~= nil then
		out.Data = Util.DeepCopy(self.Data)
	end
	return out
end

function KeyframeModel.Deserialize(tbl)
	local bezierIn = nil
	local bezierOut = nil
	if type(tbl.BezierIn) == "table" then
		bezierIn = Vector2.new(tbl.BezierIn[1] or 0.4, tbl.BezierIn[2] or 0)
	end
	if type(tbl.BezierOut) == "table" then
		bezierOut = Vector2.new(tbl.BezierOut[1] or 0.6, tbl.BezierOut[2] or 1)
	end
	return KeyframeModel.new({
		Id = tbl.Id,
		Time = tbl.Time or 0,
		Value = KeyframeModel.DeserializeValue(tbl.Value),
		Interpolation = tbl.Interpolation or "Easing",
		EasingStyle = tbl.EasingStyle or "Cubic",
		EasingDirection = tbl.EasingDirection or "Out",
		BezierIn = bezierIn,
		BezierOut = bezierOut,
		Data = tbl.Data,
	})
end

function KeyframeModel:Destroy()
	self._alive = false
	self.Changed:Destroy()
end

return KeyframeModel
