--[[
    ExpAnimator Studio — Importer
    ------------------------------------------------------------------
    Brings external animation data into the timeline: KeyframeSequence
    instances from the Explorer (walks Keyframe -> Pose trees and maps
    Pose.CFrame plus Pose easing style/direction into Motor-track keys)
    and ExpAnimator project JSON files. All history bookkeeping goes
    through the HistoryBridge — this module never touches
    ChangeHistoryService directly — and it never writes a rig's rest
    pose: only keys are added, appliers decide what the viewport shows.
    License: MIT (see repository root)
]]

local Util = require(script.Parent.Parent.Core.Util)
local Config = require(script.Parent.Parent.Core.Config)

local Importer = {}
Importer.Name = "Importer"

-- ------------------------------------------------------------------ state

local _pluginRef = nil -- [Rule 1] injected plugin reference; the global is never read
local _services = nil

local MAX_POSE_DEPTH = 32 -- malformed KeyframeSequence tree guard

local VALID_STYLES, VALID_DIRECTIONS = {}, {}
for _, style in ipairs(Config.EASING_STYLES) do
        VALID_STYLES[style] = true
end
for _, direction in ipairs(Config.EASING_DIRECTIONS) do
        VALID_DIRECTIONS[direction] = true
end

-- ----------------------------------------------------------------- helpers

local function localized(key, ...)
        local l10n = _services and _services.L
        if l10n ~= nil and type(l10n.Get) == "function" then
                -- Localization.Get is dot-defined: a :Get call would pass the
                -- module table as `key` and return the module itself.
                return l10n.Get(key, ...)
        end
        return key
end

--- Graceful failure surface: a warn plus the ExportDialog toast when the
--- panel is live, so the user always sees a localized explanation.
local function showFailure(message)
        warn("[ExpAnimator Studio] Import failed: " .. tostring(message))
        local dialog = _services and _services.ExportDialog
        if dialog ~= nil and type(dialog.Toast) == "function" then
                pcall(dialog.Toast, dialog, message, "Error")
        end
end

local function failImport(rawMessage)
        local message = localized("LoadFailed", rawMessage)
        showFailure(message)
        return false, message
end

--- Prompt for a project file. [Rule 1] the plugin object arrives through
--- Init/services — the global `plugin` is never referenced here. Falls back
--- to StudioService when the injected plugin object lacks the prompt.
local function promptImportFile()
        local services = _services or {}
        local candidates = {}
        if services.Plugin ~= nil then
                table.insert(candidates, services.Plugin)
        end
        if _pluginRef ~= nil then
                table.insert(candidates, _pluginRef)
        end

        for _, holder in ipairs(candidates) do
                local ok, fn = pcall(function()
                        return holder.PromptImportFileAsync
                end)
                if ok and type(fn) == "function" then
                        local called, file = pcall(fn, holder, Config.PROJECT_FILE_TYPES)
                        if called and file ~= nil then
                                return file
                        end
                        return nil, called and "cancelled" or tostring(file)
                end
        end

        local okSvc, studio = pcall(game.GetService, game, "StudioService")
        if okSvc and studio ~= nil and type(studio.PromptImportFileAsync) == "function" then
                local called, file = pcall(studio.PromptImportFileAsync, studio, Config.PROJECT_FILE_TYPES)
                if called and file ~= nil then
                        return file
                end
                return nil, called and "cancelled" or tostring(file)
        end
        return nil, "no import dialog available"
end

--- File payload reader: GetBinaryContents with an async-variant fallback,
--- both pcall-guarded. Returns the JSON text or nil + reason.
local function readFileBinary(file)
        if file == nil then
                return nil, "no file"
        end
        local ok, contents = pcall(file.GetBinaryContents, file)
        if ok and type(contents) == "string" then
                return contents
        end
        local okAsync, asyncContents = pcall(file.GetBinaryContentsAsync, file)
        if okAsync and type(asyncContents) == "string" then
                return asyncContents
        end
        return nil, tostring(contents or asyncContents or "GetBinaryContents unavailable")
end

--- First KeyframeSequence in the current (Rule 5 filtered) selection, or
--- inside a selected Model/Folder. nil-safe by design.
local function findSelectedKeyframeSequence()
        local selections = _services and _services.Selections
        if selections == nil then
                return nil
        end
        local ok, filtered = pcall(selections.GetFiltered, selections)
        for _, inst in ipairs(ok and filtered or {}) do
                if inst ~= nil and inst:IsA("KeyframeSequence") then
                        return inst
                end
        end
        for _, inst in ipairs(ok and filtered or {}) do
                if inst ~= nil then
                        for _, descendant in ipairs(inst:GetDescendants()) do
                                if descendant:IsA("KeyframeSequence") then
                                        return descendant
                                end
                        end
                end
        end
        return nil
end

--- Map Motor6D display joint names to their owning rig. Indexed by Part1
--- name — KeyframeSequence Poses are named after the driven (Part1) part,
--- which is exactly what §7 prescribes ("match Poses to bound rig by
--- Part1 name").
local function buildMotorIndex()
        local rigs = _services and _services.Rigs
        local index = {} -- [part1Name] = { {RigId=, Joint=, TargetPath=}, ... }
        if rigs == nil then
                return index
        end
        local ok, rigList = pcall(rigs.GetRigs, rigs)
        for _, rig in ipairs(ok and rigList or {}) do
                if rig ~= nil and rig.Id ~= nil and rig.Model ~= nil then
                        local targetPath = Util.PathOf(rig.Model)
                        local okNames, jointNames = pcall(rigs.GetJointNames, rigs, rig.Id)
                        for _, jointName in ipairs(okNames and jointNames or {}) do
                                local okMotor, motor = pcall(rigs.GetMotor, rigs, rig.Id, jointName)
                                if okMotor and motor ~= nil and motor.Part1 ~= nil then
                                        index[motor.Part1.Name] = index[motor.Part1.Name] or {}
                                        table.insert(index[motor.Part1.Name], {
                                                RigId = rig.Id,
                                                Joint = jointName,
                                                TargetPath = targetPath,
                                        })
                                end
                        end
                end
        end
        return index
end

--- Translate a Roblox Pose easing (Enum.PoseEasingStyle / Direction) into
--- the timeline's easing vocabulary. Unknown styles degrade to Cubic;
--- "Constant" maps to the timeline's Constant interpolation mode.
local function mapPoseEasing(pose)
        local style = Config.DEFAULT_EASING_STYLE
        local direction = Config.DEFAULT_EASING_DIRECTION
        local interpolation = "Easing"

        local okStyle, styleEnum = pcall(function()
                return pose.EasingStyle
        end)
        local styleName = (okStyle and typeof(styleEnum) == "EnumItem") and styleEnum.Name or nil
        if styleName == "Linear" then
                interpolation, style = "Linear", "Linear"
        elseif styleName == "Constant" then
                interpolation = "Constant"
        elseif styleName ~= nil and VALID_STYLES[styleName] then
                style = styleName
        end

        local okDir, dirEnum = pcall(function()
                return pose.EasingDirection
        end)
        local dirName = (okDir and typeof(dirEnum) == "EnumItem") and dirEnum.Name or nil
        if dirName ~= nil and VALID_DIRECTIONS[dirName] then
                direction = dirName
        end

        return interpolation, style, direction
end

--- Flatten the Pose tree of one Keyframe via GetChildren (avoids the
--- ambiguous GetPoses flattening semantics across Pose nesting levels).
local function collectPoses(parent, out, depth)
        if depth > MAX_POSE_DEPTH then
                return
        end
        for _, child in ipairs(parent:GetChildren()) do
                if child:IsA("Pose") then
                        table.insert(out, child)
                        collectPoses(child, out, depth + 1)
                end
        end
end

local function trackProps(row)
        return {
                Name = row.Joint,
                Kind = "Motor",
                TargetPath = row.TargetPath,
                Property = row.Joint,
                RigId = row.RigId,
                RigTarget = row.Joint,
        }
end

local function applyRow(engine, row)
        local track = engine:EnsureTrack(trackProps(row))
        if track ~= nil then
                track:AddKey(row.Time, row.Value, {
                        Interpolation = row.Interpolation,
                        EasingStyle = row.EasingStyle,
                        EasingDirection = row.EasingDirection,
                })
        end
        return track
end

-- ============================================================== keyframes

--- Import a KeyframeSequence into Motor tracks of the currently bound rigs.
--- nil `ks` resolves from the filtered Selection. Returns ok, summary|err.
function Importer.ImportKeyframeSequence(ks)
        local engine = _services and _services.Engine
        if engine == nil then
                return false, "engine unavailable"
        end

        ks = ks or findSelectedKeyframeSequence()
        if ks == nil or not ks:IsA("KeyframeSequence") then
                return false, localized("NothingSelected")
        end

        local index = buildMotorIndex()
        if next(index) == nil then
                return false, localized("NoRigsBound")
        end

        local keyframes = {}
        for _, child in ipairs(ks:GetChildren()) do
                if child:IsA("Keyframe") then
                        table.insert(keyframes, child)
                end
        end
        table.sort(keyframes, function(a, b)
                return a.Time < b.Time
        end)
        if #keyframes == 0 then
                return false, "KeyframeSequence contains no Keyframes"
        end

        -- Build flat rows first so undo/redo can replay the exact same data.
        local rows = {}
        local unmatched = {}
        for _, keyframe in ipairs(keyframes) do
                local poses = {}
                collectPoses(keyframe, poses, 0)
                for _, pose in ipairs(poses) do
                        local entries = index[pose.Name]
                        if entries ~= nil then
                                local interpolation, style, direction = mapPoseEasing(pose)
                                for _, entry in ipairs(entries) do
                                        table.insert(rows, {
                                                Time = keyframe.Time,
                                                -- Pose.CFrame is the joint offset transform, matching the
                                                -- animTransform semantics of Motor-track values.
                                                Value = pose.CFrame,
                                                Interpolation = interpolation,
                                                EasingStyle = style,
                                                EasingDirection = direction,
                                                RigId = entry.RigId,
                                                Joint = entry.Joint,
                                                TargetPath = entry.TargetPath,
                                        })
                                end
                        else
                                unmatched[pose.Name] = true
                        end
                end
        end

        if #rows == 0 then
                return false, "No poses matched the bound rig joints (checked by Part1 name)."
        end
        if next(unmatched) ~= nil then
                local skipped = {}
                for name in pairs(unmatched) do
                        table.insert(skipped, name)
                end
                table.sort(skipped)
                warn("[ExpAnimator Studio] Import: poses not matching any bound joint were skipped: "
                        .. table.concat(skipped, ", "))
        end

        -- Snapshot existing tracks so the undo command can distinguish "keys
        -- added to a live track" from "whole track created by this import".
        local existingIds = {}
        local okTracks, allTracks = pcall(engine.GetTracks, engine)
        for _, track in ipairs(okTracks and allTracks or {}) do
                existingIds[track.Id] = true
        end

        local createdProps = {} -- [trackId] = creation props (tracks born in this import)
        local addedTimes = {}   -- [trackId] = { time, ... } keys stamped by this import
        local touchedTracks = {}

        -- [Rule 6] Import is a timeline edit: only the internal model changes, so
        -- the whole batch is one HistoryBridge command — never a direct
        -- ChangeHistoryService call, and never a write to any rig's rest pose
        -- (C0 snapshots / bone / part transforms are untouched here).
        for _, row in ipairs(rows) do
                local track = applyRow(engine, row)
                if track ~= nil then
                        touchedTracks[track.Id] = true
                        addedTimes[track.Id] = addedTimes[track.Id] or {}
                        table.insert(addedTimes[track.Id], row.Time)
                        if not existingIds[track.Id] then
                                createdProps[track.Id] = true
                        end
                end
        end

        -- One discrete (non-coalescing) undo command; redo replays the rows.
        local history = _services and _services.History
        if history ~= nil and type(history.Push) == "function" then
                history.Push("Import KeyframeSequence", function()
                        local engineNow = _services and _services.Engine
                        if engineNow == nil then
                                return
                        end
                        for trackId in pairs(createdProps) do
                                local track = engineNow:TrackById(trackId)
                                if track ~= nil then
                                        engineNow:RemoveTrack(track)
                                end
                        end
                        for trackId, times in pairs(addedTimes) do
                                if not createdProps[trackId] then
                                        local track = engineNow:TrackById(trackId)
                                        if track ~= nil then
                                                for _, time in ipairs(times) do
                                                        local key = track:KeyAt(time)
                                                        if key ~= nil then
                                                                track:RemoveKey(key)
                                                        end
                                                end
                                        end
                                end
                        end
                end, function()
                        local engineNow = _services and _services.Engine
                        if engineNow ~= nil then
                                for _, row in ipairs(rows) do
                                        applyRow(engineNow, row)
                                end
                        end
                end, { Coalesce = false })
        else
                warn("[ExpAnimator Studio] History service unavailable — import is not undoable.")
        end

        local trackCount = 0
        for _ in pairs(touchedTracks) do
                trackCount += 1
        end
        return true, localized("ImportDone", #rows, trackCount)
end

-- ---------------------------------------------------------------- projects

--- Load an ExpAnimator project from a JSON string (delegates to Projects).
function Importer.ImportExpProject(json)
        local projects = _services and _services.Projects
        if projects == nil or type(projects.PasteLoad) ~= "function" then
                return false, "Projects service unavailable"
        end
        local called, ok, message = pcall(projects.PasteLoad, projects, json)
        if not called then
                return false, tostring(ok) -- pcall failure: `ok` holds the error
        end
        return ok, message
end

--- Prompt for an ExpAnimator project file, read its JSON payload and load
--- it into the engine. Every failure surfaces as a localized dialog/toast.
function Importer.ImportProjectFile()
        local file, promptErr = promptImportFile()
        if file == nil then
                return failImport(promptErr or localized("Cancel"))
        end

        local binary, readErr = readFileBinary(file)
        if binary == nil then
                return failImport(readErr or "unreadable file")
        end

        local ok, message = Importer.ImportExpProject(binary)
        if not ok then
                return failImport(message)
        end
        return true, message
end

-- ============================================================== lifecycle

function Importer.Init(pluginRef, services)
        -- [Rule 1] the plugin reference is injected; the global `plugin` is never read here.
        _pluginRef = pluginRef
        _services = services
end

function Importer.Start()
        -- Pure call-in module: imports run on demand from the Export dialog.
end

function Importer.Destroy()
        _pluginRef = nil
        _services = nil
end

return Importer
