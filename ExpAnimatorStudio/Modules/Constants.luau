--!strict
-- ExpAnimator Studio — Constants: theme tokens, track palette, easing catalogs, FPS presets, hotkeys
local Constants = {}

Constants.VERSION = "1.0"

local function rgb(hex: string): Color3
	local n = tonumber(hex, 16) :: number
	return Color3.fromRGB(math.floor(n / 0x10000) % 0x100, math.floor(n / 0x100) % 0x100, n % 0x100)
end

Constants.Theme = {
	Base = rgb("14161B"),
	Bg = rgb("101318"),
	Panel = rgb("1C2028"),
	PanelDark = rgb("171B22"),
	Card = rgb("252A34"),
	CardHover = rgb("2C3240"),
	Border = rgb("2E3542"),
	Accent = rgb("38BDF8"),
	AccentDim = rgb("1E6FA8"),
	Text = rgb("E6EAF2"),
	TextDim = rgb("8A93A6"),
	Danger = rgb("F43F5E"),
	OK = rgb("10B981"),
	Warn = rgb("F59E0B"),
	Rig = rgb("3B82F6"),
	Camera = rgb("A855F7"),
	Part = rgb("F59E0B"),
	VFX = rgb("10B981"),
	Audio = rgb("F43F5E"),
	Playhead = rgb("F43F5E"),
	AutoKeyGlow = rgb("FF2D55"),

	FontMain = Enum.Font.GothamMedium,
	FontBold = Enum.Font.GothamBold,
	FontCode = Enum.Font.Code,

	RowHeight = 24,
	HeaderHeight = 26,
	KeySize = 10,
	RibbonHeight = 56,
	TransportHeight = 34,
	OutlinerWidth = 240,
	DrawerWidth = 300,
}

-- Category -> theme color key
Constants.CATEGORY_COLORS = {
	Rig = "Rig",
	Camera = "Camera",
	Part = "Part",
	VFX = "VFX",
	Audio = "Audio",
}

-- Track kinds: label + category + whether target is resolved from Selection
Constants.TRACK_KINDS = {
	Rig = { Label = "Rig / Bones", Category = "Rig" },
	Part = { Label = "Part / Model", Category = "Part" },
	Camera = { Label = "Camera", Category = "Camera" },
	Cinema = { Label = "Cinema Overlay", Category = "Camera" },
	Lighting = { Label = "Lighting", Category = "VFX" },
	ColorCorrection = { Label = "Color Correction", Category = "VFX" },
	Bloom = { Label = "Bloom", Category = "VFX" },
	Blur = { Label = "Blur", Category = "VFX" },
	DepthOfField = { Label = "Depth of Field", Category = "VFX" },
	Atmosphere = { Label = "Atmosphere", Category = "VFX" },
	Terrain = { Label = "Terrain Water", Category = "VFX" },
	Light = { Label = "Light", Category = "VFX" },
	Particle = { Label = "Particle Emitter", Category = "VFX" },
	Highlight = { Label = "Highlight", Category = "VFX" },
	Beam = { Label = "Beam / Trail", Category = "VFX" },
	GuiObject = { Label = "Gui Object", Category = "Audio" },
	Sound = { Label = "Sound", Category = "Audio" },
	Subtitle = { Label = "Subtitle", Category = "Audio" },
	Marker = { Label = "Markers / Events", Category = "Audio" },
}

-- Per-kind channel definitions. Rig tracks are special (joint-name channels + "Face/" facial channels).
Constants.CHANNEL_SPECS = {
	Part = {
		{ Name = "CFrame", Type = "CFrame" },
		{ Name = "Size", Type = "Vector3" },
		{ Name = "Color", Type = "Color3" },
		{ Name = "Transparency", Type = "number" },
		{ Name = "Reflectance", Type = "number" },
		{ Name = "Material", Type = "material" },
		{ Name = "CastShadow", Type = "boolean" },
		{ Name = "Anchored", Type = "boolean" },
	},
	Camera = {
		{ Name = "CFrame", Type = "CFrame" },
		{ Name = "FieldOfView", Type = "number" },
	},
	Cinema = {
		{ Name = "Letterbox", Type = "number" },
		{ Name = "Vignette", Type = "number" },
		{ Name = "Fade", Type = "number" },
	},
	Lighting = {
		{ Name = "ClockTime", Type = "number" },
		{ Name = "Brightness", Type = "number" },
		{ Name = "FogStart", Type = "number" },
		{ Name = "FogEnd", Type = "number" },
		{ Name = "Ambient", Type = "Color3" },
		{ Name = "OutdoorAmbient", Type = "Color3" },
		{ Name = "FogColor", Type = "Color3" },
	},
	ColorCorrection = {
		{ Name = "Brightness", Type = "number" },
		{ Name = "Contrast", Type = "number" },
		{ Name = "Saturation", Type = "number" },
		{ Name = "TintColor", Type = "Color3" },
	},
	Bloom = {
		{ Name = "Intensity", Type = "number" },
		{ Name = "Size", Type = "number" },
		{ Name = "Threshold", Type = "number" },
	},
	Blur = {
		{ Name = "Size", Type = "number" },
	},
	DepthOfField = {
		{ Name = "FarIntensity", Type = "number" },
		{ Name = "NearIntensity", Type = "number" },
		{ Name = "FocusDistance", Type = "number" },
	},
	Atmosphere = {
		{ Name = "Density", Type = "number" },
		{ Name = "Offset", Type = "number" },
		{ Name = "Haze", Type = "number" },
		{ Name = "Glare", Type = "number" },
		{ Name = "Color", Type = "Color3" },
		{ Name = "Decay", Type = "Color3" },
	},
	Terrain = {
		{ Name = "WaterColor", Type = "Color3" },
		{ Name = "WaterReflectance", Type = "number" },
		{ Name = "WaterTransparency", Type = "number" },
		{ Name = "WaterWaveSize", Type = "number" },
		{ Name = "WaterWaveSpeed", Type = "number" },
	},
	Light = {
		{ Name = "Brightness", Type = "number" },
		{ Name = "Range", Type = "number" },
		{ Name = "Angle", Type = "number" },
		{ Name = "Color", Type = "Color3" },
		{ Name = "Enabled", Type = "boolean" },
	},
	Particle = {
		{ Name = "Enabled", Type = "boolean" },
		{ Name = "Rate", Type = "number" },
	},
	Highlight = {
		{ Name = "FillTransparency", Type = "number" },
		{ Name = "OutlineTransparency", Type = "number" },
		{ Name = "FillColor", Type = "Color3" },
		{ Name = "OutlineColor", Type = "Color3" },
	},
	Beam = {
		{ Name = "Brightness", Type = "number" },
		{ Name = "Width0", Type = "number" },
		{ Name = "Width1", Type = "number" },
		{ Name = "Transparency0", Type = "number" },
		{ Name = "Transparency1", Type = "number" },
	},
	GuiObject = {
		{ Name = "Position", Type = "vector2" },
		{ Name = "Size", Type = "vector2" },
		{ Name = "Rotation", Type = "number" },
		{ Name = "BackgroundTransparency", Type = "number" },
		{ Name = "BackgroundColor3", Type = "Color3" },
	},
	Sound = {
		{ Name = "Volume", Type = "number" },
		{ Name = "PlaybackSpeed", Type = "number" },
	},
	Subtitle = {
		{ Name = "Text", Type = "subtitle" },
	},
	Marker = {
		{ Name = "Events", Type = "marker" },
	},
}

Constants.SOUND_ACTIONS = { "Play", "Stop", "Pause", "Resume" }
Constants.PARTICLE_ACTIONS = { "Emit", "Clear" }

-- Easing identifiers stored on keyframes (strings, not Enum, so they survive JSON)
Constants.EASING_STYLES = {
	"Linear", "Sine", "Cubic", "Quart", "Quint", "Exponential",
	"Circular", "Back", "Elastic", "Bounce",
}
Constants.SPECIAL_EASING = { "Constant", "Bezier" }
Constants.ALL_EASING = {
	"Auto", "Linear", "Sine", "Cubic", "Quart", "Quint", "Exponential",
	"Circular", "Back", "Elastic", "Bounce", "Constant", "Bezier",
}
Constants.EASING_DIRECTIONS = { "In", "Out", "InOut", "OutIn" }

Constants.FPS_PRESETS = { 24, 30, 60, 120 }
Constants.SNAP_FRAMES = { 1, 5, 10 }
Constants.SNAP_ANGLES = { 1, 5, 15, 45 }
Constants.SNAP_STUDS = { 0.1, 0.25, 0.5, 1 }

-- Track colors (cycle by track index)
Constants.TRACK_COLORS = {
	Color3.fromRGB(0, 170, 255),
	Color3.fromRGB(255, 106, 61),
	Color3.fromRGB(88, 217, 130),
	Color3.fromRGB(255, 196, 46),
	Color3.fromRGB(199, 125, 255),
	Color3.fromRGB(255, 105, 180),
	Color3.fromRGB(0, 214, 195),
	Color3.fromRGB(229, 86, 86),
}

-- Common FaceControls FACS control names (only ones present on the instance get channels)
Constants.FACE_CONTROLS = {
	"JawOpen", "JawLeft", "JawRight",
	"MouthSmileLeft", "MouthSmileRight",
	"MouthFrownLeft", "MouthFrownRight",
	"MouthDimpleLeft", "MouthDimpleRight",
	"MouthPressLeft", "MouthPressRight",
	"MouthPucker", "MouthLowerDownLeft", "MouthLowerDownRight",
	"MouthUpperUpLeft", "MouthUpperUpRight",
	"MouthLeft", "MouthRight", "MouthShrugUpper", "MouthShrugLower",
	"BrowDownLeft", "BrowDownRight", "BrowInnerUp", "BrowOuterUpLeft", "BrowOuterUpRight",
	"EyeBlinkLeft", "EyeBlinkRight", "EyeLookDownLeft", "EyeLookDownRight",
	"EyeLookInLeft", "EyeLookInRight", "EyeLookOutLeft", "EyeLookOutRight",
	"EyeLookUpLeft", "EyeLookUpRight", "EyeSquintLeft", "EyeSquintRight",
	"EyeWideLeft", "EyeWideRight",
	"CheekPuff", "CheekSquintLeft", "CheekSquintRight",
	"NoseSneerLeft", "NoseSneerRight",
	"TongueOut", "ChinRaiseLeft", "ChinRaiseRight",
	"NeckTwistLeft", "NeckTwistRight",
	"CornersMouthLeft", "CornersMouthRight",
	"UpperLipRaiseLeft", "UpperLipRaiseRight",
}

Constants.HOTKEYS = {
	PlayPause = "Space",
	FirstFrame = "One",
	PrevFrame = "Four",
	NextFrame = "Six",
	PrevKey = "J",
	NextKey = "K",
	LoopToggle = "Tab",
	LoopIn = "LeftBracket",
	LoopOut = "RightBracket",
	AddKey = "Equals",
	DeleteKey = "Backspace",
	KeyAll = "K", -- Shift+K handled via modifier
	ResetPose = "G",
	Split = "M",
	Onion = "B",
	OnionStamp = "N",
	CameraPreview = "C",
	IKMode = "I",
	ToolToggle = "R",
	AxisSpace = "Y",
	CinemaMode = "H", -- Ctrl+H
	TimeStretch = "Three",
	AutoFit = "F", -- Shift+F
	AddMarker = "Asterisk",
	GizmoVisible = "B", -- Ctrl+B
}

Constants.TOOL_MODES = { "Select", "Move", "Rotate", "IK" }

Constants.DEFAULT_FPS = 30
Constants.DEFAULT_TOTAL_FRAMES = 150
Constants.AUTOSAVE_INTERVAL = 60
Constants.UNDO_LIMIT = 200

return Constants
