--[[
    ExpAnimator Studio — EasingLibrary
    ------------------------------------------------------------------
    Every interpolation the editor can apply between two keyframes:
    13 normalized easing styles × In / Out / InOut directions, cubic
    Bézier curve solving for custom graph tangents, and the Sample()
    dispatcher used by TrackModel. Matches TweenService behavior
    (Back/Elastic overshoot is intentional and preserved).
    License: MIT (see repository root)
]]

local Easing = {}
Easing.Name = "Easing"

-- ------------------------------------------------------ normalized In curves
-- Contract: f(0) = 0, f(1) = 1. Out/InOut are derived below.

local CURVES = {}

CURVES.Linear = function(t)
	return t
end

CURVES.Stepped = function(t)
	return t < 1 and 0 or 1
end

CURVES.Smooth = function(t)
	-- Hermite smoothstep: crisp studio-grade default for value tracks.
	return t * t * (3 - 2 * t)
end

CURVES.Sine = function(t)
	return 1 - math.cos(t * math.pi / 2)
end

CURVES.Quad = function(t)
	return t * t
end

CURVES.Cubic = function(t)
	return t * t * t
end

CURVES.Quart = function(t)
	return t * t * t * t
end

CURVES.Quint = function(t)
	return t * t * t * t * t
end

CURVES.Expo = function(t)
	if t <= 0 then
		return 0
	elseif t >= 1 then
		return 1
	end
	return 2 ^ (10 * t - 10)
end

CURVES.Circ = function(t)
	return 1 - math.sqrt(math.max(0, 1 - t * t))
end

local BACK_C1 = 1.70158
local BACK_C3 = BACK_C1 + 1

CURVES.Back = function(t)
	return BACK_C3 * t * t * t - BACK_C1 * t * t
end

local ELASTIC_PERIOD = (2 * math.pi) / 3

CURVES.Elastic = function(t)
	if t <= 0 then
		return 0
	elseif t >= 1 then
		return 1
	end
	return (2 ^ (10 * t - 10)) * math.sin((t * 10 - 0.75) * ELASTIC_PERIOD)
end

local BOUNCE_DIVISOR = 2.75

local function bounceOut(t)
	local n1 = 7.5625
	local d1 = BOUNCE_DIVISOR
	if t < 1 / d1 then
		return n1 * t * t
	elseif t < 2 / d1 then
		t -= 1.5 / d1
		return n1 * t * t + 0.75
	elseif t < 2.5 / d1 then
		t -= 2.25 / d1
		return n1 * t * t + 0.9375
	end
	t -= 2.625 / d1
	return n1 * t * t + 0.984375
end

CURVES.Bounce = function(t)
	return 1 - bounceOut(1 - t)
end

-- --------------------------------------------------------------- direction

local function wrapDirection(fn, direction)
	if direction == "In" then
		return fn
	elseif direction == "Out" then
		return function(t)
			return 1 - fn(1 - t)
		end
	elseif direction == "InOut" then
		return function(t)
			if t < 0.5 then
				return fn(t * 2) * 0.5
			end
			return 1 - fn(2 - t * 2) * 0.5
		end
	end
	return fn
end

local _resolved = {} -- [style .. "|" .. direction] -> fn

function Easing.Ease(style, direction, t)
	direction = direction or "Out"
	local cacheKey = style .. "|" .. direction
	local fn = _resolved[cacheKey]
	if fn == nil then
		local base = CURVES[style] or CURVES.Linear
		fn = wrapDirection(base, direction)
		_resolved[cacheKey] = fn
	end
	return fn(t)
end

-- ------------------------------------------------------------ cubic bezier

--- Solve cubic Bézier for custom graph-editor tangents. Control x values are
--- time fractions in [0,1]; y is value factor (overshoot allowed, matching
--- TweenService Back/Elastic semantics).
function Easing.Bezier(p1x, p1y, p2x, p2y, t)
	t = math.clamp(t, 0, 1)
	if t <= 0 then
		return 0
	elseif t >= 1 then
		return 1
	end
	if p1x == nil then
		p1x, p1y = 0.4, 0
	end
	if p2x == nil then
		p2x, p2y = 0.6, 1
	end

	-- Binary search x(t) — the time axis is monotonic for x1,x2 in [0,1].
	local function bezierX(u)
		local omt = 1 - u
		return 3 * omt * omt * u * p1x + 3 * omt * u * u * p2x + u * u * u
	end
	local function bezierY(u)
		local omt = 1 - u
		return 3 * omt * omt * u * p1y + 3 * omt * u * u * p2y + u * u * u
	end

	local low, high = 0, 1
	local u = t
	for _ = 1, 24 do
		u = (low + high) * 0.5
		local x = bezierX(u)
		if math.abs(x - t) < 1e-5 then
			break
		elseif x < t then
			low = u
		else
			high = u
		end
	end
	return bezierY(u)
end

-- ---------------------------------------------------------------- dispatch

--- TrackModel calls this for every blended pair of keys.
--- interpolation ∈ "Linear" | "Easing" | "Bezier" | "Constant"
function Easing.Sample(interpolation, style, direction, bezierIn, bezierOut, t)
	t = math.clamp(t, 0, 1)

	if interpolation == "Constant" then
		return t >= 1 and 1 or 0
	elseif interpolation == "Linear" or interpolation == nil then
		return t
	elseif interpolation == "Bezier" then
		local inX, inY = 0.4, 0
		local outX, outY = 0.6, 1
		if bezierIn ~= nil then
			inX, inY = bezierIn.X, bezierIn.Y
		end
		if bezierOut ~= nil then
			outX, outY = bezierOut.X, bezierOut.Y
		end
		return Easing.Bezier(inX, inY, outX, outY, t)
	end

	-- "Easing" (default) — named style + direction.
	return Easing.Ease(style or "Linear", direction or "Out", t)
end

function Easing.Get(name)
	return CURVES[name]
end

function Easing.Register(name, fn)
	if type(fn) ~= "function" then
		return false
	end
	CURVES[name] = fn
	-- Invalidate cached direction wrappers for this style.
	for key in pairs(_resolved) do
		if string.match(key, "^" .. name .. "|") then
			_resolved[key] = nil
		end
	end
	return true
end

function Easing.List()
	return table.freeze({
		"Linear", "Stepped", "Smooth", "Sine", "Quad", "Cubic", "Quart",
		"Quint", "Expo", "Circ", "Back", "Elastic", "Bounce",
	})
end

--- Grouped catalog for the Inspector dropdown.
function Easing.Categories()
	return {
		{ Name = "Basic", Styles = { "Linear", "Stepped", "Smooth" } },
		{ Name = "Standard", Styles = { "Sine", "Quad", "Cubic", "Quart", "Quint", "Expo", "Circ" } },
		{ Name = "Overshoot", Styles = { "Back", "Elastic" } },
		{ Name = "Impact", Styles = { "Bounce" } },
	}
end

function Easing.Init(pluginRef, services)
	Easing._services = services
end

function Easing.Start() end

function Easing.Destroy() end

return Easing
