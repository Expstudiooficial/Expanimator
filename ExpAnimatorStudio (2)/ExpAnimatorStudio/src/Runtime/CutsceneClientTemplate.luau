--[[
    ExpAnimator Studio — CutsceneClient (LocalScript Template)
    ------------------------------------------------------------------
    Drop-in client script embedded in exported cutscene bundles. It waits
    for the server handoff RemoteEvent, requires the replicated
    CutscenePlayerModule, plays the cutscene on the "start" payload, and
    restores the camera afterwards (the player module owns the camera
    snapshot/restore; this template just guarantees Stop on death,
    respawn, server stop and manual skip).

    SKIP: press X (Enum.KeyCode.X) during playback. This is a plain
    UserInputService.InputBegan connection — legal here because this runs
    in a real game, not inside the plugin DockWidget (Section 1 Rule 2
    only governs widget-surface input).
    License: MIT (see repository root)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")

local REMOTE_NAME = "ExpAnimator_CutsceneRemote"
local MODULE_NAME = "CutscenePlayerModule"
local SKIP_KEY = Enum.KeyCode.X

local remote = ReplicatedStorage:WaitForChild(REMOTE_NAME, 15)
local moduleTemplate = ReplicatedStorage:WaitForChild(MODULE_NAME, 15)
if remote == nil or moduleTemplate == nil then
    warn("[ExpAnimator] CutsceneClient: remote or player module missing — template idling")
    return
end

local CutscenePlayer = require(moduleTemplate)
local localPlayer = Players.LocalPlayer

-- ------------------------------------------------------------- playback state

local activePlayer = nil

local function stopActive()
    if activePlayer ~= nil then
        local player = activePlayer
        activePlayer = nil
        -- Stop() restores the camera snapshot built into the player module
        player:Stop()
        player:Destroy()
    end
end

--- Per-player rig path resolution: config.Rigs = { {Id =, Path =} } with
--- absolute "game.Workspace..." paths. Falls back to the first rig-like
--- model under workspace when the stored path does not resolve.
local function resolveRigRoot(config)
    local rigs = type(config) == "table" and config.Rigs or nil
    if type(rigs) == "table" and type(rigs[1]) == "table" and type(rigs[1].Path) == "string" then
        local segments = {}
        for segment in string.gmatch(rigs[1].Path, "[^.]+") do
            table.insert(segments, segment)
        end
        local leaf = segments[#segments]
        if leaf ~= nil then
            local resolved = workspace:FindFirstChild(leaf, true)
            if resolved ~= nil and resolved:IsA("Model") then
                return resolved
            end
        end
    end
    for _, descendant in ipairs(workspace:GetChildren()) do
        local isRig = descendant:IsA("Model")
            and (descendant:FindFirstChildOfClass("Humanoid") ~= nil
                or descendant:FindFirstChildOfClass("AnimationController") ~= nil)
        if isRig then
            return descendant
        end
    end
    return nil
end

local function playCutscene(config, cameraOnly)
    stopActive()
    if type(config) ~= "table" then
        return
    end
    local options = {
        RigRoot = resolveRigRoot(config),
        CameraOnly = cameraOnly == true,
        SkipAudio = false,
    }
    activePlayer = CutscenePlayer.new(config, options)
    activePlayer.Finished:Connect(function()
        stopActive()
    end)
    activePlayer:Play()
end

-- --------------------------------------------------------------- remote hookup

remote.OnClientEvent:Connect(function(action, config, cameraOnly)
    if action == "start" then
        playCutscene(config, cameraOnly)
    elseif action == "stop" then
        stopActive()
    end
end)

--- Request playback once the server listener is up. A single delayed
--- request avoids hammering the remote; a Heartbeat accumulator provides
--- the delay without deprecated scheduling calls.
local requestElapsed = 0
local requestSent = false
local requestConnection = RunService.Heartbeat:Connect(function(deltaTime)
    if requestSent then
        requestConnection:Disconnect()
        requestConnection = nil
        return
    end
    requestElapsed += deltaTime
    if requestElapsed >= 1.5 then
        requestSent = true
        remote:FireServer("request")
    end
end)

-- ------------------------------------------------------- skip + life cycle

-- Manual skip: plain InputBegan (in-game LocalScript — Rule 2 does not apply)
UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if input.KeyCode == SKIP_KEY and activePlayer ~= nil then
        stopActive()
    end
end)

-- Camera control must never survive a character swap or despawn
localPlayer.CharacterAdded:Connect(stopActive)
localPlayer.CharacterRemoving:Connect(stopActive)
