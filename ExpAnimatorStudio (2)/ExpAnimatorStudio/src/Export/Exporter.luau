--[[
    ExpAnimator Studio — Exporter
    ------------------------------------------------------------------
    Turns the timeline into deliverables: a Roblox KeyframeSequence built
    from sampled Motor-track poses (via Rigs:SamplePoseAt / TrackModel:Sample),
    plus the runtime cutscene bundle (Config JSON + runtime script sources).
    Enforces Section 1 Rule 1 (the plugin is only ever touched through the
    injected pluginRef) and Rule 6 (every DataModel mutation is wrapped in
    services.History.Record).
    License: MIT (see repository root)
]]

local M = {}
M.Name = "Exporter"

-- ------------------------------------------------------------------ state

local _pluginRef = nil
local _services = nil

--- Workspace folder used when a file-save prompt is unavailable; the user
--- copies the KeyframeSequence out of it manually.
local EXPORT_FOLDER_NAME = "ExpAnimatorStudio_Exports"

--- Runtime script sources, injected by MainPlugin at Init time
--- (GetRuntimeSources / SetRuntimeSources — see INTERFACES §7).
M.RuntimeSources = { Module = "", Runner = "", Client = "" }

-- ------------------------------------------------------------------ enums

--- Our Config.ANIMATION_PRIORITIES strings -> Roblox priority enum.
local PRIORITY_ENUM = {
    Core = Enum.AnimationPriority.Core,
    Idle = Enum.AnimationPriority.Idle,
    Movement = Enum.AnimationPriority.Movement,
    Action = Enum.AnimationPriority.Action,
}

--- KeyframeSequence poses support a much smaller easing palette than the
--- timeline; everything not representable collapses onto Linear.
local POSE_EASING_STYLE = {
    Linear = Enum.PoseEasingStyle.Linear,
    Constant = Enum.PoseEasingStyle.Constant,
    Elastic = Enum.PoseEasingStyle.Elastic,
    Bounce = Enum.PoseEasingStyle.Bounce,
}

local POSE_EASING_DIRECTION = {
    In = Enum.PoseEasingDirection.In,
    Out = Enum.PoseEasingDirection.Out,
    InOut = Enum.PoseEasingDirection.InOut,
}

--- Candidate persistence entry points probed on the injected pluginRef.
--- None of these is guaranteed across Studio versions and none of them can
--- serialize an Instance on its own (PromptExportFile* want a path STRING;
--- the legacy PromptSaveFile* pair saved no content and could falsely
--- report success, silently dropping the sequence). Every probe is
--- existence-checked AND pcall-guarded; ExportKeyframeSequence only trusts
--- a candidate that leaves the instance PARENTED, otherwise the
--- workspace-folder copy path below guarantees the export is never lost.
local PERSIST_CANDIDATES = {
    "PromptExportFile",
    "PromptExportFileAsync",
}

-- ================================================================ lifecycle

function M.Init(pluginRef, services)
    -- [Rule 1] the plugin reference arrives as a parameter; the global
    -- `plugin` is only ever captured inside MainPlugin.server.luau.
    _pluginRef = pluginRef
    _services = services
end

function M.Start()
    -- Self-load the runtime template sources. The three templates live in
    -- the plugin tree as inert ModuleScripts (they must never execute on
    -- their own — an installed plugin runs every Script/LocalScript in its
    -- tree, which is exactly what a "template" must never do). Bundles are
    -- built by copying these Source strings into fresh Script instances.
    -- A caller may still override them via SetRuntimeSources afterwards.
    local ok, err = pcall(function()
        local runtimeRoot = script.Parent.Parent:FindFirstChild("Runtime")
        if runtimeRoot == nil then
            return
        end
        local playerModule = runtimeRoot:FindFirstChild("CutscenePlayerModule")
        local runnerTemplate = runtimeRoot:FindFirstChild("CutsceneRunnerTemplate")
        local clientTemplate = runtimeRoot:FindFirstChild("CutsceneClientTemplate")
        local sources = {
            Module = playerModule and playerModule.Source or "",
            Runner = runnerTemplate and runnerTemplate.Source or "",
            Client = clientTemplate and clientTemplate.Source or "",
        }
        if sources.Module ~= "" and sources.Runner ~= "" and sources.Client ~= "" then
            M.SetRuntimeSources(sources)
        end
    end)
    if not ok then
        -- Source reading failed on an unexpected install layout; bundles
        -- built later will report ExportNoRuntimeSources via the dialog.
        warn("[ExpAnimator Studio] Runtime template sources unavailable: " .. tostring(err))
    end
end

function M.Destroy()
    _pluginRef = nil
    _services = nil
end

-- ================================================================= helpers

local function getEngine()
    return _services ~= nil and _services.Engine or nil
end

local function getRigs()
    return _services ~= nil and _services.Rigs or nil
end

--- All enabled Motor tracks bound to this rig, in Engine track order.
local function collectMotorTracks(rigId)
    local engine = getEngine()
    local result = {}
    if engine == nil or type(engine.GetTracks) ~= "function" then
        return result
    end
    for _, track in ipairs(engine:GetTracks()) do
        if track.Kind == "Motor" and track.RigId == rigId and track.Enabled and track:KeyCount() > 0 then
            table.insert(result, track)
        end
    end
    return result
end

--- All enabled Bone tracks bound to this rig — they are collected only to
--- be reported: a KeyframeSequence cannot represent Bones (§7 contract).
local function collectBoneTrackNames(rigId)
    local engine = getEngine()
    local names = {}
    if engine == nil or type(engine.GetTracks) ~= "function" then
        return names
    end
    for _, track in ipairs(engine:GetTracks()) do
        if track.Kind == "Bone" and track.RigId == rigId and track.Enabled and track:KeyCount() > 0 then
            table.insert(names, track.RigTarget or track.Name)
        end
    end
    return names
end

--- Sorted union of the Motor-track key times for this rig. 0 and the
--- timeline Length are added as boundary frames; both duplicate the clamped
--- sample values at those instants, so the visual result is identical while
--- guaranteeing the exported animation covers its full declared span.
local function collectKeyTimes(motorTracks, length)
    local seen = {}
    local times = {}
    local epsilon = 1e-3
    for _, track in ipairs(motorTracks) do
        for _, key in ipairs(track:GetKeys()) do
            if seen[key.Time] == nil then
                seen[key.Time] = true
                table.insert(times, key.Time)
            end
        end
    end
    if #times > 0 then
        if seen[0] == nil then
            seen[0] = true
            table.insert(times, 0)
        end
        if length > 0 and seen[length] == nil then
            seen[length] = true
            table.insert(times, length)
        end
    end
    table.sort(times, function(a, b)
        return a < b
    end)
    -- Drop times that collapse onto their predecessor (float drift guard).
    local cleaned = {}
    local previous = nil
    for _, t in ipairs(times) do
        if previous == nil or (t - previous) > epsilon then
            table.insert(cleaned, t)
            previous = t
        end
    end
    return cleaned
end

--- Root part for the Pose hierarchy: PrimaryPart, else the classic
--- HumanoidRootPart, else the Part0 of the first motor.
local function resolveRootPartName(rigId, motorTracks)
    local rigs = getRigs()
    if rigs ~= nil then
        for _, rig in ipairs(rigs:GetRigs()) do
            if rig.Id == rigId and rig.Model ~= nil then
                local primary = rig.Model.PrimaryPart
                if primary ~= nil then
                    return primary.Name
                end
                local humanoidRoot = rig.Model:FindFirstChild("HumanoidRootPart", true)
                if humanoidRoot ~= nil then
                    return humanoidRoot.Name
                end
                break
            end
        end
    end
    for _, track in ipairs(motorTracks) do
        local motor = rigs ~= nil and rigs:GetMotor(rigId, track.RigTarget) or nil
        if motor ~= nil and motor.Part0 ~= nil then
            return motor.Part0.Name
        end
    end
    return "HumanoidRootPart"
end

--- Easing metadata for a pose: read from the motor track's key at `time`
--- (exact hit), defaulting to Linear/Out when the time is a boundary frame.
local function easingForTrackAt(track, time)
    local style, direction = "Linear", "Out"
    if track ~= nil then
        local key = track:KeyAt(time)
        if key ~= nil then
            style = key.EasingStyle or style
            direction = key.EasingDirection or direction
        end
    end
    return POSE_EASING_STYLE[style] or Enum.PoseEasingStyle.Linear,
        POSE_EASING_DIRECTION[direction] or Enum.PoseEasingDirection.Out
end

-- ==================================================== KeyframeSequence export

--- Build the full KeyframeSequence for one rig. Must run inside
--- History.Record (Rule 6): it samples tracks, creates instances and
--- parents them into the DataModel.
local function buildKeyframeSequence(rigId, displayName, priority, loop)
    local rigs = getRigs()
    if rigs == nil or type(rigs.SamplePoseAt) ~= "function" then
        return nil, "RigController unavailable"
    end
    if rigs.SamplePoseAt(rigId, 0) == nil then
        return nil, string.format("No bound rig with id '%s'", tostring(rigId))
    end

    local engine = getEngine()
    local length = engine ~= nil and engine.Length or 0
    local motorTracks = collectMotorTracks(rigId)
    if #motorTracks == 0 then
        return nil, "No Motor keys on this rig — nothing to export"
    end

    -- Bone channels are reported, not exported (KeyframeSequence limitation).
    local boneNames = collectBoneTrackNames(rigId)
    if #boneNames > 0 then
        warn(("[ExpAnimator] Bone tracks skipped in export: %s"):format(table.concat(boneNames, ", ")))
    end

    local trackByTarget = {}
    for _, track in ipairs(motorTracks) do
        trackByTarget[track.RigTarget] = track
    end

    local rootPartName = resolveRootPartName(rigId, motorTracks)
    local jointNames = rigs:GetJointNames(rigId)
    local keyframeTimes = collectKeyTimes(motorTracks, length)

    local keyframeSequence = Instance.new("KeyframeSequence")
    keyframeSequence.Name = displayName
    keyframeSequence.Loop = loop == true
    keyframeSequence.Priority = PRIORITY_ENUM[priority] or Enum.AnimationPriority.Action

    for index, time in ipairs(keyframeTimes) do
        -- Public sampling API (§3): the pose map aggregates every Motor/Bone
        -- track of the rig blended at this instant. SamplePoseAt is
        -- dot-defined on RigController — a colon call would bind the module
        -- table as rigId and export an empty pose map.
        local poseMap = rigs.SamplePoseAt(rigId, time)

        local rootPose = Instance.new("Pose")
        rootPose.Name = rootPartName
        rootPose.CFrame = CFrame.identity
        rootPose.Weight = 1
        rootPose.EasingStyle = Enum.PoseEasingStyle.Linear
        rootPose.EasingDirection = Enum.PoseEasingDirection.Out

        for _, jointName in ipairs(jointNames) do
            local anim = poseMap ~= nil and poseMap["M:" .. jointName] or nil
            local motor = rigs:GetMotor(rigId, jointName)
            if anim ~= nil and typeof(anim) == "CFrame" and motor ~= nil then
                local pose = Instance.new("Pose")
                -- Poses are addressed by the part they drive (Part1), which is
                -- how the Roblox animation system matches them at playback.
                pose.Name = (motor.Part1 ~= nil and motor.Part1.Name) or jointName
                pose.CFrame = anim
                pose.Weight = 1
                pose.EasingStyle, pose.EasingDirection = easingForTrackAt(trackByTarget[jointName], time)
                pose.Parent = rootPose
            end
        end

        local keyframe = Instance.new("Keyframe")
        keyframe.Name = string.format("Key%03d", index)
        keyframe.Time = time
        rootPose.Parent = keyframe
        keyframe.Parent = keyframeSequence
    end

    return keyframeSequence, nil
end

--- Try every known prompt-style persistence entry point on the injected
--- pluginRef. [Rule 1] only pluginRef is consulted — never the global.
local function tryPromptPersist(keyframeSequence)
    for _, methodName in ipairs(PERSIST_CANDIDATES) do
        local candidate = _pluginRef ~= nil and _pluginRef[methodName] or nil
        if type(candidate) == "function" then
            local ok, result = pcall(candidate, _pluginRef, keyframeSequence)
            if ok and result ~= false then
                return true
            end
        end
    end
    return false
end

--- Fallback delivery: parent the sequence to a workspace folder so the user
--- can copy it (e.g. into ServerStorage or publish it via Asset Manager).
local function parentForManualCopy(keyframeSequence)
    local folder = workspace:FindFirstChild(EXPORT_FOLDER_NAME)
    if folder == nil then
        folder = Instance.new("Folder")
        folder.Name = EXPORT_FOLDER_NAME
        folder.Parent = workspace
    end
    keyframeSequence.Parent = folder
    warn(_services.L.Get("ExportManualCopy", keyframeSequence.Name, EXPORT_FOLDER_NAME))
end

--- Export the current Motor-track animation of one bound rig as a
--- KeyframeSequence (§7 contract). Returns (instance, nil) or (nil, err).
function M.ExportKeyframeSequence(rigId, name, priority, loop)
    if _services == nil then
        return nil, "Exporter not initialized"
    end
    local displayName = (name ~= nil and name ~= "" and name) or "ExpAnimation"

    -- [Rule 6] the whole build + parenting runs as one recorded operation.
    local ok, keyframeSequence, err = _services.History.Record(
        "ExpAnimator: Export KeyframeSequence",
        function()
            local built, buildErr = buildKeyframeSequence(rigId, displayName, priority, loop)
            if built == nil then
                return nil, buildErr
            end
            if tryPromptPersist(built) and built.Parent ~= nil then
                return built, nil
            end
            parentForManualCopy(built)
            return built, nil
        end
    )

    if not ok then
        return nil, tostring(keyframeSequence or err or "export failed")
    end
    return keyframeSequence, nil
end

-- ============================================================ runtime bundle

function M.SetRuntimeSources(sources)
    if type(sources) == "table" then
        M.RuntimeSources.Module = tostring(sources.Module or "")
        M.RuntimeSources.Runner = tostring(sources.Runner or "")
        M.RuntimeSources.Client = tostring(sources.Client or "")
    end
end

function M.GetRuntimeSources()
    return {
        Module = M.RuntimeSources.Module,
        Runner = M.RuntimeSources.Runner,
        Client = M.RuntimeSources.Client,
    }
end

--- Assemble the drop-in runtime bundle (§7): Folder with a StringValue
--- "Config" holding the cutscene JSON plus the three runtime scripts.
function M.BuildRuntimeBundle(bundleName, parentFolder)
    if _services == nil then
        return nil, "Exporter not initialized"
    end
    local sources = M.GetRuntimeSources()
    if sources.Module == "" or sources.Runner == "" or sources.Client == "" then
        return nil, _services.L.Get("ExportNoRuntimeSources")
    end
    local cutscenes = _services.Cutscenes
    if cutscenes == nil or type(cutscenes.BuildConfig) ~= "function" then
        return nil, _services.L.Get("ExportNoCutsceneSerializer")
    end

    local ok, bundle, err = _services.History.Record("ExpAnimator: Build Runtime Bundle", function()
        local config = cutscenes:BuildConfig()
        config.Name = bundleName

        local folder = Instance.new("Folder")
        folder.Name = bundleName

        local configValue = Instance.new("StringValue")
        configValue.Name = "Config"
        configValue.Value = cutscenes:ConfigToJson(config) or "{}"
        configValue.Parent = folder

        local moduleScript = Instance.new("ModuleScript")
        moduleScript.Name = "CutscenePlayerModule"
        moduleScript.Source = sources.Module
        moduleScript.Parent = folder

        local runner = Instance.new("Script")
        runner.Name = "CutsceneRunner"
        runner.Source = sources.Runner
        runner.Parent = folder

        local client = Instance.new("LocalScript")
        client.Name = "CutsceneClient"
        client.Source = sources.Client
        client.Parent = folder

        local target = parentFolder
        if target == nil then
            target = game:GetService("ServerStorage")
        end
        folder.Parent = target
        return folder
    end)

    if not ok then
        return nil, tostring(bundle or err or "bundle build failed")
    end
    return bundle, nil
end

return M
