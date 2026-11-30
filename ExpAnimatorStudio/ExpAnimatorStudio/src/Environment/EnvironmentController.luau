--[[
    ExpAnimator Studio — EnvironmentController
    ------------------------------------------------------------------
    Owns the Lighting / Atmosphere environment channel end to end:

      * Snapshot — [Rule 6] captures the PRE-SESSION value of every
        Config.ENVIRONMENT_PROPERTIES descriptor exactly once (guard
        flag), in Start(). Optional descriptors (the Atmosphere family)
        are skipped silently when the instance is absent.
      * Restore — writes every captured value back (pcall per property).
        Engine:Stop calls it on every transport stop and the plugin
        unload path calls it again; restores are idempotent because the
        snapshot itself is never mutated.
      * CreatePropertyTrack — builds (or reuses) the timeline track for
        one descriptor (Kind "Environment" for Number properties, Kind
        "Color" for Color properties) and stamps its initial key at the
        playhead from the live world value through Engine:AddKeyWithUndo
        ([Rule 6] undo-aware).
      * ApplyAt — the "Environment" applier registered with the
        TimelineEngine: samples every enabled Environment / Color track
        that maps to a descriptor and writes the property live.

    Preview writes deliberately bypass ChangeHistoryService recordings —
    they are transient preview state, fully reverted by Restore() (the
    same guarantee the camera preview and the pose bind-pose snapshots
    give). The global `plugin` is never touched (Rule 1); no
    UserInputService is used anywhere (Rule 2).
    License: MIT (see repository root)
]]

local Maid = require(script.Parent.Parent.Core.Maid)
local Config = require(script.Parent.Parent.Core.Config)
local Util = require(script.Parent.Parent.Core.Util)

local Environment = {}
Environment.Name = "Environment"

-- ============================================================== constants

--- Track kinds the applier drives. Number-typed environment properties
--- ride Kind "Environment"; Color-typed ones ride Kind "Color"
--- (contract note — Engine groups Lighting / Atmosphere paths into the
--- Environment timeline group either way).
local RELEVANT_KINDS = { "Environment", "Color" }

local LOOKUP_SEPARATOR = "\1" -- paths and properties can never contain \1

-- ================================================================== state

local _pluginRef = nil -- [Rule 1] captured reference; the global is never read here
local _services = nil
local _maid = Maid.new("EnvironmentController")

--- [Rule 6] Pre-session state: [descriptorIndex] = captured value.
--- Captured once by Snapshot(), read by Restore(), never mutated again.
local _snapshot = {}
local _snapshotTaken = false
local _destroyed = false

--- Hot-path instance cache: [descriptorIndex] = Instance. The applier
--- runs every playback frame; Util.GetInstance walks FindFirstChild
--- chains, so results are cached per descriptor and refreshed only when
--- the cached instance becomes orphaned (deleted / re-parented).
local _instances = {}

--- [descriptorPath .. SEP .. property] = descriptorIndex — built once
--- in Init from the frozen Config.ENVIRONMENT_PROPERTIES ordering.
local _descriptorLookup = {}

-- ================================================================= helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] Environment: " .. tostring(message))
end

local function lookupKey(path, property)
    return tostring(path) .. LOOKUP_SEPARATOR .. tostring(property)
end

--- Human-readable descriptor name for logs and the track list.
local function descriptorLabel(descriptor)
    if descriptor == nil then
        return "?"
    end
    return descriptor.Label or (descriptor.Path .. "." .. descriptor.Property)
end

--- Resolve a descriptor's instance through the hot-path cache. A cached
--- instance is only trustworthy while it still has a Parent (Deleted /
--- re-parented instances report nil and force a re-resolve).
local function resolveInstance(descriptor, index)
    local cached = _instances[index]
    if cached ~= nil and cached.Parent ~= nil then
        return cached
    end
    local inst = Util.GetInstance(descriptor.Path)
    _instances[index] = inst
    return inst
end

--- Read the current live value of a descriptor (pcall: the property may
--- not exist on every class shell; a failed read must never throw into
--- the snapshot / track-creation paths). Returns nil on failure.
local function readValue(descriptor)
    local inst = Util.GetInstance(descriptor.Path)
    if inst == nil then
        return nil
    end
    local ok, value = pcall(function()
        return inst[descriptor.Property]
    end)
    if ok then
        return value
    end
    return nil
end

--- Write with pcall + warn-on-failure. One failed property must never
--- abort the whole applier pass or a restore sequence [Rule 5/6].
local function writeValue(inst, descriptor, value)
    local ok, err = pcall(function()
        inst[descriptor.Property] = value
    end)
    if not ok then
        logWarn("could not write " .. descriptorLabel(descriptor) .. ": " .. tostring(err))
    end
    return ok
end

--- Type-guard + clamp before touching the DataModel. Easing overshoot
--- (Back / Elastic) can push samples past a descriptor's authored range,
--- and a stray track can hold the wrong value type entirely — both are
--- caught here so one bad frame can never throw or corrupt Lighting.
--- Returns nil when the value cannot be applied this frame.
local function coerceValue(descriptor, value)
    if descriptor.Type == "Color" then
        if typeof(value) == "Color3" then
            return value
        end
        return nil
    end

    if type(value) ~= "number" or value ~= value then -- NaN guard
        return nil
    end

    local clamped = value
    if descriptor.Min ~= nil then
        clamped = math.max(clamped, descriptor.Min)
    end
    if descriptor.Max ~= nil then
        clamped = math.min(clamped, descriptor.Max)
    end
    return clamped
end

--- Neutral value used when neither the live world nor the snapshot can
--- supply one (fresh scenes, stripped classes).
local function fallbackValue(descriptor)
    if descriptor.Type == "Color" then
        return Color3.new(1, 1, 1)
    end
    return descriptor.Min or 0
end

--- Map a track back to its descriptor index via the frozen identity pair
--- (TargetPath + Property). Returns (index, descriptor) or (nil, nil).
local function descriptorForTrack(track)
    if track == nil then
        return nil, nil
    end
    local index = _descriptorLookup[lookupKey(track.TargetPath, track.Property)]
    if index == nil then
        return nil, nil
    end
    return index, Config.ENVIRONMENT_PROPERTIES[index]
end

--- Debug trace of the captured snapshot (Config.DEBUG only).
local function logSnapshotSummary()
    Config.Log("Environment snapshot captured", Util.TableCount(_snapshot), "of",
        #Config.ENVIRONMENT_PROPERTIES, "descriptors")
    for index, value in pairs(_snapshot) do
        local descriptor = Config.ENVIRONMENT_PROPERTIES[index]
        if descriptor ~= nil then
            if typeof(value) == "Color3" then
                Config.Log("  ", descriptorLabel(descriptor), "=", value.R, value.G, value.B)
            else
                Config.Log("  ", descriptorLabel(descriptor), "=", value)
            end
        end
    end
end

-- ============================================================== lifecycle

function Environment.Init(pluginRef, services)
    -- [Rule 1] the plugin reference arrives as a parameter; the global
    -- `plugin` is only ever touched inside MainPlugin.server.luau.
    _pluginRef = pluginRef
    _services = services

    -- Fresh session state (also guards against a re-Init in tests).
    _snapshot = {}
    _snapshotTaken = false
    _destroyed = false
    _instances = {}

    -- Freeze the path+property -> descriptor index map once. Config is a
    -- pure constants table, so this lookup never needs invalidation.
    _descriptorLookup = {}
    for index, descriptor in ipairs(Config.ENVIRONMENT_PROPERTIES) do
        _descriptorLookup[lookupKey(descriptor.Path, descriptor.Property)] = index
    end
end

function Environment.Start()
    -- [Rule 6] capture the pre-session environment exactly once, before
    -- any preview write can happen. Optional descriptors (Atmosphere)
    -- are skipped silently when the instance does not exist.
    self:Snapshot()

    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil then
        logWarn("Start called before Init or without Engine — applier not registered")
        return
    end

    -- Contract §5 wiring: the Engine calls this closure with (time, mode)
    -- on every scrub tick and playback frame; Engine:_runAppliers wraps
    -- the call in its own pcall, so a throw here cannot kill playback.
    engine:RegisterApplier("Environment", function(time, mode)
        Environment:ApplyAt(time, mode)
    end)
end

function Environment.Destroy()
    if _destroyed then
        return
    end
    -- [Rule 6] the unload path restores the pre-session environment even
    -- if Engine:Stop never ran this session. Restore is deliberately
    -- callable during teardown (no _destroyed guard inside).
    self:Restore()
    _destroyed = true

    _maid:Clean()
    table.clear(_snapshot)
    table.clear(_instances)
    table.clear(_descriptorLookup)
end

-- ================================================================ snapshot

--- [Rule 6] Capture the pre-session value of every descriptor whose
--- instance exists. Runs ONCE per session (guard flag — repeated calls
--- are no-ops) and is invoked from Start().
function Environment:Snapshot()
    if _snapshotTaken then
        return
    end

    for index, descriptor in ipairs(Config.ENVIRONMENT_PROPERTIES) do
        local inst = Util.GetInstance(descriptor.Path)
        if inst == nil then
            if descriptor.Optional then
                -- Atmosphere-family entries: absence is normal, stay quiet.
                Config.Log("Environment snapshot: optional instance absent —", descriptorLabel(descriptor))
            else
                logWarn("Snapshot: instance missing for " .. descriptorLabel(descriptor))
            end
        else
            local value = readValue(descriptor)
            if value ~= nil then
                _snapshot[index] = value
            elseif not descriptor.Optional then
                logWarn("Snapshot: could not read " .. descriptorLabel(descriptor))
            end
        end
    end

    _snapshotTaken = true
    logSnapshotSummary()
end

--- [Rule 6] Write every captured value back (pcall per property).
--- Engine:Stop calls this on every transport stop and MainPlugin calls
--- it again on the unload path; repeated restores are idempotent since
--- the snapshot is never mutated. Safe when nothing was captured.
function Environment:Restore()
    if not _snapshotTaken then
        return
    end

    local restored = 0
    for index, value in pairs(_snapshot) do
        local descriptor = Config.ENVIRONMENT_PROPERTIES[index]
        if descriptor ~= nil then
            local inst = Util.GetInstance(descriptor.Path)
            if inst ~= nil and writeValue(inst, descriptor, value) then
                restored += 1
            end
        end
    end
    Config.Log("Environment restored:", restored, "properties")
end

-- ================================================================== tracks

--- Create (or reuse) the timeline track for one Config.ENVIRONMENT_PROPERTIES
--- entry and stamp its initial key at the playhead with the live world
--- value. Returns (track, nil) on success or (nil, errorMessage).
---
--- Kind mapping (contract note): Number-typed environment properties ride
--- Kind "Environment"; Color-typed ones ride Kind "Color". Engine:EnsureTrack
--- matches on Kind+TargetPath+Property, so repeated calls for the same
--- descriptor are free after the first and simply re-stamp the key.
function Environment:CreatePropertyTrack(descriptorIndex)
    local descriptor = Config.ENVIRONMENT_PROPERTIES[descriptorIndex]
    if descriptor == nil then
        return nil, "invalid descriptor index"
    end

    local inst = Util.GetInstance(descriptor.Path)
    if inst == nil then
        if descriptor.Optional then
            -- Contract: optional descriptors whose instance is absent
            -- refuse quietly (the AddTrack popup filters them via
            -- IsDescriptorAvailable; this is the belt to those braces).
            return nil, "missing instance"
        end
        logWarn("CreatePropertyTrack: instance missing for " .. descriptorLabel(descriptor))
        return nil, "missing instance"
    end

    local kind = descriptor.Type == "Color" and "Color" or "Environment"

    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil or type(engine.EnsureTrack) ~= "function" then
        logWarn("CreatePropertyTrack: TimelineEngine unavailable")
        return nil, "engine unavailable"
    end

    local track = engine:EnsureTrack({
        Kind = kind,
        TargetPath = descriptor.Path,
        Property = descriptor.Property,
        Name = descriptorLabel(descriptor),
    })
    if track == nil then
        return nil, "track creation failed"
    end

    -- Stamp the initial key at the playhead from the live world value,
    -- falling back to the Rule 6 snapshot and then to a neutral value.
    -- Insertion goes through Engine:AddKeyWithUndo ([Rule 6] undo-aware,
    -- snapped to the timeline FPS and clamped to [0, Length]).
    local value = readValue(descriptor)
    if value == nil then
        value = _snapshot[descriptorIndex]
    end
    local coerced = coerceValue(descriptor, value)
    if coerced == nil then
        coerced = fallbackValue(descriptor)
    end
    engine:AddKeyWithUndo(track, engine.Playhead, coerced)

    return track
end

-- ================================================================= applier

--- The "Environment" playback applier (contract §5). For every enabled
--- Environment / Color track whose TargetPath+Property maps to a frozen
--- descriptor: sample the track and write the property live.
---
--- mode ("Scrub" | "Play") is accepted for the applier signature and
--- intentionally treated the same — the world is always the preview
--- target while the session is live; only Restore() reverts it.
--- Every property write is pcall-guarded inside writeValue, so one
--- failing descriptor can never abort the pass.
function Environment:ApplyAt(time, mode)
    _ = mode -- documented applier signature; Scrub and Play behave identically
    if _destroyed then
        return
    end
    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil then
        return
    end
    time = tonumber(time) or engine.Playhead

    for _, kind in ipairs(RELEVANT_KINDS) do
        for _, track in ipairs(engine:GetTracksOfKind(kind)) do
            if track.Enabled then
                local index, descriptor = descriptorForTrack(track)
                if descriptor ~= nil then
                    local inst = resolveInstance(descriptor, index)
                    if inst ~= nil then
                        local value = track:Sample(time)
                        local coerced = coerceValue(descriptor, value)
                        if coerced ~= nil then
                            writeValue(inst, descriptor, coerced)
                        end
                    end
                end
            end
        end
    end
end

-- ================================================================= queries

--- The frozen descriptor list, exposed for the MainPlugin "Add Track"
--- popup and the future properties panel. Do NOT mutate the result.
function Environment:GetDescriptors()
    return Config.ENVIRONMENT_PROPERTIES
end

--- True when descriptorIndex exists AND its instance currently resolves.
--- Optional Atmosphere descriptors are unavailable without Atmosphere —
--- the AddTrack popup uses this to hide them instead of guessing.
function Environment:IsDescriptorAvailable(descriptorIndex)
    local descriptor = Config.ENVIRONMENT_PROPERTIES[descriptorIndex]
    if descriptor == nil then
        return false
    end
    return Util.GetInstance(descriptor.Path) ~= nil
end

return Environment
