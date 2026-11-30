--[[
    ExpAnimator Studio — CutsceneSerializer
    ------------------------------------------------------------------
    Pure data-in/data-out converter between the editor's live project
    (services.Engine) and the runtime cutscene JSON schema frozen in
    INTERFACES.md §7/§9: ordered camera shots, rig Motor/Bone/Part/
    Number/Color/Environment tracks, audio cues and event cues, all in a
    compact form the zero-dependency runtime player can decode without
    any plugin code. No side effects: this module never mutates the
    DataModel, never touches undo and never registers appliers.
    License: MIT (see repository root)
]]

local Util = require(script.Parent.Parent.Core.Util)

local Cutscenes = {}
Cutscenes.Name = "Cutscenes"

-- ------------------------------------------------------------------ state

local _services = nil

-- ------------------------------------------------------------ CFrame codec
-- Flat {px,py,pz,rx,ry,rz} — the layout the Runtime module mirrors
-- ("config decode mirrors Cutscenes.EncodeCFrame layout", §9 invariant).

function Cutscenes.EncodeCFrame(cf)
	return Util.CFrameToTable(cf)
end

function Cutscenes.DecodeCFrame(t)
	return Util.TableToCFrame(t)
end

-- ------------------------------------------------------------ value packing

--- Compact per-key value: CFrame -> {px,py,pz,rx,ry,rz} (untagged — the
--- runtime resolves the layout from the track Kind), Color3 -> {r,g,b},
--- Vector3 -> {x,y,z}, numbers/strings/booleans verbatim.
local function compactValue(value)
	local tv = typeof(value)
	if tv == "CFrame" then
		return Util.CFrameToTable(value)
	elseif tv == "Color3" then
		return Util.ColorToTable(value)
	elseif tv == "Vector3" then
		return { x = value.X, y = value.Y, z = value.Z }
	elseif tv == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			return 0
		end
		return value
	elseif tv == "string" or tv == "boolean" then
		return value
	end
	return tostring(value)
end

--- One editor track -> one compact runtime track. Disabled tracks are
--- skipped (a cutscene must play back exactly what the editor previews).
local function compactTrack(track)
	local compact = {
		Kind = track.Kind,
		Path = track.TargetPath,
		Property = track.Property,
		Keys = {},
	}
	if track.RigTarget ~= nil and track.RigTarget ~= "" then
		compact.RigTarget = track.RigTarget
	end

	local okKeys, keys = pcall(track.GetKeys, track)
	for _, key in ipairs(okKeys and keys or {}) do
		local entry = { t = key.Time, v = compactValue(key.Value) }
		if key.Interpolation == "Easing" then
			entry.e = { style = key.EasingStyle, dir = key.EasingDirection }
		elseif key.Interpolation == "Linear" then
			-- Runtime default is linear interpolation: omit `e` entirely.
		elseif key.Interpolation == "Constant" then
			-- Stepped/In holds the left value until the next key — exactly
			-- the Constant semantic, expressed in the runtime's vocabulary.
			entry.e = { style = "Stepped", dir = "In" }
		elseif key.Interpolation == "Bezier" then
			-- Tangents ride along as an additive field; runtimes that predate
			-- it degrade gracefully to the linear fallback in `e`.
			entry.e = { style = "Linear", dir = "Out" }
			local bezierIn, bezierOut = key.BezierIn, key.BezierOut
			if typeof(bezierIn) == "Vector2" and typeof(bezierOut) == "Vector2" then
				entry.b = { bezierIn.X, bezierIn.Y, bezierOut.X, bezierOut.Y }
			end
		end
		table.insert(compact.Keys, entry)
	end
	return compact
end

-- =============================================================== build

--- Build the runtime cutscene definition from the live engine project:
--- {Name, Version=1, Length, Loop, Fps, Rigs, Tracks, Audio, Events, Markers}.
--- Read-only: every engine access is pcall-guarded and nothing is mutated.
function Cutscenes.BuildConfig()
	local services = _services or {}
	local engine = services.Engine

	local config = {
		Name = "Untitled Cutscene",
		Version = 1, -- §7 schema version; bumped only on a breaking change
		Length = 10,
		Loop = false,
		Fps = 30,
		Rigs = {},     -- { {Id, Path} }
		Tracks = {},   -- { {Kind, Path, Property, RigTarget?, Keys={{t, v, e?}}} }
		Audio = {},    -- { {Track, SoundId, Volume, Speed, Loop, Offset, Time} }
		Events = {},   -- { {t, name} }
		Markers = {},  -- additive field consumed by Runtime MarkerHit (§9)
	}
	if engine == nil then
		return config
	end

	local okName, name = pcall(engine.GetProjectName, engine)
	if okName and type(name) == "string" then
		config.Name = name
	end
	config.Length = engine.Length
	config.Fps = engine.Fps
	config.Loop = engine.Loop

	-- Rig roster: session ids plus absolute paths so a runtime client can
	-- re-resolve the models under its own workspace hierarchy.
	local rigs = services.Rigs
	if rigs ~= nil then
		local okRigs, rigList = pcall(rigs.GetRigs, rigs)
		for _, rig in ipairs(okRigs and rigList or {}) do
			if rig ~= nil and rig.Id ~= nil and rig.Model ~= nil then
				table.insert(config.Rigs, { Id = rig.Id, Path = Util.PathOf(rig.Model) })
			end
		end
	end

	-- Tracks + audio cues + event cues, in engine order (keys are already
	-- sorted by time, so each key list is an ordered shot/cue sequence).
	local okTracks, tracks = pcall(engine.GetTracks, engine)
	for _, track in ipairs(okTracks and tracks or {}) do
		if track ~= nil and track.Enabled ~= false then
			if track.Kind == "Audio" then
				local okKeys, keys = pcall(track.GetKeys, track)
				for _, key in ipairs(okKeys and keys or {}) do
					local data = key.Data
					local cue = {
						Track = track.Name,
						SoundId = (data and data.SoundId) or tostring(key.Value),
						Volume = (data and data.Volume) or 1,
						Speed = (data and data.Speed) or 1,
						Loop = (data and data.Loop) or false,
						Offset = (data and data.Offset) or 0,
						Time = key.Time,
					}
					if data ~= nil and data.Length ~= nil then
						cue.Length = data.Length -- additive: lets the runtime pre-cache
					end
					table.insert(config.Audio, cue)
				end
			elseif track.Kind == "Event" then
				local okKeys, keys = pcall(track.GetKeys, track)
				for _, key in ipairs(okKeys and keys or {}) do
					local eventName = (key.Data ~= nil and key.Data.Name) or key.Value
					table.insert(config.Events, { t = key.Time, name = tostring(eventName) })
				end
			else
				table.insert(config.Tracks, compactTrack(track))
			end
		end
	end

	for _, marker in ipairs(engine.Markers or {}) do
		table.insert(config.Markers, { Time = marker.Time, Name = marker.Name })
	end

	return config
end

-- ============================================================== JSON glue

--- Minimal zero-dependency JSON writer, used only when the Projects service
--- (which owns the full encoder) is not reachable.
local function jsonEncode(value)
	local tv = type(value)
	if value == nil then
		return "null"
	elseif tv == "boolean" then
		return value and "true" or "false"
	elseif tv == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			return "0"
		end
		return string.format("%.14g", value)
	elseif tv == "string" then
		local map = {
			['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
			['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t',
		}
		return '"' .. value:gsub('[%c\\"]', function(char)
			return map[char] or string.format("\\u%04x", string.byte(char))
		end) .. '"'
	elseif tv == "table" then
		local count = 0
		local isArray = true
		for key in pairs(value) do
			count += 1
			if type(key) ~= "number" or key % 1 ~= 0 or key < 1 then
				isArray = false
			end
		end
		if isArray and count > 0 and count == #value then
			local parts = {}
			for _, item in ipairs(value) do
				table.insert(parts, jsonEncode(item))
			end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		local parts = {}
		for key, item in pairs(value) do
			table.insert(parts, jsonEncode(tostring(key)) .. ":" .. jsonEncode(item))
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return '"' .. tostring(value) .. '"'
end

--- Serialize a built config table to JSON. Prefers the shared ProjectSerializer
--- encoder; falls back to the local writer so this module stays usable even
--- before/without the Projects service.
function Cutscenes.ConfigToJson(tbl)
	if type(tbl) ~= "table" then
		warn("[ExpAnimator Studio] Cutscenes.ConfigToJson expects a config table")
		return ""
	end
	local projects = _services and _services.Projects
	if projects ~= nil and type(projects.Encode) == "function" then
		local ok, json = pcall(projects.Encode, tbl)
		if ok and type(json) == "string" then
			return json
		end
	end
	local okLocal, json = pcall(jsonEncode, tbl)
	if okLocal and type(json) == "string" then
		return json
	end
	warn("[ExpAnimator Studio] Cutscene config encode failed: " .. tostring(json))
	return ""
end

--- Parse a runtime cutscene JSON string back into the config table (values
--- stay in the compact schema — decoding to CFrames is the player's job).
--- Returns nil on any failure; no warnings, this is a pure data function.
function Cutscenes.ConfigFromJson(source)
	if type(source) ~= "string" or source == "" then
		return nil
	end
	local projects = _services and _services.Projects
	if projects ~= nil and type(projects.Decode) == "function" then
		local ok, decoded = pcall(projects.Decode, source)
		if ok and type(decoded) == "table" then
			return decoded
		end
	end
	local okHttp, http = pcall(game.GetService, game, "HttpService")
	if okHttp and http ~= nil then
		local ok, decoded = pcall(http.JSONDecode, http, source)
		if ok and type(decoded) == "table" then
			return decoded
		end
	end
	return nil
end

-- ============================================================== lifecycle

function Cutscenes.Init(pluginRef, services)
	-- [Rule 1] the plugin reference is injected; the global `plugin` is never read here.
	_services = services
end

function Cutscenes.Start()
	-- Pure data module: nothing to connect, no appliers, no side effects.
end

function Cutscenes.Destroy()
	_services = nil
end

return Cutscenes
