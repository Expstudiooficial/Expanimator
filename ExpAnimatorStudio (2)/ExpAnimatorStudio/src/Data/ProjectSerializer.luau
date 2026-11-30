--[[
    ExpAnimator Studio — ProjectSerializer
    ------------------------------------------------------------------
    Owns the whole-project JSON pipeline: tagged-value serialization
    (CFrame / Color3 / Vector3 / Vector2 -> plain tables), a zero-
    dependency JSON encoder/decoder (HttpService is used opportunistically
    when available, with a complete manual backend behind it), and the
    user-facing project IO surface (Save / Load / PasteLoad / Autosave).
    Every Studio call is pcall-guarded; DataModel writes go through the
    HistoryBridge only (Section 1, Rule 6).
    License: MIT (see repository root)
]]

local Util = require(script.Parent.Parent.Core.Util)
local Config = require(script.Parent.Parent.Core.Config)

local Projects = {}
Projects.Name = "Projects"

-- ------------------------------------------------------------------ state

local _pluginRef = nil -- [Rule 1] injected plugin reference; the global is never read
local _services = nil
local _serviceCache = {} -- lazily resolved Roblox services (nil-safe)
local _lastSummary = ""

-- ==================================================== tagged value pair
-- Layout is FROZEN: KeyframeModel.SerializeValue/DeserializeValue and the
-- runtime cutscene decoder both mirror it. Changing the tags breaks every
-- previously exported file — extend instead (new _t values only).

--- Convert a single value into its JSON-safe tagged representation:
--- CFrame -> {_t="cf", cf={px,py,pz,rx,ry,rz}}, Color3 -> {_t="col", col={r,g,b}},
--- Vector3 -> {_t="v3", x,y,z}, Vector2 -> {_t="v2", x,y}.
--- Plain tables pass through untouched — nesting is handled by deepSerialize.
function Projects.SerializeValue(value)
        local tv = typeof(value)
        if tv == "CFrame" then
                return { _t = "cf", cf = Util.CFrameToTable(value) }
        elseif tv == "Color3" then
                return { _t = "col", col = Util.ColorToTable(value) }
        elseif tv == "Vector3" then
                return { _t = "v3", x = value.X, y = value.Y, z = value.Z }
        elseif tv == "Vector2" then
                return { _t = "v2", x = value.X, y = value.Y }
        elseif tv == "number" then
                -- JSON cannot carry NaN/inf; clamp to a plain zero so files stay parseable.
                if value ~= value or value == math.huge or value == -math.huge then
                        return 0
                end
                return value
        elseif tv == "Instance" then
                return Util.PathOf(value) -- instances survive as absolute paths
        elseif tv == "EnumItem" then
                return value.Name
        elseif tv == "string" or tv == "boolean" or tv == "table" or value == nil then
                return value
        end
        return tostring(value) -- functions / userdata / exotic metatypes
end

--- Inverse of SerializeValue for one value. Accepts the frozen nested layout
--- and tolerates a flat component variant ({_t="cf", px=..., rx=...}).
function Projects.DeserializeValue(value)
        if type(value) ~= "table" or value._t == nil then
                return value
        end
        if value._t == "cf" then
                return Util.TableToCFrame((type(value.cf) == "table") and value.cf or value)
        elseif value._t == "col" then
                return Util.ColorFromTable((type(value.col) == "table") and value.col or value)
        elseif value._t == "v3" then
                return Vector3.new(value.x or 0, value.y or 0, value.z or 0)
        elseif value._t == "v2" then
                return Vector2.new(value.x or 0, value.y or 0)
        end
        return value
end

--- Deep clone that funnels every leaf through SerializeValue. Cycles are
--- dropped (they cannot exist in a well-formed project anyway); keys are
--- normalized to strings/numbers so the JSON backends never choke.
local function deepSerialize(value, seen)
        if type(value) ~= "table" then
                return Projects.SerializeValue(value)
        end
        if seen[value] then
                return nil -- cycle guard: shared references are dropped
        end
        seen[value] = true
        local copy = {}
        for key, item in pairs(value) do
                local serialized = deepSerialize(item, seen)
                if serialized ~= nil then
                        if type(key) == "string" or type(key) == "number" then
                                copy[key] = serialized
                        else
                                copy[tostring(key)] = serialized
                        end
                end
        end
        seen[value] = nil
        return copy
end

-- ============================================ manual JSON backend (no deps)
-- HttpService:JSONEncode cannot be trusted for arbitrary nested mixed
-- tables across Studio builds, so this backend is always present and the
-- native service is only used opportunistically.

local ESCAPE_MAP = {
        ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
        ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t',
}

--- Inverse of ESCAPE_MAP for the manual decoder: escape character -> the
--- RAW character it stands for. Reusing ESCAPE_MAP here would decode "\n"
--- into the literal two-character text "\n" (and "\"" into "\"") — the
--- decode and encode vocabularies must never share one table.
local DECODE_MAP = {
        ['"'] = '"', ['\\'] = '\\', ['/'] = '/',
        ['b'] = '\b', ['f'] = '\f', ['n'] = '\n', ['r'] = '\r', ['t'] = '\t',
}

local function encodeJsonString(text)
        return '"'
                .. text:gsub('[%c\\"]', function(char)
                        return ESCAPE_MAP[char] or string.format("\\u%04x", string.byte(char))
                end)
                .. '"'
end

local function encodeJsonNumber(value)
        if value ~= value or value == math.huge or value == -math.huge then
                return "0" -- sanitized upstream as well; belt and braces
        end
        return string.format("%.14g", value)
end

--- Array detection: contiguous 1..n integer keys only. Everything else —
--- including the empty table — encodes as an object.
local function looksLikeArray(tableValue)
        local count = 0
        for key in pairs(tableValue) do
                count += 1
                if type(key) ~= "number" or key % 1 ~= 0 or key < 1 then
                        return false
                end
        end
        return count > 0 and count == #tableValue and tableValue[count] ~= nil
end

local function encodeJson(value)
        local tv = type(value)
        if value == nil then
                return "null"
        elseif tv == "boolean" then
                return value and "true" or "false"
        elseif tv == "number" then
                return encodeJsonNumber(value)
        elseif tv == "string" then
                return encodeJsonString(value)
        elseif tv == "table" then
                if looksLikeArray(value) then
                        local parts = {}
                        for _, item in ipairs(value) do
                                table.insert(parts, encodeJson(item))
                        end
                        return "[" .. table.concat(parts, ",") .. "]"
                end
                local parts = {}
                for key, item in pairs(value) do
                        table.insert(parts, encodeJsonString(tostring(key)) .. ":" .. encodeJson(item))
                end
                return "{" .. table.concat(parts, ",") .. "}"
        end
        return encodeJsonString(tostring(value))
end

-- Manual recursive-descent decoder: objects, arrays, strings (full escape
-- set incl. \uXXXX with surrogate pairs), numbers and the three literals.
-- Errors are raised with clean messages and caught by Decode's pcall.
local function decodeJson(source)
        local len = #source
        local pos = 1

        local function skipWhitespace()
                while pos <= len do
                        local byte = string.byte(source, pos)
                        if byte == 32 or byte == 9 or byte == 10 or byte == 13 then
                                pos += 1
                        else
                                break
                        end
                end
        end

        local function fail(message)
                error(string.format("%s at position %d", message, pos), 0)
        end

        local function parseString()
                pos += 1 -- consume opening quote
                local buffer = {}
                while pos <= len do
                        local char = source:sub(pos, pos)
                        if char == '"' then
                                pos += 1
                                return table.concat(buffer)
                        elseif char == "\\" then
                                pos += 1
                                local esc = source:sub(pos, pos)
                                pos += 1
                                if esc == "u" then
                                        local hex = source:sub(pos, pos + 3)
                                        pos += 4
                                        local code = tonumber(hex, 16)
                                        if code == nil then
                                                fail("invalid \\u escape")
                                        end
                                        -- Combine UTF-16 surrogate pairs when well-formed.
                                        if code >= 0xD800 and code <= 0xDBFF and source:sub(pos, pos + 1) == "\\u" then
                                                local low = tonumber(source:sub(pos + 2, pos + 5), 16)
                                                if low ~= nil and low >= 0xDC00 and low <= 0xDFFF then
                                                        pos += 6
                                                        code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
                                                end
                                        end
                                        local okChar, decoded = pcall(utf8.char, code)
                                        table.insert(buffer, okChar and decoded or "?")
                                else
                                        local mapped = DECODE_MAP[esc]
                                        if mapped == nil then
                                                fail("invalid escape '\\" .. esc .. "'")
                                        end
                                        table.insert(buffer, mapped)
                                end
                        else
                                table.insert(buffer, char)
                                pos += 1
                        end
                end
                fail("unterminated string")
        end

        local function parseNumber()
                local start = pos
                while pos <= len and string.match(source:sub(pos, pos), "[0-9%.eE%+%-]") do
                        pos += 1
                end
                local value = tonumber(source:sub(start, pos - 1))
                if value == nil then
                        fail("invalid number")
                end
                return value
        end

        local parseValue -- forward declaration for the recursive grammar
        parseValue = function()
                skipWhitespace()
                if pos > len then
                        fail("unexpected end of input")
                end
                local char = source:sub(pos, pos)
                if char == "{" then
                        pos += 1
                        local object = {}
                        skipWhitespace()
                        if source:sub(pos, pos) == "}" then
                                pos += 1
                                return object
                        end
                        while true do
                                skipWhitespace()
                                if source:sub(pos, pos) ~= '"' then
                                        fail("expected object key")
                                end
                                local key = parseString()
                                skipWhitespace()
                                if source:sub(pos, pos) ~= ":" then
                                        fail("expected ':' after object key")
                                end
                                pos += 1
                                object[key] = parseValue()
                                skipWhitespace()
                                local nextChar = source:sub(pos, pos)
                                if nextChar == "," then
                                        pos += 1
                                elseif nextChar == "}" then
                                        pos += 1
                                        return object
                                else
                                        fail("expected ',' or '}'")
                                end
                        end
                elseif char == "[" then
                        pos += 1
                        local array = {}
                        skipWhitespace()
                        if source:sub(pos, pos) == "]" then
                                pos += 1
                                return array
                        end
                        while true do
                                table.insert(array, parseValue())
                                skipWhitespace()
                                local nextChar = source:sub(pos, pos)
                                if nextChar == "," then
                                        pos += 1
                                elseif nextChar == "]" then
                                        pos += 1
                                        return array
                                else
                                        fail("expected ',' or ']'")
                                end
                        end
                elseif char == '"' then
                        return parseString()
                elseif source:sub(pos, pos + 3) == "true" then
                        pos += 4
                        return true
                elseif source:sub(pos, pos + 4) == "false" then
                        pos += 5
                        return false
                elseif source:sub(pos, pos + 3) == "null" then
                        pos += 4
                        return nil
                else
                        return parseNumber()
                end
        end

        local value = parseValue()
        skipWhitespace()
        if pos <= len then
                fail("trailing characters after JSON value")
        end
        return value
end

-- --------------------------------------------------------- service lookup

local function getService(name)
        if _serviceCache[name] ~= nil then
                return _serviceCache[name]
        end
        local ok, service = pcall(game.GetService, game, name)
        if ok and service ~= nil then
                _serviceCache[name] = service
        end
        return _serviceCache[name]
end

local function localized(key, ...)
        local l10n = _services and _services.L
        if l10n ~= nil and type(l10n.Get) == "function" then
                -- Localization.Get is dot-defined: a :Get call would pass the
                -- module table as `key` and return the module itself.
                return l10n.Get(key, ...)
        end
        return key
end

local function sanitizeFileName(name)
        local clean = tostring(name or "Project"):gsub("[^%w%-_ ]", "")
        clean = (clean:gsub("%s+", "_"))
        if clean == "" then
                clean = "Project"
        end
        return clean
end

-- ============================================================== JSON API

--- Encode a project table to JSON. The table is deep-serialized first
--- (tagged values, JSON-safe leaves), then HttpService:JSONEncode is tried
--- in pcall; on any failure the manual zero-dependency backend takes over.
--- Returns: json (string) or nil + error message.
function Projects.Encode(tbl)
        if type(tbl) ~= "table" then
                return nil, "Projects.Encode expects a table"
        end
        local okSafe, safe = pcall(deepSerialize, tbl, {})
        if not okSafe or type(safe) ~= "table" then
                local message = okSafe and "serialization produced no table" or tostring(safe)
                return nil, message
        end

        local http = getService("HttpService")
        if http ~= nil then
                local ok, json = pcall(http.JSONEncode, http, safe)
                if ok and type(json) == "string" and #json > 0 then
                        return json
                end
        end

        local okManual, json = pcall(encodeJson, safe)
        if okManual and type(json) == "string" then
                return json
        end
        return nil, okManual and "encoding produced no string" or tostring(json)
end

--- Decode a JSON payload into the raw project table (tagged values intact —
--- Engine:LoadProject expects that shape). HttpService:JSONDecode is tried
--- first; the manual parser covers restricted builds and odd payloads.
--- Returns: table or nil + error message.
function Projects.Decode(json)
        if type(json) ~= "string" or json == "" then
                return nil, "empty JSON payload"
        end
        local http = getService("HttpService")
        if http ~= nil then
                local ok, decoded = pcall(http.JSONDecode, http, json)
                if ok and type(decoded) == "table" then
                        return decoded
                end
        end
        local okManual, decoded = pcall(decodeJson, json)
        if okManual and type(decoded) == "table" then
                return decoded
        end
        local message = okManual and "payload did not decode to a table" or tostring(decoded)
        warn("[ExpAnimator Studio] Project JSON decode failed: " .. message)
        return nil, message
end

-- ============================================================= project IO

--- Persist the whole payload into ServerStorage as a StringValue so the
--- project is never lost on builds without a working export dialog. The
--- DataModel write runs inside a HistoryBridge recording (Rule 6) and the
--- artifact is selected for the user to copy out manually.
local function createFallbackStringValue(name, json)
        local okStorage, storage = pcall(game.GetService, game, "ServerStorage")
        if not okStorage or storage == nil then
                return nil, "ServerStorage unavailable"
        end
        local holder = Instance.new("StringValue")
        holder.Name = name
        holder.Value = json
        holder.Parent = storage
        local selections = _services and _services.Selections
        if selections ~= nil and type(selections.Select) == "function" then
                pcall(selections.Select, selections, { holder })
        end
        return holder
end

local function saveToFallbackDataModel(projectName, json)
        local history = _services and _services.History
        local storageName = sanitizeFileName(projectName) .. "." .. Config.PROJECT_EXTENSION
        local saveStep = function()
                return createFallbackStringValue(storageName, json)
        end

        local results
        if history ~= nil and type(history.Record) == "function" then
                results = table.pack(history.Record("Save Project (fallback)", saveStep))
        else
                results = table.pack(pcall(saveStep))
        end
        -- results: [1] = pcall ok, [2] = holder (or first error detail), [3] = detail
        local holder = results[2]
        if results[1] and holder ~= nil then
                return true, holder
        end
        return false, tostring(results[3] or results[2] or "fallback save failed")
end

--- Save the current project: Engine:SerializeProject -> JSON -> native
--- export dialog (existence-checked, pcall-guarded); on any prompt failure
--- the §7 DataModel fallback guarantees the project is never lost.
function Projects.Save()
        local engine = _services and _services.Engine
        if engine == nil then
                return false, "engine unavailable"
        end

        local okTable, projectTable = pcall(engine.SerializeProject, engine)
        if not okTable or type(projectTable) ~= "table" then
                return false, localized("SaveFailed", "serialize failed: " .. tostring(projectTable))
        end
        local json, encodeErr = Projects.Encode(projectTable)
        if type(json) ~= "string" then
                return false, localized("SaveFailed", "encode failed: " .. tostring(encodeErr))
        end

        local okName, projectName = pcall(engine.GetProjectName, engine)
        local fileName = sanitizeFileName(okName and projectName or nil)
                .. "." .. Config.PROJECT_EXTENSION

        -- Preferred path: the native export dialog (§7, existence-checked).
        local studio = getService("StudioService")
        if studio ~= nil then
                local promptFn = nil
                if type(studio.PromptExportFileAsync) == "function" then
                        promptFn = studio.PromptExportFileAsync
                elseif type(studio.PromptExportFile) == "function" then
                        promptFn = studio.PromptExportFile
                end
                if promptFn ~= nil then
                        local okPrompt, exported = pcall(promptFn, studio, fileName)
                        if okPrompt then
                                if type(exported) == "string" and #exported > 0 then
                                        _lastSummary = string.format("%s (%d characters of JSON)", fileName, #json)
                                        return true, localized("SavedTo", exported)
                                end
                                -- Empty result = the user dismissed the dialog; respect that
                                -- instead of silently writing to the DataModel.
                                return false, localized("Cancel")
                        end
                        -- pcall failure: fall through to the DataModel fallback below.
                end
        end

        -- [Rule 6] Fallback mandated by §7: one undoable DataModel write.
        local okSave, holderOrErr = saveToFallbackDataModel(okName and projectName or "Project", json)
        if not okSave then
                return false, localized("SaveFailed", tostring(holderOrErr))
        end
        _lastSummary = string.format("%s (ServerStorage fallback)", holderOrErr.Name)
        return true, localized("SavedTo", "ServerStorage/" .. holderOrErr.Name)
end

--- Load a project file via the native import dialog: prompt -> File ->
--- GetBinaryContents -> JSONDecode -> Engine:LoadProject. Loads are
--- intentionally undo-free (§7): the load replaces the whole timeline state.
function Projects.Load()
        local studio = getService("StudioService")
        if studio == nil or type(studio.PromptImportFileAsync) ~= "function" then
                return false, localized("LoadFailed", "import dialog unavailable on this Studio build")
        end
        local okPrompt, file = pcall(studio.PromptImportFileAsync, studio, Config.PROJECT_FILE_TYPES)
        if not okPrompt or file == nil then
                return false, localized("Cancel")
        end
        local okBinary, binary = pcall(file.GetBinaryContents, file)
        if not okBinary or type(binary) ~= "string" or #binary == 0 then
                local detail = okBinary and "empty file" or tostring(binary)
                return false, localized("LoadFailed", detail)
        end
        return Projects.PasteLoad(binary)
end

--- Decode a pasted JSON string and load it into the engine (dialog-paste
--- fallback path from §7).
function Projects.PasteLoad(json)
        local decoded, decodeErr = Projects.Decode(json)
        if type(decoded) ~= "table" then
                return false, localized("LoadFailed", tostring(decodeErr or "not a project table"))
        end
        local engine = _services and _services.Engine
        if engine == nil then
                return false, "engine unavailable"
        end
        local okLoad, loadErr = pcall(engine.LoadProject, engine, decoded)
        if not okLoad then
                return false, localized("LoadFailed", tostring(loadErr))
        end
        local okName, name = pcall(engine.GetProjectName, engine)
        return true, localized("LoadedProject", okName and name or "project")
end

--- Persist the current project JSON into per-user plugin settings
--- (zero-dependency storage, Rule 1: only the injected pluginRef is used).
function Projects.Autosave()
        local engine = _services and _services.Engine
        if engine == nil or _pluginRef == nil then
                return false
        end
        local okTable, projectTable = pcall(engine.SerializeProject, engine)
        if not okTable or type(projectTable) ~= "table" then
                return false
        end
        local json = Projects.Encode(projectTable)
        if type(json) ~= "string" then
                return false
        end
        return pcall(_pluginRef.SetSetting, _pluginRef, Config.AUTOSAVE_KEY, json)
end

--- Restore the last autosave, if one exists.
function Projects.RestoreAutosave()
        if _pluginRef == nil then
                return false, "no plugin reference"
        end
        local okGet, json = pcall(_pluginRef.GetSetting, _pluginRef, Config.AUTOSAVE_KEY)
        if not okGet or type(json) ~= "string" or #json == 0 then
                return false, "no autosave present"
        end
        return Projects.PasteLoad(json)
end

--- Human-readable summary of the most recent successful save.
function Projects.LastSaveSummary()
        return _lastSummary
end

-- ============================================================== lifecycle

function Projects.Init(pluginRef, services)
        -- [Rule 1] the plugin reference is injected; the global `plugin` is never read here.
        _pluginRef = pluginRef
        _services = services
end

function Projects.Start()
        -- Autosave scheduling lives in the entry script (§10.8); nothing to wire here.
end

function Projects.Destroy()
        _pluginRef = nil
        _services = nil
        table.clear(_serviceCache)
        _lastSummary = ""
end

return Projects
