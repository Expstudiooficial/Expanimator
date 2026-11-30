--[[
    ExpAnimator Studio — PoseLibrary
    ------------------------------------------------------------------
    Named-pose library: captures a bound rig's current animTransform map
    (joint -> CFrame) under a user-visible name, then lets the UI browse,
    re-apply, stamp-to-timeline or delete those poses. Persistence uses
    ONLY the injected pluginRef:GetSetting/SetSetting (zero-dependency
    storage — a Folder instance would pollute the DataModel and violate
    Section 1, Rule 6). Every write to the rig itself goes through
    RigController:ApplyPose / Engine:AddKeyWithUndo, so this module never
    touches ChangeHistoryService or the frozen restC0 snapshots (Rule 3).
    License: MIT (see repository root)
]]

local Signal = require(script.Parent.Parent.Core.Signal)
local Util = require(script.Parent.Parent.Core.Util)

local PoseLibrary = {}
PoseLibrary.Name = "PoseLib"

--- Fired after the library contents change (save / delete / reload) so
--- the pose browser panel can rebuild its list.
PoseLibrary.PosesChanged = Signal.new()

local _pluginRef = nil -- [Rule 1] injected reference; the global is never read here
local _services = nil

-- Library records: [poseName] = {
--   Name, RigName, JointCount, Created (os.time), Pose = { ["M:.."/"B:.."/"P:.."] -> CFrame }
-- }
local _library = {}
local _clipboard = nil -- { Pose = poseMap, RigName = string } or nil

-- Plugin-settings key. A single versioned document keeps the number of
-- stored settings to one (plugin settings are read/written as a whole).
local SETTING_KEY = "ExpAnimatorStudio_PoseLibrary"
local FORMAT_VERSION = 1

-- ============================================================== lifecycle

function PoseLibrary.Init(pluginRef, services)
    _pluginRef = pluginRef
    _services = services
    -- Introspection mirrors (same convention as the other controllers):
    -- sibling diagnostics can read who was injected without reaching the
    -- require cache.
    PoseLibrary._pluginRef = pluginRef
    PoseLibrary._services = services

    loadFromSettings()
end

function PoseLibrary.Start()
    -- Nothing to wire: the library is a pure state container; persistence
    -- happens synchronously on every mutation and at Init.
end

function PoseLibrary.Destroy()
    -- Plugin settings survive the plugin session, so nothing needs to be
    -- flushed here — just drop live references so no teardown-order bug
    -- can call back into a half-destroyed module.
    _library = {}
    _clipboard = nil
    _services = nil
    _pluginRef = nil
    PoseLibrary._services = nil
    PoseLibrary._pluginRef = nil
    PoseLibrary.PosesChanged:Destroy()
end

-- ============================================================ persistence

--- Decode one serialized pose entry back into a runtime record.
local function decodePose(name, entry)
    if type(entry) ~= "table" or type(entry.Pose) ~= "table" then
        return nil
    end
    local pose = {}
    for key, packed in pairs(entry.Pose) do
        if type(packed) == "table" then
            local cf = Util.TableToCFrame(packed)
            if cf ~= nil then
                pose[key] = cf
            end
        end
    end
    return {
        Name = name,
        RigName = tostring(entry.RigName or "?"),
        JointCount = tonumber(entry.JointCount) or 0,
        Created = tonumber(entry.Created) or 0,
        Pose = pose,
    }
end

--- Read the persisted snapshot out of plugin settings. All Studio calls
--- are pcall-guarded: GetSetting can throw in edge environments (e.g.
--- during Unloading) and a storage failure must never break plugin boot.
local function loadFromSettings()
    if _pluginRef == nil then
        return
    end
    local ok, data = pcall(function()
        return _pluginRef:GetSetting(SETTING_KEY)
    end)
    if not ok or type(data) ~= "table" or type(data.Poses) ~= "table" then
        return -- first run or unreadable snapshot: start from an empty library
    end

    local loaded = {}
    for name, entry in pairs(data.Poses) do
        local record = decodePose(tostring(name), entry)
        if record ~= nil then
            loaded[record.Name] = record
        end
    end
    _library = loaded
    PoseLibrary.PosesChanged:Fire()
end

--- Write the whole library back into plugin settings. SetSetting is
--- called as a whole-document replace; a failure here is warned about
--- but never propagates (a failed save must not abort the user action
--- that triggered it).
local function persist()
    if _pluginRef == nil then
        return false
    end

    local snapshot = { Format = FORMAT_VERSION, Poses = {} }
    for name, record in pairs(_library) do
        local packedPose = {}
        for key, cf in pairs(record.Pose) do
            packedPose[key] = Util.CFrameToTable(cf)
        end
        snapshot.Poses[name] = {
            Name = name,
            RigName = record.RigName,
            JointCount = record.JointCount,
            Created = record.Created,
            Pose = packedPose,
        }
    end

    local ok, err = pcall(function()
        _pluginRef:SetSetting(SETTING_KEY, snapshot)
    end)
    if not ok then
        warn("[ExpAnimator] PoseLibrary: persisting poses failed: " .. tostring(err))
        return false
    end
    return true
end

-- ============================================================== helpers

local function sortedNames(filter)
    local out = {}
    for name, record in pairs(_library) do
        if filter == nil or filter(record) then
            table.insert(out, name)
        end
    end
    table.sort(out, function(a, b)
        return string.lower(a) < string.lower(b)
    end)
    return out
end

local function getRigName(rigId)
    if _services == nil or _services.Rigs == nil or rigId == nil then
        return nil
    end
    local rig = _services.Rigs.GetRig(rigId)
    if rig == nil or rig.Model == nil then
        return nil
    end
    return rig.Model.Name
end

--- Stamp every "M:"/"B:" entry of a poseMap onto the matching Motor/Bone
--- track at the playhead. Undo-awareness is delegated to
--- Engine:AddKeyWithUndo, which owns the internal Rule-6 undo stack —
--- this module intentionally never touches ChangeHistoryService, the
--- same policy as every other posing feature.
local function stampPose(rigId, poseMap)
    if _services == nil or _services.Engine == nil or type(poseMap) ~= "table" then
        return 0
    end
    local playhead = _services.Engine.Playhead
    local stamped = 0

    for key, animTransform in pairs(poseMap) do
        local prefix = string.sub(key, 1, 2)
        local target = string.sub(key, 3)
        local kind = nil
        if prefix == "M:" then
            kind = "Motor"
        elseif prefix == "B:" then
            kind = "Bone"
        end
        if kind ~= nil and typeof(animTransform) == "CFrame" then
            local track = _services.Engine:FindTrack(function(t)
                return t.Kind == kind and t.RigId == rigId and t.RigTarget == target
            end)
            if track ~= nil and track.Enabled then
                _services.Engine:AddKeyWithUndo(track, playhead, animTransform)
                stamped += 1
            end
        end
    end
    return stamped
end

-- ============================================================ public API

--- Names of poses belonging to the given rig (matched cross-session by
--- the rig MODEL name — rigIds are session-local and never persisted).
--- Unknown/nil rigId returns every pose name.
function PoseLibrary.GetPoseNames(rigId)
    local rigName = getRigName(rigId)
    if rigName == nil then
        return sortedNames(nil)
    end
    return sortedNames(function(record)
        return record.RigName == rigName
    end)
end

--- Capture the current pose of a bound rig under `name`. Grabs the
--- animTransform map through Rigs:GetCurrentPose (Edit: restC0:Inverse()*C0,
--- Play: Transform — Rule 3 handled there, not here).
function PoseLibrary.SavePose(rigId, name)
    if type(name) ~= "string" or string.match(name, "^%s*$") ~= nil then
        return false, "PoseNameEmpty"
    end
    local rigName = getRigName(rigId)
    if rigName == nil then
        return false, "NotARig"
    end
    local pose = _services.Rigs.GetCurrentPose(rigId)
    if pose == nil or next(pose) == nil then
        return false, "NotARig"
    end

    local count = 0
    for _ in pairs(pose) do
        count += 1
    end

    _library[name] = {
        Name = name,
        RigName = rigName,
        JointCount = count,
        Created = os.time(),
        Pose = pose,
    }
    persist()
    PoseLibrary.PosesChanged:Fire()
    return true
end

--- Flat list for the pose browser: { {Name=, RigName=, JointCount=, Created=} },
--- sorted case-insensitively by name.
function PoseLibrary.ListPoses()
    local out = {}
    for _, name in ipairs(sortedNames(nil)) do
        local record = _library[name]
        table.insert(out, {
            Name = record.Name,
            RigName = record.RigName,
            JointCount = record.JointCount,
            Created = os.date("%Y-%m-%d %H:%M", record.Created),
        })
    end
    return out
end

--- Remove a stored pose by name.
function PoseLibrary.DeletePose(name)
    if _library[name] == nil then
        return false
    end
    _library[name] = nil
    persist()
    PoseLibrary.PosesChanged:Fire()
    return true
end

--- Viewport-only application: drives the rig through
--- RigController:ApplyPose (the Rule-3 Edit-vs-Play channel owner).
--- Writes NO keys and touches NO undo stack.
function PoseLibrary.ApplyToRig(rigId, name)
    local record = _library[name]
    if record == nil or _services == nil or _services.Rigs == nil then
        return false, "PoseMissing"
    end
    if _services.Rigs.GetRig(rigId) == nil then
        return false, "NotARig"
    end
    _services.Rigs.ApplyPose(rigId, record.Pose)
    return true
end

--- Contract alias used by earlier UI drafts; identical to ApplyToRig.
function PoseLibrary.ApplyPose(rigId, name)
    return PoseLibrary.ApplyToRig(rigId, name)
end

--- Stamp a stored pose onto the Motor/Bone tracks of this rig at the
--- playhead (writes/updates keys, undo-aware via the engine stack).
--- Returns the number of stamped keys.
function PoseLibrary.StampToTimeline(rigId, name)
    local record = _library[name]
    if record == nil then
        return 0
    end
    if _services == nil or _services.Rigs == nil or _services.Rigs.GetRig(rigId) == nil then
        return 0
    end
    return stampPose(rigId, record.Pose)
end

--- Clipboard capture: snapshot the rig's CURRENT pose (not a stored one)
--- so it can be pasted onto another rig later.
function PoseLibrary.CopyPose(rigId)
    if _services == nil or _services.Rigs == nil then
        return false, "NotARig"
    end
    local pose = _services.Rigs.GetCurrentPose(rigId)
    if pose == nil or next(pose) == nil then
        return false, "NotARig"
    end
    _clipboard = {
        Pose = pose,
        RigName = getRigName(rigId) or "?",
    }
    return true
end

--- Paste the clipboard pose onto a rig: viewport-only apply by default,
--- or one key per Motor/Bone entry at the playhead when
--- `stampToTimeline` is truthy.
function PoseLibrary.PastePose(rigId, stampToTimeline)
    if _clipboard == nil or type(_clipboard.Pose) ~= "table" then
        return false, "PoseMissing"
    end
    if _services == nil or _services.Rigs == nil then
        return false, "NotARig"
    end
    if _services.Rigs.GetRig(rigId) == nil then
        return false, "NotARig"
    end

    _services.Rigs.ApplyPose(rigId, _clipboard.Pose)
    if stampToTimeline then
        stampPose(rigId, _clipboard.Pose)
    end
    return true
end

return PoseLibrary
