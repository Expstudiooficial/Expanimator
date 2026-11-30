--[[
        ExpAnimator Studio — MainPlugin (entry script)
        ==================================================================
        The ONLY file in the entire plugin that may reference the global
        `plugin` (Section 1, Rule 1). Every other module receives it through
        the injected `pluginRef` argument and must never touch the global.

        Responsibilities (INTERFACES.md §10):
          1. Capture the global plugin once.
          2. Build every module in dependency order into one `services` table;
             Init all modules, then Start them (controllers before UI).
          3. Panels build inside the DockWidget created by WidgetManager.
          4. Register global PluginActions (Rule 2: global shortcuts live HERE,
             widget-local shortcuts live in WidgetManager).
          5. plugin.Deactivation pauses playback + audio.
          6. plugin.Unloading runs the frozen reverse-order teardown that
             restores every mutated DataModel state (Rule 3 + Rule 6).
          7. Whole boot is wrapped in pcall with a formatted failure banner.
          8. Autosave loop + plugin settings persistence (via Projects).

        License: MIT (see repository root)
]]

-- [Rule 1] The single legal capture of the global `plugin`.
local plugin = plugin

local RunService = game:GetService("RunService")

-- ================================================================ modules
-- Required in dependency order; keys are the frozen short service names
-- from INTERFACES.md §1. Class-style libraries (no Init) are included
-- verbatim; stateful services are instantiated where the contract says so.

local services = {}

services.Plugin = plugin -- the Plugin instance itself (import prompts etc.)

local Config = require(script.Core.Config)
services.Config = Config

local SignalLib = require(script.Core.Signal)
services.Signal = SignalLib

local MaidLib = require(script.Core.Maid)
services.Maid = MaidLib

local Util = require(script.Core.Util)
services.Util = Util

local Icons = require(script.Core.Icons)
services.Icons = Icons

local L = require(script.Core.Localization)
services.L = L

local Theme = require(script.Core.Theme)
services.Theme = Theme

-- The shared undo stack is a live instance (HistoryBridge shares it,
-- UI binds to Undo.Changed for button restyling).
local UndoStackLib = require(script.Core.UndoStack)
local Undo = UndoStackLib.new("Global")
services.Undo = Undo

local Easing = require(script.Animation.EasingLibrary)
services.Easing = Easing

services.KeyframeModel = require(script.Animation.KeyframeModel)
services.TrackModel = require(script.Animation.TrackModel)

local Engine = require(script.Animation.TimelineEngine)
services.Engine = Engine

local Rigs = require(script.Animation.RigController)
services.Rigs = Rigs

local IK = require(script.Animation.IKController)
services.IK = IK

local PoseLib = require(script.Animation.PoseLibrary)
services.PoseLib = PoseLib

local Camera = require(script.Cameras.CameraController)
services.Camera = Camera

local Frustum = require(script.Cameras.FrustumGizmo)
services.Frustum = Frustum

local Audio = require(script.Audio.AudioController)
services.Audio = Audio

local Posing = require(script.Views.PosingController)
services.Posing = Posing

local Gizmos = require(script.Views.GizmoManager)
services.Gizmos = Gizmos

local Selections = require(script.Views.SelectionController)
services.Selections = Selections

local MotionPath = require(script.Views.MotionPathRenderer)
services.MotionPath = MotionPath

local Environment = require(script.Environment.EnvironmentController)
services.Environment = Environment

local History = require(script.Data.HistoryBridge)
services.History = History

local Projects = require(script.Data.ProjectSerializer)
services.Projects = Projects

local Importer = require(script.Data.Importer)
services.Importer = Importer

local Cutscenes = require(script.Data.CutsceneSerializer)
services.Cutscenes = Cutscenes

local Exporter = require(script.Export.Exporter)
services.Exporter = Exporter

local UiLib = require(script.UI.UiLib)
services.UiLib = UiLib

local Widget = require(script.UI.WidgetManager)
services.Widget = Widget

local Toolbar = require(script.UI.ToolbarUI)
services.Toolbar = Toolbar

local Timeline = require(script.UI.TimelineUI)
services.Timeline = Timeline

local Graph = require(script.UI.GraphEditorUI)
services.Graph = Graph

local Inspector = require(script.UI.InspectorUI)
services.Inspector = Inspector

local RigPanel = require(script.UI.RigPanelUI)
services.RigPanel = RigPanel

local CameraPanel = require(script.UI.CameraPanelUI)
services.CameraPanel = CameraPanel

local AudioPanel = require(script.UI.AudioPanelUI)
services.AudioPanel = AudioPanel

local ExportDialog = require(script.UI.ExportDialogUI)
services.ExportDialog = ExportDialog

-- [Rule 3] Every Edit-vs-Play branch in the codebase asks this function.
services.IsEditMode = function()
        return RunService:IsEditMode()
end

-- ================================================================ lifecycle
-- Stateful modules that opt into the Init/Start/Destroy protocol, in
-- construction order. Teardown walks this list in reverse.
local lifecycle = {
        Theme, L,
        Engine, Rigs, IK, PoseLib,
        Camera, Frustum, Audio,
        Posing, Gizmos, Selections, MotionPath, Environment,
        History, Projects, Importer, Cutscenes, Exporter,
        UiLib, Widget, Toolbar, Timeline, Graph,
        Inspector, RigPanel, CameraPanel, AudioPanel, ExportDialog,
}

local booted = false
local autosaveThread = nil

local function initAll()
        for _, module in ipairs(lifecycle) do
                if type(module.Init) == "function" then
                        module.Init(plugin, services)
                end
        end
end

local function startAll()
        -- Controllers first (engine, rigs, audio, ...): UI Start() connects to
        -- engine signals, so the engine must already be listening. The lifecycle
        -- order guarantees this; panels then parent themselves into Widget.Root,
        -- which Widget.Start (listed before them) has just created.
        for _, module in ipairs(lifecycle) do
                if type(module.Start) == "function" then
                        module.Start()
                end
        end
end

local function destroyAll()
        -- [Rule 6] Frozen teardown: reverse construction order. Each Destroy
        -- is pcall-guarded so one failing module cannot skip the restore
        -- steps of the modules after it (bind poses, camera, environment).
        for i = #lifecycle, 1, -1 do
                local module = lifecycle[i]
                if type(module.Destroy) == "function" then
                        pcall(function()
                                module.Destroy()
                        end)
                end
        end
end

-- ================================================================ actions
-- [Rule 2] Global shortcuts are registered HERE via CreatePluginAction.
-- Widget-surface shortcuts (space = play, del = delete key, ...) are bound
-- inside WidgetManager against the widget root GuiObject instead.

local function registerPluginActions()
        -- Register every action from Config; dispatch happens through the single
        -- plugin.PluginAction listener below (id → handler mapping lives there).
        for _, action in pairs(Config.PLUGIN_ACTIONS) do
                pcall(function()
                        plugin:CreatePluginAction(action.Id, action.Text, action.Status, "", true)
                end)
        end

        -- Single dispatch listener for every action this plugin registered.
        plugin.PluginAction:Connect(function(actionId)
                if actionId == "ExpAnimatorToggle" then
                        Widget:Toggle()
                elseif actionId == "ExpAnimatorPlayPause" then
                        if not services.IsEditMode() then return end
                        Engine:TogglePlay()
                elseif actionId == "ExpAnimatorStop" then
                        Engine:Stop()
                elseif actionId == "ExpAnimatorAddKey" then
                        Engine:AddKeyAllWithUndo()
                elseif actionId == "ExpAnimatorSave" then
                        pcall(function()
                                Projects.Save()
                        end)
                end
        end)
end

-- ================================================================ boot

local ok, err = pcall(function()
        initAll()
        startAll()

        -- Build the panel tree inside the widget (Toolbar → Timeline → Graph
        -- → Inspector → right panels → export overlay on top). Widget.Root
        -- is guaranteed non-nil here: Widget.Start ran in startAll above and
        -- every panel's Build(parent) parents itself to the slot it is given.
        local root = Widget.Root
        if type(Toolbar.Build) == "function" then Toolbar:Build(root) end
        if type(Timeline.Build) == "function" then Timeline:Build(root) end
        if type(Graph.Build) == "function" then Graph:Build(root) end
        if type(Inspector.Build) == "function" then Inspector:Build(root) end
        if type(RigPanel.Build) == "function" then RigPanel:Build(root) end
        if type(CameraPanel.Build) == "function" then CameraPanel:Build(root) end
        if type(AudioPanel.Build) == "function" then AudioPanel:Build(root) end
        if type(ExportDialog.Build) == "function" then
                ExportDialog:Build(Widget.Root)
        end

        registerPluginActions()

        -- [Rule 5] When Studio selection changes, Selections re-validates the
        -- filtered selection; nothing else subscribes to Selection directly.
        booted = true
end)

if not ok then
        warn("============================================================")
        warn("[ExpAnimator Studio] Failed to start (v" .. Config.VERSION .. "):")
        warn(tostring(err))
        warn("Please report this at the repository issue tracker.")
        warn("============================================================")
        -- Best-effort teardown so a half-booted session never leaks proxies,
        -- C0 overrides or CoreGui folders.
        pcall(destroyAll)
        return
end

-- ------------------------------------------------------- plugin events

plugin.Deactivation:Connect(function()
        -- Studio lost focus mid-playback: keep project state, drop transient
        -- motion. Full restore happens on Unloading.
        pcall(function() Engine:Pause() end)
        pcall(function() Audio:PauseAll() end)
end)

plugin.Unloading:Connect(function()
        -- [Rule 3 + Rule 6] Full restore guarantees. destroyAll runs the
        -- reverse-order teardown; Engine.Stop alone restores bind poses and
        -- transient states, then each module cleans its own surface.
        pcall(function() Engine:Stop() end)
        pcall(function() Audio:StopAll() end)
        pcall(function() Camera:DisablePreview() end)
        pcall(function() Environment:Restore() end)
        pcall(function() Rigs.UnbindAll() end)
        pcall(function() Gizmos.CleanupAll() end)
        pcall(destroyAll)
end)

-- ------------------------------------------------------- autosave loop
-- [Rule 6 side channel] Autosave writes into plugin settings (no
-- DataModel mutation, no undo waypoints) at a fixed cadence; the user
-- restores it from the Export dialog → Project tab.

autosaveThread = task.spawn(function()
        while booted do
                task.wait(Config.AUTOSAVE_SECONDS)
                local okAuto, errAuto = pcall(function()
                        Projects.Autosave()
                end)
                if not okAuto and Config.DEBUG then
                        Config.Log("Autosave failed:", errAuto)
                end
        end
end)

Config.Log("Booted v" .. Config.VERSION)
