local mod = get_mod("Disco Aquila")

local TrackOptions = mod.track_options or mod:io_dofile("Disco Aquila/scripts/mods/Disco Aquila/modules/TrackOptions")

local M = {}

local math_floor = math.floor
local tonumber = tonumber
local type = type

local DEFAULT_BPM = TrackOptions.DEFAULT_BPM
local DEFAULT_COLOUR = TrackOptions.DEFAULT_COLOUR
local MIN_BPM = TrackOptions.MIN_BPM
local MAX_BPM = TrackOptions.MAX_BPM
local LIGHT_FIXED = TrackOptions.LIGHT_FIXED
local SUFFIX_BPM = TrackOptions.SUFFIX_BPM
local SUFFIX_LIGHT_MODE = TrackOptions.SUFFIX_LIGHT_MODE
local SUFFIX_COLOUR_ONE = TrackOptions.SUFFIX_COLOUR_ONE
local SUFFIX_COLOUR_TWO = TrackOptions.SUFFIX_COLOUR_TWO

local function byte(v)
  v = tonumber(v) or 0
  if v < 0 then v = 0 end
  if v > 255 then v = 255 end
  return math_floor(v + 0.5)
end

local function colour(c)
  c = type(c) == "table" and c or DEFAULT_COLOUR
  return { byte(c[1]), byte(c[2]), byte(c[3]), byte(c[4]) }
end

local function write_colour(writer, c)
  for i = 1, 4 do
    writer:u8(c[i])
  end
end

local function read_colour(reader)
  local c = {}
  for i = 1, 4 do
    c[i] = reader:u8()
  end
  return c
end

M.encode = function(writer, x)
  local bpm = tonumber(x.bpm) or DEFAULT_BPM
  if bpm < MIN_BPM then bpm = MIN_BPM end
  if bpm > MAX_BPM then bpm = MAX_BPM end
  writer:u16(math_floor(bpm + 0.5))
  writer:u8(x.rainbow and x.rainbow ~= 0 and 1 or 0)
  write_colour(writer, colour(x.colour_one))
  write_colour(writer, colour(x.colour_two))
end

M.decode = function(reader)
  local bpm = reader:u16()
  local rainbow = reader:u8()
  local colour_one = read_colour(reader)
  local colour_two = read_colour(reader)
  if not reader:ok() or bpm < MIN_BPM or bpm > MAX_BPM then
    return nil
  end
  return { bpm = bpm, rainbow = rainbow, colour_one = colour_one, colour_two = colour_two }
end

M.from_track = function(track)
  local id = track.id
  return {
    bpm = mod:get(id .. SUFFIX_BPM) or DEFAULT_BPM,
    rainbow = mod:get(id .. SUFFIX_LIGHT_MODE) ~= LIGHT_FIXED and 1 or 0,
    colour_one = colour(mod:get(id .. SUFFIX_COLOUR_ONE)),
    colour_two = colour(mod:get(id .. SUFFIX_COLOUR_TWO)),
  }
end

return M
