--!strict
-- ExpAnimator Studio — Interpolation: easing math, cubic-bezier, SLERP lerp, seeded wiggle
local Interpolation = {}

local clamp = math.clamp
local pi = math.pi

-- =====================================================================
-- Easing
-- =====================================================================

local function applyDir(dir: string, f: (number) -> number, t: number): number
	if dir == "In" then
		return f(t)
	elseif dir == "Out" then
		return 1 - f(1 - t)
	elseif dir == "OutIn" then
		if t < 0.5 then
			return 0.5 * (1 - f(1 - 2 * t))
		else
			return 0.5 + 0.5 * f(2 * t - 1)
		end
	else -- "InOut"
		if t < 0.5 then
			return 0.5 * f(2 * t)
		else
			return 1 - 0.5 * f(2 - 2 * t)
		end
	end
end

local styles: {[string]: (number) -> number} = {
	Linear = function(t)
		return t
	end,
	Sine = function(t)
		return 1 - math.cos(t * pi / 2)
	end,
	Cubic = function(t)
		return t * t * t
	end,
	Quart = function(t)
		return t * t * t * t
	end,
	Quint = function(t)
		return t * t * t * t * t
	end,
	Exponential = function(t)
		if t <= 0 then
			return 0
		end
		return math.pow(2, 10 * (t - 1))
	end,
	Circular = function(t)
		return 1 - math.sqrt(math.max(0, 1 - t * t))
	end,
	Back = function(t)
		local c1 = 1.70158
		local c3 = c1 + 1
		return c3 * t * t * t - c1 * t * t
	end,
	Elastic = function(t)
		if t == 0 or t == 1 then
			return t
		end
		local c4 = (2 * pi) / 3
		return math.pow(2, -10 * t) * math.sin((t * 10 - 0.75) * c4) + 1
	end,
	Bounce = function(t)
		local n1 = 7.5625
		local d1 = 2.75
		if t < 1 / d1 then
			return n1 * t * t
		elseif t < 2 / d1 then
			t = t - 1.5 / d1
			return n1 * t * t + 0.75
		elseif t < 2.5 / d1 then
			t = t - 2.25 / d1
			return n1 * t * t + 0.9375
		else
			t = t - 2.625 / d1
			return n1 * t * t + 0.984375
		end
	end,
	Constant = function(t)
		return 0
	end,
}

-- BezierTransform: cubic-bezier timing function with control points (x1,y1,x2,y2).
-- x in 0..1 (time axis), y free (output). Solves x(t)=xIn via binary search, returns y(t).
function Interpolation.BezierTransform(x1: number, y1: number, x2: number, y2: number, t: number): number
	t = clamp(t, 0, 1)
	if x1 <= 0 and x2 >= 1 then
		-- degenerate: linear in x
	end
	local function bezX(u: number): number
		local omu = 1 - u
		return 3 * omu * omu * u * x1 + 3 * omu * u * u * x2 + u * u * u
	end
	local function bezY(u: number): number
		local omu = 1 - u
		return 3 * omu * omu * u * y1 + 3 * omu * u * u * y2 + u * u * u
	end
	if t <= 0 then
		return 0
	elseif t >= 1 then
		return 1
	end
	local lo, hi = 0, 1
	local u = t
	for _ = 1, 24 do
		u = (lo + hi) / 2
		local x = bezX(u)
		if math.abs(x - t) < 1e-6 then
			break
		elseif x < t then
			lo = u
		else
			hi = u
		end
	end
	return bezY(u)
end

function Interpolation.Ease(style: string, dir: string, t: number): number
	t = clamp(t, 0, 1)
	if style == "Bezier" then
		return t -- callers handle Bezier via key.Bezier directly
	end
	if style == "Constant" then
		return 0
	end
	local f = styles[style] or styles.Linear
	local d = dir or "InOut"
	return applyDir(d, f, t)
end

-- =====================================================================
-- Deterministic noise + wiggle
-- =====================================================================

local function seedHash(x: number, seed: number): number
	local v = math.sin(x * 127.1 + seed * 311.7) * 43758.5453
	return v - math.floor(v)
end

function Interpolation.Perlin1D(x: number, seed: number): number
	local i0 = math.floor(x)
	local i1 = i0 + 1
	local f = x - i0
	local a = seedHash(i0, seed) * 2 - 1
	local b = seedHash(i1, seed) * 2 - 1
	local u = f * f * (3 - 2 * f) -- smoothstep
	return a + (b - a) * u
end

local function wave01(wave: string, phase: number, seed: number): number
	if wave == "Triangle" then
		local p = phase % 1
		return 1 - math.abs(p * 2 - 1) -- 0..1 triangle
	elseif wave == "Perlin" then
		return (Interpolation.Perlin1D(phase, seed) + 1) * 0.5 -- 0..1
	else -- Sine
		return (math.sin(phase * 2 * pi) + 1) * 0.5 -- 0..1
	end
end

-- =====================================================================
-- Value lerp dispatch
-- =====================================================================

function Interpolation.LerpValue(a: any, b: any, alpha: number): any
	if typeof(a) == "number" and typeof(b) == "number" then
		return a + (b - a) * alpha
	elseif typeof(a) == "Vector3" and typeof(b) == "Vector3" then
		return a:Lerp(b, alpha)
	elseif typeof(a) == "CFrame" and typeof(b) == "CFrame" then
		return a:Lerp(b, alpha)
	elseif typeof(a) == "Color3" and typeof(b) == "Color3" then
		return a:Lerp(b, alpha)
	elseif typeof(a) == "UDim2" and typeof(b) == "UDim2" then
		return a:Lerp(b, alpha)
	else
		return a
	end
end

-- Evaluate: full keyframe evaluation between kfA and kfB at frameTime
function Interpolation.Evaluate(kfA, kfB, frameTime)
	local span = kfB.Frame - kfA.Frame
	local t
	if span <= 0 then
		t = 1
	else
		t = (frameTime - kfA.Frame) / span
	end
	t = clamp(t, 0, 1)
	local alpha
	if kfA.Easing == "Constant" then
		alpha = 0
	elseif kfA.Easing == "Auto" then
		-- without neighbours the spline is a smoothstep
		alpha = t * t * (3 - 2 * t)
	elseif kfA.Easing == "Bezier" and type(kfA.Bezier) == "table" then
		local bz = kfA.Bezier
		alpha = Interpolation.BezierTransform(bz[1], bz[2], bz[3], bz[4], t)
	else
		alpha = Interpolation.Ease(kfA.Easing or "Cubic", kfA.Direction or "InOut", t)
	end
	return Interpolation.LerpValue(kfA.Value, kfB.Value, alpha)
end

-- SampleWiggle: deterministic Sine/Triangle/Perlin wave across X/Y/Z or scalar
-- baseVal: number | Vector3 | CFrame ; timeSec: seconds; config per SPEC section 6
function Interpolation.SampleWiggle(baseVal, timeSec, seed, config)
	local cfg = config or {}
	local wave = cfg.Wave or "Sine"
	local freq = cfg.Frequency or 1
	local amp = cfg.Amplitude or 1
	local axis = cfg.Axis or { X = true, Y = true, Z = true }
	local sd = seed or 0
	-- envelope falloff
	local env = 1
	local range = cfg.FalloffRange
	if range and #range >= 2 then
		local fin = cfg.FalloffIn or 0
		local fout = cfg.FalloffOut or 0
		local localTime = timeSec
		if localTime < range[1] + fin then
			local a = (localTime - range[1]) / math.max(fin, 1e-6)
			env = a * a * (3 - 2 * a)
		elseif localTime > range[2] - fout then
			local a = (range[2] - localTime) / math.max(fout, 1e-6)
			env = a * a * (3 - 2 * a)
		end
		env = clamp(env, 0, 1)
	end
	local phase = timeSec * freq + sd * 0.173
	local function offset(i)
		return (wave01(wave, phase + i * 0.37, sd + i * 17) * 2 - 1) * amp * env
	end
	if typeof(baseVal) == "number" then
		return baseVal + offset(0)
	elseif typeof(baseVal) == "Vector3" then
		return Vector3.new(
			axis.X and baseVal.X + offset(0) or baseVal.X,
			axis.Y and baseVal.Y + offset(1) or baseVal.Y,
			axis.Z and baseVal.Z + offset(2) or baseVal.Z
		)
	elseif typeof(baseVal) == "CFrame" then
		if cfg.Angular then
			local rx = axis.X and offset(0) or 0
			local ry = axis.Y and offset(1) or 0
			local rz = axis.Z and offset(2) or 0
			return baseVal * CFrame.Angles(rx, ry, rz)
		else
			local p = baseVal.Position
			local np = Vector3.new(
				axis.X and p.X + offset(0) or p.X,
				axis.Y and p.Y + offset(1) or p.Y,
				axis.Z and p.Z + offset(2) or p.Z
			)
			return CFrame.new(np) * baseVal.Rotation
		end
	else
		return baseVal
	end
end

-- CatmullRom(p0, p1, p2, p3, t) -> Vector3 — used for 3D motion paths
function Interpolation.CatmullRom(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: number): Vector3
	local t2 = t * t
	local t3 = t2 * t
	return 0.5 * ((2 * p1) + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
end

-- =====================================================================
-- Auto Smooth (spline) interpolation
--
-- The classic per-segment easings (Sine InOut etc.) slow down to ZERO speed
-- at every key, so a pose -> pose -> pose animation "stops" at each key and
-- looks robotic. "Auto" keys use a time-aware cubic Hermite spline instead:
-- the motion flows THROUGH keys, with tangents from the neighbouring keys.
--   * first / last key, holds, direction reversals -> tangent 0 (no overshoot)
--   * tangents are clamped (Fritsch-Carlson style) so it never wobbles
--   * CFrames: position on the spline, rotation as a rotation-vector spline
--     in the local space of the segment start (no gimbal / euler flips)
-- =====================================================================
local function toVec(v: any): any
	local t = typeof(v)
	if t == "number" then
		return v
	elseif t == "Vector3" then
		return v
	elseif t == "Color3" then
		return Vector3.new(v.R, v.G, v.B)
	end
	return nil
end

local function fromVec(template: any, v: any): any
	local t = typeof(template)
	if t == "number" or t == "Vector3" then
		return v
	elseif t == "Color3" then
		return Color3.new(clamp(v.X, 0, 1), clamp(v.Y, 0, 1), clamp(v.Z, 0, 1))
	end
	return v
end

local function mag(v: any): number
	if typeof(v) == "number" then
		return math.abs(v)
	end
	return v.Magnitude
end

local function dot(a: any, b: any): number
	if typeof(a) == "number" then
		return a * b
	end
	return a:Dot(b)
end

-- tangent at the middle point p1 (times t0 < t1 < t2); prevP/nextP may be nil
local function tangent(p0: any, t0: number?, p1: any, t1: number, p2: any, t2: number?): any
	local zero = typeof(p1) == "number" and 0 or Vector3.zero
	if p0 == nil or p2 == nil or t0 == nil or t2 == nil then
		return zero
	end
	local d01 = p1 - p0
	local d12 = p2 - p1
	-- extremum or hold: stop smoothly there instead of overshooting
	if dot(d01, d12) <= 1e-12 then
		return zero
	end
	local m = (p2 - p0) / math.max(t2 - t0, 1e-6)
	-- clamp so the curve stays inside the neighbouring segments
	local s01 = mag(d01) / math.max(t1 - t0, 1e-6)
	local s12 = mag(d12) / math.max(t2 - t1, 1e-6)
	local limit = 3 * math.min(s01, s12)
	local mm = mag(m)
	if mm > limit and mm > 0 then
		m = m * (limit / mm)
	end
	return m
end

local function hermite(p1: any, m1: any, p2: any, m2: any, dt: number, s: number): any
	local s2, s3 = s * s, s * s * s
	local h00 = 2 * s3 - 3 * s2 + 1
	local h10 = s3 - 2 * s2 + s
	local h01 = -2 * s3 + 3 * s2
	local h11 = s3 - s2
	return p1 * h00 + m1 * (h10 * dt) + p2 * h01 + m2 * (h11 * dt)
end

local function rotVec(cf: CFrame): Vector3
	local axis, angle = cf:ToAxisAngle()
	if angle ~= angle or math.abs(angle) < 1e-9 then
		return Vector3.zero
	end
	return axis * angle
end

local function fromRotVec(v: Vector3): CFrame
	local a = v.Magnitude
	if a < 1e-9 then
		return CFrame.identity
	end
	return CFrame.fromAxisAngle(v / a, a)
end

-- k0 / k3 may be nil. Segment is k1 -> k2.
function Interpolation.EvaluateSpline(k0, k1, k2, k3, frame: number): any
	local f1, f2 = k1.Frame, k2.Frame
	local dt = f2 - f1
	if dt <= 1e-9 then
		return k2.Value
	end
	local s = clamp((frame - f1) / dt, 0, 1)
	-- a neighbouring segment that is NOT smooth starts/ends at rest: match it
	if k0 and k0.Easing ~= "Auto" then
		k0 = nil
	end
	if k3 and k2.Easing ~= "Auto" then
		k3 = nil
	end
	local v1, v2 = k1.Value, k2.Value
	local f0 = k0 and k0.Frame or nil
	local f3 = k3 and k3.Frame or nil
	if typeof(v1) == "CFrame" and typeof(v2) == "CFrame" then
		-- position
		local p0 = k0 and typeof(k0.Value) == "CFrame" and k0.Value.Position or nil
		local p3 = k3 and typeof(k3.Value) == "CFrame" and k3.Value.Position or nil
		local m1 = tangent(p0, f0, v1.Position, f1, v2.Position, f2)
		local m2 = tangent(v1.Position, f1, v2.Position, f2, p3, f3)
		local pos = hermite(v1.Position, m1, v2.Position, m2, dt, s)
		-- rotation as rotation vectors relative to the segment start
		local base = v1.Rotation
		local inv = base:Inverse()
		local r1 = Vector3.zero
		local r2 = rotVec(inv * v2.Rotation)
		local r0 = (k0 and typeof(k0.Value) == "CFrame") and rotVec(inv * k0.Value.Rotation) or nil
		local r3 = (k3 and typeof(k3.Value) == "CFrame") and rotVec(inv * k3.Value.Rotation) or nil
		local rm1 = tangent(r0, f0, r1, f1, r2, f2)
		local rm2 = tangent(r1, f1, r2, f2, r3, f3)
		local r = hermite(r1, rm1, r2, rm2, dt, s)
		return CFrame.new(pos) * base * fromRotVec(r)
	end
	local a, b = toVec(v1), toVec(v2)
	if a == nil or b == nil or typeof(a) ~= typeof(b) then
		return Interpolation.LerpValue(v1, v2, Interpolation.Ease("Sine", "InOut", s))
	end
	local p0 = k0 and toVec(k0.Value) or nil
	local p3 = k3 and toVec(k3.Value) or nil
	if p0 ~= nil and typeof(p0) ~= typeof(a) then
		p0 = nil
	end
	if p3 ~= nil and typeof(p3) ~= typeof(a) then
		p3 = nil
	end
	local m1 = tangent(p0, f0, a, f1, b, f2)
	local m2 = tangent(a, f1, b, f2, p3, f3)
	return fromVec(v1, hermite(a, m1, b, m2, dt, s))
end

-- Sample a whole sorted key list at `frame` (keys: { Frame, Value, Easing, ... }).
-- cyclic=true wraps the spline neighbours so a looping cycle has no hitch.
function Interpolation.SampleKeys(keys, frame: number, cyclic: boolean?): any
	local n = #keys
	if n == 0 then
		return nil
	end
	if frame <= keys[1].Frame then
		return keys[1].Value
	end
	if frame >= keys[n].Frame then
		return keys[n].Value
	end
	for i = 1, n - 1 do
		local a, b = keys[i], keys[i + 1]
		if frame >= a.Frame and frame <= b.Frame then
			if a.Easing == "Auto" then
				local k0, k3 = keys[i - 1], keys[i + 2]
				if cyclic and n >= 3 then
					local period = keys[n].Frame - keys[1].Frame
					if not k0 then
						local src = keys[n - 1]
						k0 = { Frame = src.Frame - period, Value = src.Value, Easing = src.Easing }
					end
					if not k3 then
						local src = keys[2]
						k3 = { Frame = src.Frame + period, Value = src.Value, Easing = src.Easing }
					end
				end
				return Interpolation.EvaluateSpline(k0, a, b, k3, frame)
			end
			return Interpolation.Evaluate(a, b, frame)
		end
	end
	return keys[n].Value
end

-- True when the channel's first and last keys hold the same value (a cycle)
function Interpolation.IsCycle(keys): boolean
	local n = #keys
	if n < 3 then
		return false
	end
	local a, b = keys[1].Value, keys[n].Value
	if typeof(a) ~= typeof(b) then
		return false
	end
	if typeof(a) == "CFrame" then
		local d = a:Inverse() * b
		local _, ang = d:ToAxisAngle()
		return d.Position.Magnitude < 1e-3 and math.abs(ang) < 1e-3
	elseif typeof(a) == "number" then
		return math.abs(a - b) < 1e-4
	elseif typeof(a) == "Vector3" then
		return (a - b).Magnitude < 1e-4
	end
	return a == b
end

return Interpolation
