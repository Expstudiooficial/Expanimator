--[[
    ExpAnimator Studio — CutsceneRunner (Server Template)
    ------------------------------------------------------------------
    Drop-in server script embedded in exported cutscene bundles
    (Exporter.BuildRuntimeBundle). It reads the cutscene JSON from the
    sibling StringValue "Config" (or from a "ConfigJson" attribute),
    replicates the CutscenePlayerModule to all clients, creates the
    ExpAnimator_CutsceneRemote handoff event, and fires playback when a
    client requests it, the child BindableEvent "PlayCutscene" fires, or
    a ProximityPrompt is triggered.

    HOW TO USE: paste your cutscene JSON into the sibling StringValue
    named "Config". Attributes on the parent model tune behavior:
        Repeat    = true (infinite) or a number of allowed plays
        Cooldown  = seconds between plays (default 1)
        CameraOnly= true tells clients to skip rig tracks
    This is a plain runtime script — no plugin globals, no Studio APIs;
    every DataModel write is pcall-guarded.
    License: MIT (see repository root)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local REMOTE_NAME = "ExpAnimator_CutsceneRemote"
local MODULE_NAME = "CutscenePlayerModule"

local runner = script
local model = runner.Parent

-- ----------------------------------------------------------- config loading

--- Cutscene JSON source: the sibling StringValue "Config" first (both the
--- StringValue and this script are children of the bundle folder, so the
--- sibling lives under `model` — a runner-local child is accepted too for
--- hand-assembled bundles), then the "ConfigJson" attribute on the parent
--- model, then the attribute on us.
local function loadConfigJson()
    local stringValue = (model ~= nil and model:FindFirstChild("Config")) or runner:FindFirstChild("Config")
    if stringValue ~= nil and stringValue:IsA("StringValue") and #stringValue.Value > 0 then
        return stringValue.Value
    end
    if model ~= nil then
        local attr = model:GetAttribute("ConfigJson")
        if type(attr) == "string" and #attr > 0 then
            return attr
        end
    end
    local own = runner:GetAttribute("ConfigJson")
    if type(own) == "string" and #own > 0 then
        return own
    end
    return nil
end

local configJson = loadConfigJson()
local config = nil
if configJson ~= nil then
    local ok, decoded = pcall(HttpService.JSONDecode, HttpService, configJson)
    if ok and type(decoded) == "table" then
        config = decoded
    else
        warn("[ExpAnimator] CutsceneRunner: sibling Config is not valid JSON — playback disabled")
    end
else
    warn("[ExpAnimator] CutsceneRunner: no Config StringValue / ConfigJson attribute"
        .. " found — paste your cutscene JSON there")
end

-- ------------------------------------------------- replication + remote setup

--- Clone the bundled player module into ReplicatedStorage so clients can
--- require it. pcall-guarded: runtime scripts have no fallback if a parent
--- is locked.
if not ReplicatedStorage:FindFirstChild(MODULE_NAME) then
    local moduleSource = model and model:FindFirstChild(MODULE_NAME) or runner:FindFirstChild(MODULE_NAME)
    if moduleSource ~= nil and moduleSource:IsA("ModuleScript") then
        local clone = moduleSource:Clone()
        pcall(function()
            clone.Parent = ReplicatedStorage
        end)
    end
end

local remote = ReplicatedStorage:FindFirstChild(REMOTE_NAME)
if remote == nil then
    remote = Instance.new("RemoteEvent")
    remote.Name = REMOTE_NAME
    pcall(function()
        remote.Parent = ReplicatedStorage
    end)
end

--- Server-side trigger surface: a BindableEvent child named "PlayCutscene"
--- lets other server scripts start this cutscene programmatically.
local bindable = runner:FindFirstChild("PlayCutscene")
if bindable == nil then
    bindable = Instance.new("BindableEvent")
    bindable.Name = "PlayCutscene"
    pcall(function()
        bindable.Parent = runner
    end)
end

-- -------------------------------------------------------------- play control

local repeatSetting = model ~= nil and model:GetAttribute("Repeat") or nil
local cooldown = model ~= nil and model:GetAttribute("Cooldown") or nil
if type(cooldown) ~= "number" then
    cooldown = 1
end
local cameraOnly = model ~= nil and model:GetAttribute("CameraOnly") == true

local lastPlayStart = 0
local playCount = 0

--- Cooldown + repeat gate shared by every trigger path.
local function canPlayNow(now)
    if now - lastPlayStart < cooldown then
        return false
    end
    if type(repeatSetting) == "number" and playCount >= repeatSetting then
        return false
    end
    return true
end

local function startCutscene()
    if config == nil then
        return
    end
    local now = os.clock()
    if not canPlayNow(now) then
        return
    end
    lastPlayStart = now
    playCount += 1
    remote:FireAllClients("start", config, cameraOnly)
end

bindable.Event:Connect(startCutscene)

-- client handoff: clients request playback, or ask for a stop broadcast
remote.OnServerEvent:Connect(function(player, action)
    if action == "request" and config ~= nil then
        remote:FireClient(player, "start", config, cameraOnly)
    elseif action == "stop" then
        remote:FireAllClients("stop")
    end
end)

-- ProximityPrompt support: trigger on interaction when one is present
local prompt = model ~= nil and model:FindFirstChildWhichIsA("ProximityPrompt", true) or nil
if prompt ~= nil then
    prompt.Triggered:Connect(startCutscene)
end
