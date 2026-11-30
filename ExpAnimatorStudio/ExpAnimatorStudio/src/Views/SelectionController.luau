--[[
    ExpAnimator Studio — SelectionController
    ------------------------------------------------------------------
    Front-end to Studio's SelectionService and the suite's single
    source of "what does the user actually have selected" (Section 1,
    Rule 5 owner of selection flows). Every read passes through
    GetFiltered(), which strips:

      * nil entries (holes in the raw selection list),
      * workspace.Terrain (a BasePart subclass that must never animate),
      * instances with .Locked == true,
      * classes outside the supported set (Model, BasePart, Bone,
        Motor6D, Attachment, KeyframeSequence, Sound, Folder),
      * the suite's own artifacts: gizmo proxy parts riding
        workspace.CurrentCamera, preview sound clones (Config.SOUND_PREFIX*,
        Config.SOUND_LAYER_NAME) and the named Config.PROXY_NAMES parts.

    Clicking empty sky or background yields an empty table — never an
    error [Rule 5]. Changed re-broadcasts a fresh filtered snapshot
    whenever Studio's selection changes, so panels and RigController
    never see our own adornments. SelectionService calls are
    plugin-security APIs and are wrapped in pcall; the global `plugin`
    is never touched (Rule 1).
    License: MIT (see repository root)
]]

local SelectionService = game:GetService("Selection")

local Maid = require(script.Parent.Parent.Core.Maid)
local Signal = require(script.Parent.Parent.Core.Signal)
local Config = require(script.Parent.Parent.Core.Config)
local Util = require(script.Parent.Parent.Core.Util)

local Selections = {}
Selections.Name = "Selections"

--- Fired with (filtered: {Instance}) whenever Studio's selection
--- changes. The payload is already filtered — consumers can index it
--- blindly without re-checking for Terrain / proxies / locked parts.
Selections.Changed = Signal.new()

-- ============================================================== constants

--- The ONLY classes allowed through the filter. Everything else (Lights,
--- scripts, guis, test objects, stray widgets) is treated as junk and
--- dropped before any panel or controller sees it.
local ALLOWED_CLASSES = {
    Model = true,
    BasePart = true,   -- Part / MeshPart / UnionOperation / CornerWedgePart
    Bone = true,
    Motor6D = true,
    Attachment = true,
    KeyframeSequence = true,
    Sound = true,
    Folder = true,
}

--- Exact-name blocklist built from Config: our proxy parts and the
--- hidden preview sound layer must never enter a selection flow.
local _bannedNames = {}
for _, name in pairs(Config.PROXY_NAMES) do
    _bannedNames[name] = true
end
_bannedNames[Config.SOUND_LAYER_NAME] = true

local _soundPrefix = Config.SOUND_PREFIX
local _soundPrefixLength = #_soundPrefix

-- ================================================================== state

local _pluginRef = nil -- [Rule 1] captured reference; the global is never read here
local _services = nil
local _maid = Maid.new("SelectionController")

-- ================================================================= helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] Selections: " .. tostring(message))
end

--- [Rule 5] Locked lives on PVInstance-family classes; reading it on
--- other classes throws, so the read is wrapped and any failure is
--- treated as "not locked". A locked Part is animation-hostile and is
--- filtered out like Terrain.
local function isLocked(inst)
    local ok, locked = pcall(function()
        return inst.Locked
    end)
    return ok and locked == true
end

--- Exact-name and prefix-name blocklist check. Covers GizmoManager
--- proxies (Config.PROXY_NAMES) and every preview sound clone the
--- AudioController names with the Config.SOUND_PREFIX prefix.
local function isBannedName(inst)
    local name = inst.Name
    if _bannedNames[name] then
        return true
    end
    return string.sub(name, 1, _soundPrefixLength) == _soundPrefix
end

--- Gizmo proxy parts ride workspace.CurrentCamera (the Rule 5 bone /
--- attachment adornment workaround), so anything parented under the
--- camera belongs to the suite, never to the user's scene graph.
local function isInsideCameraHost(inst)
    local ok, camera = pcall(function()
        return workspace.CurrentCamera
    end)
    if not ok or camera == nil then
        return false
    end
    local okDescendant, isDescendant = pcall(inst.IsDescendantOf, inst, camera)
    return okDescendant and isDescendant == true
end

--- Class gate against ALLOWED_CLASSES. Terrain was already excluded by
--- the caller (it IsA("BasePart") but is explicitly banned).
local function isAllowedClass(inst)
    for className in pairs(ALLOWED_CLASSES) do
        local ok, matches = pcall(inst.IsA, inst, className)
        if ok and matches then
            return true
        end
    end
    return false
end

--- The single filter predicate. Nil-tolerant end to end: every fragile
--- access (property read, IsA, ancestry) is pcall-wrapped, and the
--- whole filter returns false rather than throwing on anything weird.
local function passesFilter(inst)
    if typeof(inst) ~= "Instance" then
        return false
    end
    if inst == workspace.Terrain then
        return false -- Terrain animates nothing; it is never a valid target
    end
    if isBannedName(inst) then
        return false -- our own gizmo proxies / preview clones [Rule 5]
    end
    if isLocked(inst) then
        return false -- authors lock parts precisely to keep tools off them
    end
    if isInsideCameraHost(inst) then
        return false -- suite-owned camera children (proxy hosts)
    end
    return isAllowedClass(inst)
end

--- Walk upward for the nearest Model that Util.IsRigModel accepts.
--- Needed when the user selects a MeshPart or Motor inside a rig: the
--- rig binding still wants the enclosing rig model, not the joint.
local function findRigAncestor(inst)
    local current = (inst ~= nil and typeof(inst) == "Instance") and inst.Parent or nil
    while current ~= nil and current ~= game do
        if current:IsA("Model") and Util.IsRigModel(current) then
            return current
        end
        current = current.Parent
    end
    return nil
end

--- Debug trace of a filtered snapshot (Config.DEBUG only).
local function logFilteredSnapshot(filtered)
    Config.Log("Selections:GetFiltered ->", #filtered, "instance(s)")
end

-- ============================================================= public API

--- The filtered Studio selection. Returns a NEW array every call; nil-
--- tolerant by design ([Rule 5]): SelectionService:Get() itself is
--- pcall-wrapped so a restricted context or a Studio hiccup degrades
--- to an empty table, and an empty-sky click lands here as {}.
function Selections:GetFiltered()
    local ok, raw = pcall(SelectionService.Get, SelectionService)
    if not ok or type(raw) ~= "table" then
        return {}
    end

    local filtered = {}
    for index = 1, #raw do
        local inst = raw[index]
        if inst ~= nil and passesFilter(inst) then
            table.insert(filtered, inst)
        end
    end

    logFilteredSnapshot(filtered)
    return filtered
end

--- First filtered instance that is a rig model (Humanoid or
--- AnimationController inside), or the nearest rig-model ancestor of
--- any filtered instance. nil when nothing rig-like is selected.
function Selections:GetRigModel()
    for _, inst in ipairs(self:GetFiltered()) do
        if Util.IsRigModel(inst) then
            return inst
        end
        local ancestor = findRigAncestor(inst)
        if ancestor ~= nil then
            return ancestor
        end
    end
    return nil
end

--- Safe SelectionService:Set wrapper. Accepts an array of instances or
--- a single instance; nil / empty clears the selection. Never throws.
function Selections:Select(insts)
    local list = {}
    if typeof(insts) == "Instance" then
        list[1] = insts
    elseif type(insts) == "table" then
        for index = 1, #insts do
            if typeof(insts[index]) == "Instance" then
                table.insert(list, insts[index])
            end
        end
    end

    -- [Rule 5] SelectionService:Set is a plugin-security call: pcall it
    -- so a denied context degrades to a warn instead of an error dialog.
    local ok, err = pcall(SelectionService.Set, SelectionService, list)
    if not ok then
        logWarn("Select failed: " .. tostring(err))
        return false
    end
    return true
end

-- ============================================================== lifecycle

function Selections.Init(pluginRef, services)
    -- [Rule 1] the plugin reference arrives as a parameter; the global
    -- `plugin` is only ever touched inside MainPlugin.server.luau.
    _pluginRef = pluginRef
    _services = services
end

function Selections.Start()
    -- [Rule 5] SelectionChanged is a plugin-security signal: guard the
    -- connect itself so a context without permissions degrades to a
    -- one-time warn instead of killing module Start.
    local ok, err = pcall(function()
        _maid:GiveTask(SelectionService.SelectionChanged:Connect(function()
            -- Re-filter on every change so the payload is always the
            -- current, sanitized view (never the raw selection).
            Selections.Changed:Fire(Selections:GetFiltered())
        end))
    end)
    if not ok then
        logWarn("SelectionService unavailable — Changed will not fire (" .. tostring(err) .. ")")
    end
end

function Selections.Destroy()
    _maid:Clean()
    Selections.Changed:Destroy()
end

return Selections
