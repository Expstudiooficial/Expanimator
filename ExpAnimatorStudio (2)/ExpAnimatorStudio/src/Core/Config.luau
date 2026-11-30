--[[
    ExpAnimator Studio — Config
    ------------------------------------------------------------------
    Single source of truth for every tunable constant: widget identity,
    timeline metrics, easing catalogs, plugin actions, track kind
    metadata and environment property descriptors. Pure data — no logic.
    License: MIT (see repository root)
]]

local Config = {}

Config.Name = "Config"
Config.VERSION = "1.0.0"
Config.PRODUCT = "ExpAnimator Studio"

-- ------------------------------------------------------------------- Widget

Config.WIDGET_ID = "ExpAnimatorStudioDock"
Config.WIDGET_TITLE = "ExpAnimator Studio"
Config.WIDGET_MIN = Vector2.new(700, 460)
Config.WIDGET_DEFAULT = Vector2.new(980, 620)

-- ------------------------------------------------------------- Gizmo layers

Config.COREGUI_FOLDER = "ExpAnimatorStudio_Gizmos"
Config.PROXY_NAMES = {
        JointPivot = "ExpProxy_JointPivot",
        IKEndEffector = "ExpProxy_IKEndEffector",
        BoneProxy = "ExpProxy_Bone",
}
Config.PROXY_SIZE = Vector3.one

-- ------------------------------------------------------- Sound preview (R4)

Config.SOUND_LAYER_NAME = "__ExpPreviewSoundLayer"
Config.SOUND_PREFIX = "__ExpPreview_"

-- --------------------------------------------------------------- Project IO

Config.PROJECT_FILE_TYPES = { "json", "txt" }
Config.PROJECT_EXTENSION = "expscene.json"
Config.AUTOSAVE_SECONDS = 120
Config.AUTOSAVE_KEY = "ExpAnimator_AutoSave"
Config.SETTINGS_LAST_TAB = "ExpAnimator_LastExportTab"

-- ---------------------------------------------------------------- Timeline

Config.DEFAULT_LENGTH = 10 -- seconds
Config.MIN_LENGTH = 0.1
Config.MAX_LENGTH = 1800 -- 30 minutes of cutscene
Config.DEFAULT_FPS = 30
Config.FPS_CHOICES = { 24, 30, 60 }
Config.SPEED_CHOICES = { 0.25, 0.5, 1, 2, 4 }
Config.MIN_PX_PER_SEC = 4
Config.MAX_PX_PER_SEC = 900
Config.DEFAULT_PX_PER_SEC = 120
Config.ZOOM_STEP = 1.18 -- multiplicative wheel zoom per notch (Rule 2 cursor-anchored zoom)

Config.TRACK_PANEL_WIDTH = 214
Config.RULER_HEIGHT = 26
Config.ROW_HEIGHT = 22
Config.GROUP_HEADER_HEIGHT = 24
Config.GRAPH_HEIGHT_DEFAULT = 240
Config.GRAPH_MIN_HEIGHT = 140
Config.KEY_HIT_TOLERANCE_PX = 6
Config.DRAG_COALESCE_WINDOW = 0.6 -- seconds, UndoStack coalescing for continuous drags

-- ----------------------------------------------------------------- Easings

Config.EASING_STYLES = {
        "Linear", "Stepped", "Smooth", "Sine", "Quad", "Cubic", "Quart",
        "Quint", "Expo", "Circ", "Back", "Elastic", "Bounce",
}
Config.EASING_DIRECTIONS = { "In", "Out", "InOut" }
Config.DEFAULT_EASING_STYLE = "Cubic"
Config.DEFAULT_EASING_DIRECTION = "Out"

Config.ANIMATION_PRIORITIES = { "Core", "Idle", "Movement", "Action" }
Config.DEFAULT_PRIORITY = "Action"

-- ------------------------------------------------------------ Plugin actions

-- Global Studio shortcuts (Rule 2: plugin:CreatePluginAction — widget-surface
-- shortcuts are routed separately through the DockWidgetPluginGui).
Config.PLUGIN_ACTIONS = {
        Toggle = {
                Id = "ExpAnimatorToggle",
                Text = "ExpAnimator: Toggle Window",
                Status = "Show or hide the ExpAnimator Studio window",
                Shortcut = "Shift+E",
        },
        PlayPause = {
                Id = "ExpAnimatorPlayPause",
                Text = "ExpAnimator: Play / Pause",
                Status = "Play or pause the timeline",
                Shortcut = "Shift+P",
        },
        Stop = {
                Id = "ExpAnimatorStop",
                Text = "ExpAnimator: Stop",
                Status = "Stop playback, rewind and restore bind poses",
                Shortcut = "Shift+S",
        },
        AddKey = {
                Id = "ExpAnimatorAddKey",
                Text = "ExpAnimator: Add Key To All Tracks",
                Status = "Stamp every enabled track at the current playhead",
                Shortcut = "Shift+K",
        },
        Save = {
                Id = "ExpAnimatorSave",
                Text = "ExpAnimator: Save Project",
                Status = "Save the current ExpAnimator project",
                Shortcut = "Shift+O",
        },
}

-- ------------------------------------------------------------- Track kinds

-- kind -> { Icon = Icons glyph name, Color = fixed UI tint, Label, Animatable }
Config.TRACK_KINDS = {
        Motor = { Label = "Motor", Icon = "Rig", Color = Color3.fromRGB(96, 170, 250), Animatable = true },
        Bone = { Label = "Bone", Icon = "Bone", Color = Color3.fromRGB(190, 140, 255), Animatable = true },
        Part = { Label = "Part", Icon = "Move", Color = Color3.fromRGB(120, 220, 170), Animatable = true },
        Camera = { Label = "Camera", Icon = "Camera", Color = Color3.fromRGB(255, 170, 70), Animatable = true },
        Number = { Label = "Number", Icon = "Gear", Color = Color3.fromRGB(230, 230, 140), Animatable = true },
        Color = { Label = "Color", Icon = "Gear", Color = Color3.fromRGB(255, 130, 180), Animatable = true },
        Audio = { Label = "Audio", Icon = "Audio", Color = Color3.fromRGB(90, 220, 220), Animatable = false },
        Event = { Label = "Event", Icon = "Event", Color = Color3.fromRGB(255, 210, 90), Animatable = false },
        Environment = { Label = "Environment", Icon = "Info", Color = Color3.fromRGB(170, 200, 255), Animatable = true },
}

-- -------------------------------------------------- Environment descriptors

-- Ordered property descriptors driving EnvironmentController track creation.
-- `Optional` entries are skipped (with a warn) when the instance is absent.
Config.ENVIRONMENT_PROPERTIES = {
        { Path = "game.Lighting", Property = "ClockTime", Type = "Number", Min = 0, Max = 24, Label = "Lighting.ClockTime" },
        { Path = "game.Lighting", Property = "Brightness", Type = "Number", Min = 0, Max = 10, Label = "Lighting.Brightness" },
        { Path = "game.Lighting", Property = "ExposureCompensation", Type = "Number", Min = -3, Max = 3, Label = "Lighting.Exposure" },
        { Path = "game.Lighting", Property = "GeographicLatitude", Type = "Number", Min = -90, Max = 90, Label = "Lighting.Latitude" },
        { Path = "game.Lighting", Property = "FogStart", Type = "Number", Min = 0, Max = 10000, Label = "Lighting.FogStart" },
        { Path = "game.Lighting", Property = "FogEnd", Type = "Number", Min = 0, Max = 100000, Label = "Lighting.FogEnd" },
        { Path = "game.Lighting", Property = "Ambient", Type = "Color", Label = "Lighting.Ambient" },
        { Path = "game.Lighting", Property = "OutdoorAmbient", Type = "Color", Label = "Lighting.OutdoorAmbient" },
        { Path = "game.Lighting", Property = "FogColor", Type = "Color", Label = "Lighting.FogColor" },
        { Path = "game.Lighting", Property = "EnvironmentDiffuseScale", Type = "Number", Min = 0, Max = 1, Label = "Lighting.DiffuseScale" },
        { Path = "game.Lighting", Property = "EnvironmentSpecularScale", Type = "Number", Min = 0, Max = 1, Label = "Lighting.SpecularScale" },
        { Path = "game.Lighting.Atmosphere", Property = "Density", Type = "Number", Min = 0, Max = 1, Label = "Atmosphere.Density", Optional = true },
        { Path = "game.Lighting.Atmosphere", Property = "Offset", Type = "Number", Min = 0, Max = 1, Label = "Atmosphere.Offset", Optional = true },
        { Path = "game.Lighting.Atmosphere", Property = "Glare", Type = "Number", Min = 0, Max = 1, Label = "Atmosphere.Glare", Optional = true },
        { Path = "game.Lighting.Atmosphere", Property = "Haze", Type = "Number", Min = 0, Max = 1, Label = "Atmosphere.Haze", Optional = true },
        { Path = "game.Lighting.Atmosphere", Property = "Color", Type = "Color", Label = "Atmosphere.Color", Optional = true },
        { Path = "game.Lighting.Atmosphere", Property = "Decay", Type = "Color", Label = "Atmosphere.Decay", Optional = true },
}

-- ------------------------------------------------------- Export dialog tabs

Config.EXPORT_TABS = { "Animation", "Runtime Cutscene", "Project", "Import" }
Config.RUNTIME_PARENT_CHOICES = { "ServerStorage", "ReplicatedStorage" }

-- ------------------------------------------------------------- Pose library

Config.POSE_SETTING_KEY = "ExpAnimator_PoseLibrary"
Config.POSE_MAX = 200

-- ------------------------------------------------------------- Debug flags

Config.DEBUG = false

function Config.Log(...)
        if Config.DEBUG then
                print("[ExpAnimator Studio]", ...)
        end
end

return Config
