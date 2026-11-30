--[[
    ExpAnimator Studio — Icons
    ------------------------------------------------------------------
    Zero-dependency glyph atlas. Every UI icon is a BMP-safe unicode
    shape rendered in a TextLabel, so the plugin ships no image assets
    at all (open-source friendly, no moderation round-trips).
    License: MIT (see repository root)
]]

local Icons = {}

Icons.Name = "Icons"

local GLYPHS = {
	-- Transport
	Play = "\u{25B6}",      -- BLACK RIGHT-POINTING TRIANGLE
	Pause = "\u{2016}",     -- DOUBLE VERTICAL LINE
	Stop = "\u{25A0}",      -- BLACK SQUARE
	Loop = "\u{21BB}",      -- CLOCKWISE OPEN CIRCLE ARROW
	Record = "\u{25CF}",    -- BLACK CIRCLE

	-- Editing
	Add = "+",
	Remove = "\u{2212}",    -- MINUS SIGN
	Close = "\u{2715}",     -- MULTIPLICATION X
	Check = "\u{2713}",     -- CHECK MARK
	Trash = "\u{2716}",     -- HEAVY MULTIPLICATION X
	Key = "\u{25C6}",       -- BLACK DIAMOND
	KeyHollow = "\u{25C7}", -- WHITE DIAMOND
	Copy = "\u{29C9}",      -- TWO JOINED SQUARES
	Paste = "\u{25A3}",     -- SQUARE WITH CONTAINED BLACK UPPER LEFT TRIANGLE
	Undo = "\u{27F2}",      -- LEFTWARDS OPEN CIRCLE ARROW
	Redo = "\u{27F3}",      -- RIGHTWARDS OPEN CIRCLE ARROW

	-- Objects
	Rig = "\u{25A6}",       -- SQUARE WITH ORTHOGONAL CROSSFILL
	Bone = "\u{25EF}",      -- LARGE CIRCLE
	Camera = "\u{25B7}",    -- WHITE RIGHT-POINTING TRIANGLE
	Audio = "\u{266B}",     -- BEAMED EIGHTH NOTES
	Event = "\u{2660}",     -- BLACK SPADE SUIT (stand-in flag marker)
	Gear = "\u{2699}",      -- GEAR (text-range glyph)
	Move = "\u{271B}",      -- OPEN CENTRE CROSS
	Rotate = "\u{27F3}",

	-- Tools
	IK = "\u{2196}",        -- NORTH WEST ARROW
	FK = "\u{2198}",        -- SOUTH EAST ARROW
	Path = "\u{2937}",      -- RIGHTWARDS ARROW WITH TIP DOWNWARDS
	Frustum = "\u{25B3}",   -- WHITE UP-POINTING TRIANGLE
	Eye = "\u{25C9}",       -- FISHEYE
	EyeOff = "\u{25CB}",    -- WHITE CIRCLE
	Lock = "\u{25FE}",      -- SMALL BLACK SQUARE
	Save = "\u{2913}",      -- DOWNWARDS ARROW TO BAR
	Open = "\u{2912}",      -- UPWARDS ARROW TO BAR
	Export = "\u{21E9}",    -- UP DOWN WHITE ARROW
	Import = "\u{21E7}",    -- UPWARDS WHITE ARROW

	-- Misc
	Chevron = "\u{276F}",   -- HEAVY RIGHT-POINTING ANGLE QUOTATION MARK ORNAMENT
	ChevronDown = "\u{276F}",
	Warning = "\u{26A0}",   -- WARNING SIGN (text glyph)
	Info = "\u{2139}",      -- INFORMATION SOURCE
	Spark = "\u{2726}",     -- FOUR POINTED STAR
	Wave = "\u{2248}",      -- ALMOST EQUAL TO (graph panel hint)
	Pip = "\u{2022}",       -- BULLET
	ArrowLeft = "\u{2190}",
	ArrowRight = "\u{2192}",
	Home = "\u{2302}",      -- HOUSE
	End = "\u{21F2}",       -- DOWNWARDS ARROW WITH TIP LEFTWARDS
}

Icons.GLYPHS = GLYPHS

--- Returns the glyph for a name; missing names fall back to a bullet so the
--- UI never renders an empty box.
function Icons.Get(name)
	local glyph = GLYPHS[name]
	if glyph == nil then
		return GLYPHS.Pip
	end
	return glyph
end

function Icons.Has(name)
	return GLYPHS[name] ~= nil
end

function Icons.Names()
	local names = {}
	for name in pairs(GLYPHS) do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

return Icons
