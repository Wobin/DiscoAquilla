local mod = get_mod("Disco Aquila")

local TrackOptions = mod.track_options or mod:io_dofile("Disco Aquila/scripts/mods/Disco Aquila/modules/TrackOptions")

local DiscoAquilaRadio = class("DiscoAquilaRadio")
local SA
local song_list = {}
local path_lookup = {}
local os = os
local os_clock = os.clock
local playlist = {}
local random = PortableRandom:new(os_clock())
local random_range = random.random_range
local table = table
local table_clone = table.shallow_copy
local table_remove = table.remove
local ipairs = ipairs
local tostring = tostring
local string_gsub = string.gsub
local Unit = Unit
local unit_alive = Unit.alive

local FOLLOW_INTERVAL = 0.1
local CHORUS_FILTER = "0.5:0.9:50|60|40:0.4|0.32|0.3:0.25|0.4|0.3:2|2.3|1.3"
local DEFAULT_VOLUME = TrackOptions.DEFAULT_VOLUME
local SONG_DURATION = TrackOptions.SONG_DURATION
local next_station

local function plain(text)
  return (string_gsub(tostring(text), "%%", ""))
end

local function build_song_list()
  local options = mod.track_options

  if not options then return {} end

  local items = {}
  for _, track in ipairs(options.tracks or {}) do
    items[#items + 1] = { file_path = track.name, _path = track.path }
  end
  return items
end

local function play(path, opts, unit)
  local settings = {
    audio_type  = "sfx",
    volume      = opts.volume,
    duration    = opts.duration,
    on_finished = opts.on_finished,
  }
  if opts.filter then
    settings.filters = "chorus=" .. opts.filter
  end
  if opts.pos and opts.pos > 0 then
    settings.pos = opts.pos
  end
  if unit then
    local acc = 0
    settings.on_update = function(pid, dt)
      acc = acc + dt
      if acc >= FOLLOW_INTERVAL then
        acc = 0
        if unit_alive(unit) then
          SA.set_position(pid, unit)
        end
      end
    end
  end
  local play_id = SA.play_file(path, settings, unit)
  if not play_id then return nil end
  return play_id
end

DiscoAquilaRadio.init = function(self)
  SA = mod.simple_audio
  song_list = SA and build_song_list() or {}
  path_lookup = {}
  for _, item in ipairs(song_list) do
    path_lookup[item.file_path] = item._path
  end
  playlist = {}
  next_station = nil
  DiscoAquilaRadio.pick_next(self)
  DiscoAquilaRadio.initialised = true
end

local function draw()
  if #playlist == 0 then
    playlist = table_clone(song_list)
  end

  return table_remove(playlist, random_range(random, 1, #playlist))
end

DiscoAquilaRadio.pick_next = function()
  if #song_list == 0 then
    next_station = nil
    return nil
  end

  next_station = draw()
  return next_station
end

DiscoAquilaRadio.peek_next = function()
  return next_station
end

DiscoAquilaRadio.get_music = function()
  return song_list or {}
end

DiscoAquilaRadio.volume_for = function(_, volume)
  if mod:get("da_apply_master_volume") then
    return mod:get("da_master_volume") or DEFAULT_VOLUME
  end
  return volume or DEFAULT_VOLUME
end

DiscoAquilaRadio.play_sample = function(_, song_name, volume)
  local path = path_lookup[song_name] or song_name
  return play(path, {
    volume      = volume,
    duration    = SONG_DURATION,
    on_finished = function() mod.playingSample = nil end,
  })
end

DiscoAquilaRadio.stop_playing = function(_, id, fade_out)
  SA.stop_file(id, fade_out)
end

local function play_station(station, unit, on_finished)
  local song = station.file_path
  local play_path = station._path

  if mod:get("da_print_song") then
    mod:echo("%s", plain(song))
  end

  local settings = mod:get("da_song_settings") or {}
  local song_settings = settings[song]
  local opts = {
    volume      = DiscoAquilaRadio.volume_for(nil, song_settings and song_settings.volume),
    duration    = SONG_DURATION,
    on_finished = on_finished or function()
      if mod.song == song then
        mod.song = nil
      end
    end,
  }
  if not mod:get("da_remove_filter") then
    opts.filter = CHORUS_FILTER
  end
  return song, play(play_path, opts, unit)
end

local function can_play()
  if #song_list == 0 then
    mod:echo("Cannot read the audio directory")
    return false
  end

  return true
end

DiscoAquilaRadio.play_next = function(self, unit, on_finished)
  if not can_play() then return end

  return play_station(next_station or DiscoAquilaRadio.pick_next(self), unit, on_finished)
end

DiscoAquilaRadio.play_random = DiscoAquilaRadio.play_next

DiscoAquilaRadio.play_fallback = function(_, unit, on_finished)
  if not can_play() then return end

  return play_station(draw(), unit, on_finished)
end

DiscoAquilaRadio.play_spec = function(_, sa_path, opts, unit, pos)
  local spec = {
    volume      = opts and opts.volume,
    duration    = opts and opts.duration,
    on_finished = opts and opts.on_finished,
    pos         = pos,
  }
  if not mod:get("da_remove_filter") then
    spec.filter = CHORUS_FILTER
  end
  return play(sa_path, spec, unit)
end

return DiscoAquilaRadio
