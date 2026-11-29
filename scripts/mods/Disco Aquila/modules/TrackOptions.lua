local mod = get_mod("Disco Aquila")

local M = {}

local EXTENSIONS = {
	"opus", "mp3", "ogg", "oga", "wav", "flac", "m4a", "aac",
	"mp4", "webm", "mkv", "mov", "flv",
}
local AUDIO_DIR = "mods/Disco Aquila/audio/"

local DEFAULT_VOLUME = 80
local DEFAULT_BPM = 100
local MIN_BPM = 50
local MAX_BPM = 200
local DEFAULT_COLOUR = { 255, 255, 0, 0 }
local SONG_DURATION = 20
local MIN_DOWNLOAD_MB = 1
local MAX_DOWNLOAD_MB = 8
local DEFAULT_DOWNLOAD_MB = 8
local LIGHT_FIXED = "fixed"
local SUFFIX_VOLUME = "_volume"
local SUFFIX_BPM = "_bpm"
local SUFFIX_LIGHT_MODE = "_light_mode"
local SUFFIX_COLOUR_ONE = "_colour_one"
local SUFFIX_COLOUR_TWO = "_colour_two"

M.EXTENSIONS = EXTENSIONS
M.AUDIO_DIR = AUDIO_DIR
M.DEFAULT_VOLUME = DEFAULT_VOLUME
M.DEFAULT_BPM = DEFAULT_BPM
M.MIN_BPM = MIN_BPM
M.MAX_BPM = MAX_BPM
M.DEFAULT_COLOUR = DEFAULT_COLOUR
M.SONG_DURATION = SONG_DURATION
M.MIN_DOWNLOAD_MB = MIN_DOWNLOAD_MB
M.MAX_DOWNLOAD_MB = MAX_DOWNLOAD_MB
M.DEFAULT_DOWNLOAD_MB = DEFAULT_DOWNLOAD_MB
M.LIGHT_FIXED = LIGHT_FIXED
M.SUFFIX_VOLUME = SUFFIX_VOLUME
M.SUFFIX_BPM = SUFFIX_BPM
M.SUFFIX_LIGHT_MODE = SUFFIX_LIGHT_MODE
M.SUFFIX_COLOUR_ONE = SUFFIX_COLOUR_ONE
M.SUFFIX_COLOUR_TWO = SUFFIX_COLOUR_TWO
M.SETTING_SUFFIXES = { SUFFIX_VOLUME, SUFFIX_BPM, SUFFIX_LIGHT_MODE, SUFFIX_COLOUR_ONE, SUFFIX_COLOUR_TWO }

M.basename = function(path)
	return string.match(path, "[^/\\]+$") or path
end

local function checksum(text)
	local h = 5381

	for i = 1, #text do
		h = (h * 33 + string.byte(text, i)) % 4294967296
	end

	return h % 100000
end

local function safe_id(name)
	local s = string.lower(name)
	s = string.gsub(s, "%.%w+$", "")
	s = string.gsub(s, "[^%w]+", "_")
	s = string.gsub(s, "^_+", "")
	s = string.gsub(s, "_+$", "")
	s = string.sub(s, 1, 40)

	if s == "" then
		s = "track"
	end

	return s
end

M.id_for = function(name)
	return "da_song_" .. safe_id(name) .. "_" .. tostring(checksum(name))
end

local function scan_failed(reason)
	reason = string.gsub(tostring(reason), "%%", "")
	M.scan_error = reason
	mod:info("%s", "No tracks loaded: " .. reason)
end

M.list_tracks = function()
	local sa = get_mod("SimpleAudio")
	local tracks, seen = {}, {}
	local scan_error

	M.scan_error = nil

	if not sa then
		scan_failed("SimpleAudio is not loaded. Check it is installed, enabled, and listed above Disco Aquila in mod_load_order.txt")
		return tracks
	end

	if type(sa.glob) ~= "function" then
		scan_failed("SimpleAudio has no glob function. Update SimpleAudio")
		return tracks
	end

	for _, ext in ipairs(EXTENSIONS) do
		local ok, result = pcall(sa.glob, AUDIO_DIR .. "*." .. ext)

		if ok and result then
			local ok_list, list = pcall(result.list, result)

			if ok_list and type(list) == "table" then
				for i = 1, #list do
					local path = tostring(list[i])
					local name = M.basename(path)

					if not seen[name] then
						seen[name] = true
						tracks[#tracks + 1] = { name = name, id = M.id_for(name), path = path }
					end
				end
			elseif not scan_error then
				scan_error = tostring(list)
			end
		elseif not ok and not scan_error and not string.find(tostring(result), "No audio files matched", 1, true) then
			scan_error = tostring(result)
		end
	end

	if #tracks == 0 then
		if scan_error then
			scan_failed("SimpleAudio could not scan " .. AUDIO_DIR .. ": " .. scan_error)
		else
			scan_failed("No audio files found in " .. AUDIO_DIR)
		end
	end

	table.sort(tracks, function(a, b) return a.name < b.name end)

	return tracks
end

local function to_channels(rgb)
	if type(rgb) ~= "table" then
		return nil
	end

	local r = tonumber(rgb.r) or 0
	local g = tonumber(rgb.g) or 0
	local b = tonumber(rgb.b) or 0

	return { 255, math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5) }
end

local function to_rgb(channels)
	if type(channels) ~= "table" or #channels < 4 or not (tonumber(channels[2]) and tonumber(channels[3]) and tonumber(channels[4])) then
		channels = DEFAULT_COLOUR
	end

	return { r = tonumber(channels[2]) / 255, g = tonumber(channels[3]) / 255, b = tonumber(channels[4]) / 255 }
end

M.to_channels = to_channels
M.to_rgb = to_rgb

M.migrate = function(tracks)
	local old = mod:get("da_song_settings")

	if type(old) ~= "table" then
		return 0
	end

	local moved = 0

	for _, track in ipairs(tracks) do
		local s = old[track.name]

		if type(s) == "table" then
			local id = track.id

			if mod:get(id .. SUFFIX_VOLUME) == nil and tonumber(s.volume) then
				mod:set(id .. SUFFIX_VOLUME, tonumber(s.volume))
				moved = moved + 1
			end

			if mod:get(id .. SUFFIX_BPM) == nil and tonumber(s.bpm) then
				mod:set(id .. SUFFIX_BPM, tonumber(s.bpm))
			end

			if mod:get(id .. SUFFIX_LIGHT_MODE) == nil then
				if s.random_rainbow then
					mod:set(id .. SUFFIX_LIGHT_MODE, "rainbow")
				else
					mod:set(id .. SUFFIX_LIGHT_MODE, LIGHT_FIXED)
				end
			end

			if mod:get(id .. SUFFIX_COLOUR_ONE) == nil then
				local c = to_channels(s.colour_one)

				if c then
					mod:set(id .. SUFFIX_COLOUR_ONE, c)
				end
			end

			if mod:get(id .. SUFFIX_COLOUR_TWO) == nil then
				local c = to_channels(s.colour_two)

				if c then
					mod:set(id .. SUFFIX_COLOUR_TWO, c)
				end
			end
		end
	end

	return moved
end

M.sync = function(tracks)
	tracks = tracks or M.tracks or {}

	local out = {}

	for _, track in ipairs(tracks) do
		local id = track.id

		out[track.name] = {
			volume = mod:get(id .. SUFFIX_VOLUME) or DEFAULT_VOLUME,
			bpm = mod:get(id .. SUFFIX_BPM) or DEFAULT_BPM,
			random_rainbow = mod:get(id .. SUFFIX_LIGHT_MODE) ~= LIGHT_FIXED,
			colour_one = to_rgb(mod:get(id .. SUFFIX_COLOUR_ONE)),
			colour_two = to_rgb(mod:get(id .. SUFFIX_COLOUR_TWO)),
		}
	end

	mod:set("da_song_settings", out, false)

	return out
end

M.build_widgets = function(tracks)
	local blocks, options = {}, { localize = false }

	options[1] = { text = mod:localize("da_select_song"), value = "none", show_widgets = {} }

	for i = 1, #tracks do
		local track = tracks[i]
		local id = track.id

		blocks[i] = {
			setting_id = id,
			type = "group",
			title = track.name,
			localize = false,
			sub_widgets = {
				{
					setting_id = id .. SUFFIX_VOLUME,
					type = "numeric",
					title = "da_song_volume",
					localize = true,
					default_value = DEFAULT_VOLUME,
					range = { 1, 100 },
					decimals_number = 0,
				},
				{
					setting_id = id .. SUFFIX_BPM,
					type = "numeric",
					title = "da_song_bpm",
					localize = true,
					default_value = DEFAULT_BPM,
					range = { MIN_BPM, MAX_BPM },
					decimals_number = 0,
				},
				{
					setting_id = id .. SUFFIX_LIGHT_MODE,
					type = "dropdown",
					title = "da_random_lights",
					tooltip = "da_random_light_desc",
					localize = true,
					default_value = "rainbow",
					options = {
						{ text = "da_lights_rainbow", value = "rainbow", show_widgets = {} },
						{ text = "da_lights_fixed", value = LIGHT_FIXED, show_widgets = { 1, 2 } },
					},
					sub_widgets = {
						{
							setting_id = id .. SUFFIX_COLOUR_ONE,
							type = "color",
							title = "da_light_one",
							localize = true,
							default_value = DEFAULT_COLOUR,
							has_alpha = false,
						},
						{
							setting_id = id .. SUFFIX_COLOUR_TWO,
							type = "color",
							title = "da_light_two",
							localize = true,
							default_value = DEFAULT_COLOUR,
							has_alpha = false,
						},
					},
				},
			},
		}

		options[i + 1] = { text = track.name, value = id, show_widgets = { i } }
	end

	local stored = mod:get("da_track_selector")

	if stored ~= nil then
		local known = false

		for i = 1, #options do
			if options[i].value == stored then
				known = true
				break
			end
		end

		if not known then
			mod:set("da_track_selector", "none")
		end
	end

	return {
		setting_id = "da_track_selector",
		type = "dropdown",
		title = "da_song_settings",
		default_value = "none",
		options = options,
		sub_widgets = blocks,
	}
end

M.selected_track = function(tracks)
	local id = mod:get("da_track_selector")

	if not id or id == "none" then
		return nil
	end

	for _, track in ipairs(tracks or M.tracks or {}) do
		if track.id == id then
			return track
		end
	end

	return nil
end

return M
