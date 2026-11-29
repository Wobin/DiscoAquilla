-- Title: Disco Aquila
-- Author: Wobin
-- Date: 29/11/2026

local mod = get_mod("Disco Aquila")

local PortableRandom = require("scripts/foundation/utilities/portable_random")
local managers = Managers
local os = os
local os_clock = os.clock
local pairs = pairs
local ipairs = ipairs
local tostring = tostring
local table = table
local table_insert = table.insert
local table_is_empty = table.is_empty
local string_find = string.find
local string_gsub = string.gsub
local string_format = string.format
local math_floor = math.floor
local type = type
local Wwise = Wwise
local Application = Application

local MUSIC_PARAM = "options_music_slider"
local SONG_FADE_OUT = 1
local music_suppressed = false

local function set_music_suppressed(suppress)
  if not (Wwise and Wwise.set_parameter) then return end
  if suppress then
    if music_suppressed then return end
    Wwise.set_parameter(MUSIC_PARAM, 0)
    music_suppressed = true
  elseif music_suppressed then
    Wwise.set_parameter(MUSIC_PARAM, Application.user_setting("sound_settings", MUSIC_PARAM) or 100)
    music_suppressed = false
  end
end

mod.version = mod.get_metadata and mod:get_metadata("version") or "unknown"

local flashlight_unit_large = "content/weapons/player/attachments/flashlights/flashlight_01/flashlight_01"

local unit = Unit
local unit_alive = unit.alive
mod.drones = {}

local function is_enabled()
  return mod:is_enabled() ~= false
end

local function plain(text)
  return (string_gsub(tostring(text), "%%", ""))
end

local function any_drone_active()
  for drone_unit in pairs(mod.drones) do
    if unit_alive(drone_unit) then return true end
  end
  return false
end

local hooks_registered = false

local function in_gameplay()
  return rawget(_G, "Managers") and Managers.state and Managers.state.game_mode ~= nil
end

mod.setup_hooks = function(self)
  if not self.simple_audio then
    self.simple_audio = get_mod("SimpleAudio")
  end
  if not self.simple_audio then
    self:error("Disco Aquila requires the SimpleAudio mod - please install and enable it.")
    return false
  end
  if not hooks_registered then
    self:register_audio_hook()
    hooks_registered = true
  end
  return true
end

local suppress_game_music = false
local stealth_mode = false
local mute_drone = false
local play_once = false
local debug_on = false
local max_fetch_limit = nil
local MIN_DOWNLOAD_MB, MAX_DOWNLOAD_MB, DEFAULT_DOWNLOAD_MB
local share_cfg = nil
local on_share_event

local function refresh_cached_settings()
	suppress_game_music = mod:get("da_suppress_game_music") and true or false
	stealth_mode = mod:get("da_stealth_mode") and true or false
	mute_drone = mod:get("da_mute_drone") and true or false
	play_once = mod:get("da_play_once") and true or false
	debug_on = mod:get("da_debug") and true or false
	if share_cfg then
		share_cfg.on_event = debug_on and on_share_event or nil
	end
	local mb = mod:get("da_share_max_download_mb")
	if type(mb) ~= "number" or mb ~= mb then
		mb = DEFAULT_DOWNLOAD_MB
	elseif mb < MIN_DOWNLOAD_MB then
		mb = MIN_DOWNLOAD_MB
	elseif mb > MAX_DOWNLOAD_MB then
		mb = MAX_DOWNLOAD_MB
	end
	max_fetch_limit = mb * 1024 * 1024
end

local function sync_track_settings()
	local options = mod.track_options

	if options then
		options.sync()
	end
end

local TrackOptions = mod.track_options or mod:io_dofile("Disco Aquila/scripts/mods/Disco Aquila/modules/TrackOptions")
local DEFAULT_VOLUME = TrackOptions.DEFAULT_VOLUME
local DEFAULT_BPM = TrackOptions.DEFAULT_BPM
local SONG_DURATION = TrackOptions.SONG_DURATION
DEFAULT_DOWNLOAD_MB = TrackOptions.DEFAULT_DOWNLOAD_MB
MIN_DOWNLOAD_MB = TrackOptions.MIN_DOWNLOAD_MB
MAX_DOWNLOAD_MB = TrackOptions.MAX_DOWNLOAD_MB
local SETTING_SUFFIXES = TrackOptions.SETTING_SUFFIXES

local DS_PATH = "Disco Aquila/scripts/mods/Disco Aquila/modules/disco_share/"
local DiscoShare = mod:io_dofile(DS_PATH .. "disco_share")(function(name) return mod:io_dofile(DS_PATH .. name) end)
local ShareExtra = mod:io_dofile("Disco Aquila/scripts/mods/Disco Aquila/modules/ShareExtra")

local random = PortableRandom:new(os_clock())
local random_range = random.random_range
local flashlight = mod:io_dofile("Disco Aquila/scripts/mods/Disco Aquila/modules/flashlight")
local radio = mod:io_dofile("Disco Aquila/scripts/mods/Disco Aquila/modules/radio")

local SHARE_CHANNEL = "DiscoAquila.share"
local SHARE_MOD_DIR = "mods/Disco Aquila/"
local REPICK_DELAY = 2
local SILENT_HOLD = 3

local clock = 0
local silent_hold_until = 0
local repick_at = nil
local last_played = nil
local announced = false
local announced_silent = false
local playing_refs = {}
local remote_songs = 0
local FETCH_POLL = 1

local function hear_enabled()
  return mod:get("da_share_hear_others") ~= false
end

local function max_fetch_bytes()
  return max_fetch_limit
end

local function announce_enabled()
  return mod:get("da_share_announce") ~= false
end

local function share_live()
  local share = mod.share
  return share and share.available and share or nil
end

local function astropath_api()
  local astropath = get_mod("Astropath")
  return astropath and astropath.api
end

local function song_blocked()
  return play_once and (mod.song ~= nil or remote_songs > 0)
end

local function next_track_id(station)
  local options = mod.track_options
  return options and options.id_for(station.file_path) or station.file_path
end

local UNKNOWN_OWNER = "a bot or unknown owner"
local SOME_PEER = "a squadmate"

local function clean_name(name)
  if type(name) ~= "string" then return nil end
  name = string_gsub(name, "{#[^}]*}", "")
  name = string_gsub(name, "{#.*$", "")
  name = string_gsub(name, "%%", "")
  if name == "" then return nil end
  return name
end

local function size_text(size)
  if type(size) ~= "number" then return "unknown size" end
  if size >= 1048576 then
    return string_format("%.1f MB", size / 1048576)
  end
  return string_format("%d KB", math_floor(size / 1024 + 0.5))
end

local function owner_label(drone_unit, announce)
  local name = announce and clean_name(announce.peer_name)
  if name then return name end
  local M = rawget(_G, "Managers")
  local state = type(M) == "table" and M.state
  local spawn = type(state) == "table" and state.player_unit_spawn
  if type(spawn) ~= "table" or type(spawn.owner) ~= "function" then return UNKNOWN_OWNER end
  local player = spawn:owner(drone_unit)
  if type(player) ~= "table" or type(player.name) ~= "function" then return UNKNOWN_OWNER end
  return clean_name(player:name()) or UNKNOWN_OWNER
end

local REMOTE_OUTCOME = {
  have = "already have it",
  queued = "queued for download",
  none = "not downloaded",
  unheard = "not downloaded, playing other players' tracks is off",
}

mod.format_share_event = function(kind, fields)
  local name = clean_name(fields.name) or "a track"
  local peer = clean_name(fields.peer_name) or SOME_PEER
  local silent = fields.silent and " (silent)" or ""
  if kind == "announce" then
    return string_format("Sharing: announced %s (%s, seq %s)%s", name, size_text(fields.size), tostring(fields.seq), silent)
  elseif kind == "withdraw" then
    return "Sharing: withdrew " .. name
  elseif kind == "serve" then
    return "Sharing: sending " .. name .. " to " .. peer
  elseif kind == "remote" then
    local outcome
    if fields.have then
      outcome = REMOTE_OUTCOME.have
    elseif fields.heard == false then
      outcome = REMOTE_OUTCOME.unheard
    elseif fields.capped then
      outcome = string_format("over the %s MB download limit", string_format("%g", (max_fetch_limit or 0) / 1048576))
    elseif fields.queued then
      outcome = REMOTE_OUTCOME.queued
    else
      outcome = REMOTE_OUTCOME.none
    end
    return string_format("Sharing: %s announced %s (%s)%s: %s", peer, name, size_text(fields.size), silent, outcome)
  elseif kind == "fetched" then
    return "Sharing: downloaded " .. name .. " from " .. peer
  elseif kind == "fetch_failed" then
    return string_format("Sharing: download of %s from %s failed (%s)", name, peer, clean_name(fields.reason) or "unknown reason")
  elseif kind == "cleared" then
    return "Sharing: " .. peer .. " withdrew their track"
  end
  return "Sharing: " .. tostring(kind)
end

on_share_event = function(kind, fields)
  mod:echo("%s", mod.format_share_event(kind, fields))
end

local DEPLOY_FORMATS = {
  track = "Nuncio-Aquila (%s): %s",
  blocked = "Nuncio-Aquila (%s): blocked by play once",
  silent = "Nuncio-Aquila (%s): silent, mirrors %s",
  cache = "Nuncio-Aquila (%s): %s from cache, %s's lights at %s BPM",
  downloading = "Nuncio-Aquila (%s): downloading %s, %s's lights now, music when it arrives",
  unavailable = "Nuncio-Aquila (%s): %s not available, %s's lights with your track %s",
  late_start = "Nuncio-Aquila (%s): %s started %.1f s in",
  late_fallback = "Nuncio-Aquila (%s): download of %s failed, %s's lights with your track %s",
  late_blocked = "Nuncio-Aquila (%s): %s arrived, blocked by play once",
  late_fallback_blocked = "Nuncio-Aquila (%s): download of %s failed, blocked by play once",
  late_timeout = "Nuncio-Aquila (%s): %s did not arrive in time",
  late_no_share = "Nuncio-Aquila (%s): %s was not played, track sharing stopped",
  late_unheard = "Nuncio-Aquila (%s): %s was not played, playing other players' tracks is off",
  failed = "Nuncio-Aquila (%s): %s could not start",
  no_track = "Nuncio-Aquila (%s): no track to play",
}

mod.format_deploy = function(kind, owner, name, extra)
  local track = clean_name(name) or "a track"
  if kind == "silent" then
    return string_format(DEPLOY_FORMATS.silent, owner, owner)
  elseif kind == "cache" then
    return string_format(DEPLOY_FORMATS.cache, owner, track, owner, tostring(extra))
  elseif kind == "downloading" then
    return string_format(DEPLOY_FORMATS.downloading, owner, track, owner)
  elseif kind == "unavailable" or kind == "late_fallback" then
    return string_format(DEPLOY_FORMATS[kind], owner, track, owner, clean_name(extra) or "a track")
  elseif kind == "late_start" then
    return string_format(DEPLOY_FORMATS.late_start, owner, track, type(extra) == "number" and extra or 0)
  elseif kind == "blocked" or kind == "no_track" then
    return string_format(DEPLOY_FORMATS[kind], owner)
  end
  return string_format(DEPLOY_FORMATS[kind] or DEPLOY_FORMATS.track, owner, track)
end

local function deploy_line(kind, owner, name, extra)
  mod:echo("%s", mod.format_deploy(kind, owner, name, extra))
end

local function deploy_outcome(owner, song, play_id)
  if not song then
    deploy_line("no_track", owner)
  elseif not play_id then
    deploy_line("failed", owner, song)
  else
    deploy_line("track", owner, song)
  end
end

local function want_silent()
  return song_blocked() and clock >= silent_hold_until
end

local function announce_next()
  local share = share_live()
  if not share then
    announced = false
    return
  end
  local station = radio:peek_next()
  if not station or not announce_enabled() then
    share:announce(nil)
    announced = false
    return
  end
  local silent = want_silent()
  share:announce({
    name = station.file_path,
    path = station._path,
    silent = silent,
    extra = ShareExtra.from_track({ id = next_track_id(station) }),
  })
  announced = true
  announced_silent = silent
end

local function repick()
  repick_at = nil
  last_played = nil
  radio:pick_next()
  announce_next()
end

local function shutdown_share()
  local share = mod.share
  if share then
    share:shutdown()
  end
  mod.share = nil
  announced = false
end

local function create_share()
  shutdown_share()
  if not is_enabled() then return end
  local options = mod.track_options
  local cfg = {
    channel_id = SHARE_CHANNEL,
    mod_dir = SHARE_MOD_DIR,
    extensions = options and options.EXTENSIONS or {},
    extra = ShareExtra,
    hear = hear_enabled,
    announce = announce_enabled,
    max_fetch_bytes = max_fetch_bytes,
    on_event = debug_on and on_share_event or nil,
    astropath_api_or_nil = astropath_api(),
  }
  share_cfg = cfg
  local share = DiscoShare.new(mod, cfg)
  mod.share = share
  if share.available then
    share:set_tracks(options and options.tracks or {})
    announce_next()
  end
end

local function revive_share()
  if mod.initialized and not share_live() and astropath_api() then
    create_share()
  end
end

mod.on_all_mods_loaded = function()
  mod:info(mod.version)
  mod:info("disco_share " .. DiscoShare.VERSION)
  refresh_cached_settings()
  sync_track_settings()
  if mod:setup_hooks() and not mod.initialized and in_gameplay() then
    mod:init()
  end
  revive_share()
end

mod.on_game_state_changed = function(status, state_name)
  if not mod.initialized and status == "enter" and state_name == "StateGameplay" then
    if mod:setup_hooks() then
      mod:init()
    end
  end
end

mod.init = function(self)
    if not is_enabled() then return end
    self.package_manager = managers.package
    self.package_id = self.package_manager:load(flashlight_unit_large, "DiscoAquila")
    self.radio = radio:new()
    self.initialized = true
    create_share()
end

local function is_next_track_setting(setting_id)
  local station = radio:peek_next()
  if not station then return false end
  local id = next_track_id(station)
  if setting_id == id then return true end
  for i = 1, #SETTING_SUFFIXES do
    if setting_id == id .. SETTING_SUFFIXES[i] then return true end
  end
  return false
end

mod.on_setting_changed = function(setting_id)
	refresh_cached_settings()

	if setting_id and string_find(setting_id, "^da_song_") then
		sync_track_settings()
		if mod.initialized and is_next_track_setting(setting_id) then
			announce_next()
		end
	elseif setting_id == "da_share_announce" and mod.initialized then
		announce_next()
	end
end

mod.on_settings_reset = function()
	refresh_cached_settings()
	sync_track_settings()
end

mod.report_no_tracks = function()
	local options = mod.track_options
	local reason = options and options.scan_error or "unknown"

	mod:echo("%s", plain("No tracks loaded: " .. reason))
end

mod.preview_selected_track = function()
	local options = mod.track_options

	if not options or not mod.radio then
		return
	end

	if mod.playingSample then
		mod.radio:stop_playing(mod.playingSample)
		mod.playingSample = nil

		return
	end

	local track = options.selected_track()

	if not track then
		return
	end

	mod.playingSample = mod.radio:play_sample(track.name, mod:get(track.id .. TrackOptions.SUFFIX_VOLUME) or DEFAULT_VOLUME)
end

local function flashlight_package_loaded()
  return mod.package_manager and mod.package_id and mod.package_manager:has_loaded_id(mod.package_id)
end

local function spawn_lights(socket, drone_unit)
  for _, colour in ipairs(socket.pending_colours) do
    local light = flashlight:new(mod._world, drone_unit, random_range(random, 0, 1000), colour or nil)
    table_insert(socket.lights, light)
    light:spawn_flashlight()
    light:random_rotate()
  end
  socket.pending_colours = nil
end

local function hold_track(socket, sa_path)
  socket.held = sa_path
  local n = (playing_refs[sa_path] or 0) + 1
  playing_refs[sa_path] = n
  if n == 1 and mod.share then
    mod.share:mark_playing(sa_path, true)
  end
end

local function drop_track(socket)
  local sa_path = socket.held
  if not sa_path then return end
  socket.held = nil
  local n = (playing_refs[sa_path] or 1) - 1
  if n > 0 then
    playing_refs[sa_path] = n
    return
  end
  playing_refs[sa_path] = nil
  if mod.share then
    mod.share:mark_playing(sa_path, false)
  end
end

local function end_remote_song(socket)
  drop_track(socket)
  if socket.counted then
    socket.counted = nil
    remote_songs = remote_songs - 1
  end
end

local function count_remote_song(socket)
  if not socket.counted then
    socket.counted = true
    remote_songs = remote_songs + 1
  end
end

local function song_finished(socket)
  if socket.ended then return end
  socket.ended = true
  end_remote_song(socket)
  if socket.song and mod.song == socket.song then
    mod.song = nil
  end
end

local function on_song_finished(socket)
  return function() song_finished(socket) end
end

local function set_playing(socket, play_id)
  socket.play_id = play_id
  socket.ended = nil
  socket.next_check = clock + FETCH_POLL
end

local function check_playing(socket)
  socket.next_check = clock + FETCH_POLL
  local SA = mod.simple_audio
  local is_playing = SA and SA.is_file_playing
  if not is_playing or is_playing(socket.play_id) then return end
  song_finished(socket)
end

local function stop_sample()
  if mod.playingSample and mod.radio then
    mod.radio:stop_playing(mod.playingSample)
  end
  mod.playingSample = nil
end

local function release_drone(socket)
  for _, light in pairs(socket.lights) do
    light:despawn()
  end
  socket.lights = {}
  socket.pending_colours = nil
  socket.awaiting = nil
  end_remote_song(socket)
  if socket.is_local then
    socket.is_local = nil
    repick_at = clock + REPICK_DELAY
  end
  if socket.play_id and mod.radio then
    mod.radio:stop_playing(socket.play_id, SONG_FADE_OUT)
    if mod.song == socket.song then
      mod.song = nil
    end
  end
  socket.play_id = nil
end

local function teardown()
  set_music_suppressed(false)
  stop_sample()
  for _, socket in pairs(mod.drones) do
    release_drone(socket)
  end
  mod.drones = {}
end

mod.deinit = function(self)
  teardown()
  shutdown_share()
  if self.package_manager and self.package_id then
    self.package_manager:release(self.package_id)
    self.package_id = nil
  end
  self.package_manager = nil
  self.radio = nil
  self.initialized = false
end

mod.on_unload = function(exit_game)
  mod:deinit()
end

mod.on_disabled = function(initial_call)
  teardown()
  shutdown_share()
end

mod.on_enabled = function(initial_call)
  if not mod.initialized then
    if in_gameplay() and mod:setup_hooks() then
      mod:init()
    end
    return
  end
  revive_share()
end

local cleanupdelta = 0
local cleanup_interval = 10

local trash = {}
local poll_fetch

mod.update = function(dt, t)
  if not mod.initialized or not is_enabled() then return end

  clock = clock + dt

  local share = mod.share
  if share then
    share:update(dt)
    if announced and want_silent() ~= announced_silent then
      announce_next()
    end
  end

  if repick_at and clock >= repick_at then
    repick()
  end

  set_music_suppressed(suppress_game_music and any_drone_active())

  if table_is_empty(mod.drones) then return end

  for drone_unit, socket in pairs(mod.drones) do
    if not unit_alive(drone_unit) then
      cleanupdelta = cleanup_interval + 1
    else
      if socket.awaiting and clock >= socket.next_poll then
        poll_fetch(socket, drone_unit)
      end
      if socket.play_id and not socket.ended and clock >= socket.next_check then
        check_playing(socket)
      end
      if socket.pending_colours then
        if flashlight_package_loaded() then
          spawn_lights(socket, drone_unit)
        end
      elseif not stealth_mode then
        socket.delta = socket.delta + dt
        if socket.delta > socket.interval then
          for _, light in pairs(socket.lights) do
            light:random_rotate()
          end
          socket.delta = 0
        end
      end
    end
  end

  if cleanupdelta > cleanup_interval then
    for drone_unit, socket in pairs(mod.drones) do
      if not unit_alive(drone_unit) then
        trash[drone_unit] = true
        release_drone(socket)
      end
    end
    for rubbish in pairs(trash) do
      mod.drones[rubbish] = nil
    end
    table.clear(trash)
    cleanupdelta = 0
  else
    cleanupdelta = cleanupdelta + dt
  end
end


local function queue_lights(socket, drone_unit, rainbow, colour_one, colour_two)
  if table_is_empty(socket.lights) and not socket.pending_colours and not stealth_mode then
    if not rainbow then
      socket.pending_colours = { colour_one, colour_two, colour_one, colour_two }
    else
      socket.pending_colours = { false, false, false, false }
    end
    if flashlight_package_loaded() then
      spawn_lights(socket, drone_unit)
    end
  end
end

local function start_remote_song(socket, drone_unit, sa_path, pos)
  socket.awaiting = nil
  if song_blocked() then return nil, true end
  local play_id = radio:play_spec(sa_path, {
    volume = radio:volume_for(DEFAULT_VOLUME),
    duration = SONG_DURATION - pos,
    on_finished = on_song_finished(socket),
  }, drone_unit, pos)
  if not play_id then return end
  set_playing(socket, play_id)
  hold_track(socket, sa_path)
  count_remote_song(socket)
  if mod:get("da_print_song") then
    local announce = socket.announce
    mod:echo("%s", (clean_name(announce.peer_name) or "") .. ": " .. (clean_name(announce.name) or ""))
  end
  return play_id
end

local function start_remote_fallback(socket, drone_unit)
  socket.awaiting = nil
  if song_blocked() then return nil, nil, true end
  local song, play_id = radio:play_fallback(drone_unit, on_song_finished(socket))
  if not play_id then return song end
  set_playing(socket, play_id)
  count_remote_song(socket)
  return song, play_id
end

local function remote_fallback_line(kind, socket, drone_unit, song, play_id, blocked)
  local announce = socket.announce
  local owner = owner_label(drone_unit, announce)
  if blocked then
    deploy_line(kind == "late_fallback" and "late_fallback_blocked" or "blocked", owner, announce.name)
  elseif not song then
    deploy_line("no_track", owner)
  elseif not play_id then
    deploy_line("failed", owner, song)
  else
    deploy_line(kind, owner, announce.name, song)
  end
end

poll_fetch = function(socket, drone_unit)
  socket.next_poll = clock + FETCH_POLL
  local share = share_live()
  local stamp = socket.remote
  if socket.play_id or not share or not stamp or clock - socket.deployed_t >= SONG_DURATION then
    if debug_on and not socket.play_id and socket.announce then
      local why = "late_timeout"
      if not share then
        why = "late_no_share"
      elseif not hear_enabled() then
        why = "late_unheard"
      end
      deploy_line(why, owner_label(drone_unit, socket.announce), socket.announce.name)
    end
    socket.awaiting = nil
    return
  end
  local status, sa_path = share:status(stamp.crc, stamp.size)
  if status == "none" then
    local song, play_id, blocked = start_remote_fallback(socket, drone_unit)
    if debug_on then
      remote_fallback_line("late_fallback", socket, drone_unit, song, play_id, blocked)
    end
  elseif status == "fetching" then
    share:on_ready(stamp.crc, stamp.size, socket.on_ready)
  elseif status == "ready" and socket.on_ready then
    socket.on_ready(sa_path)
  end
end

local function trip_remote(socket, drone_unit, share, announce)
  if announce.silent or song_blocked() then
    if debug_on then
      deploy_line(announce.silent and "silent" or "blocked", owner_label(drone_unit, announce))
    end
    return true
  end
  local extra = announce.extra
  local crc, size = announce.crc, announce.size
  local status, sa_path = share:status(crc, size)

  socket.remote = { crc = crc, size = size }
  socket.announce = announce
  socket.deployed_t = clock
  socket.interval = 60 / extra.bpm
  mod.drones[drone_unit] = socket
  local to_rgb = TrackOptions.to_rgb
  queue_lights(socket, drone_unit, extra.rainbow ~= 0, to_rgb(extra.colour_one), to_rgb(extra.colour_two))

  if status == "ready" then
    local play_id = start_remote_song(socket, drone_unit, sa_path, 0)
    if debug_on then
      local owner = owner_label(drone_unit, announce)
      if play_id then
        deploy_line("cache", owner, announce.name, extra.bpm)
      else
        deploy_line("failed", owner, announce.name)
      end
    end
    return true
  end

  if status ~= "fetching" then
    local song, play_id, blocked = start_remote_fallback(socket, drone_unit)
    if debug_on then
      remote_fallback_line("unavailable", socket, drone_unit, song, play_id, blocked)
    end
    return true
  end

  socket.on_ready = function(ready_path)
    if mod.drones[drone_unit] ~= socket or not unit_alive(drone_unit) or socket.play_id then return end
    if not hear_enabled() then
      socket.awaiting = nil
      if debug_on then
        deploy_line("late_unheard", owner_label(drone_unit, announce), announce.name)
      end
      return
    end
    local pos = clock - socket.deployed_t
    if pos >= SONG_DURATION then return end
    local play_id, blocked = start_remote_song(socket, drone_unit, ready_path, pos)
    if debug_on then
      local owner = owner_label(drone_unit, announce)
      if play_id then
        deploy_line("late_start", owner, announce.name, pos)
      elseif blocked then
        deploy_line("late_blocked", owner, announce.name)
      else
        deploy_line("failed", owner, announce.name)
      end
    end
  end
  socket.awaiting = true
  socket.next_poll = clock + FETCH_POLL
  if debug_on then
    deploy_line("downloading", owner_label(drone_unit, announce), announce.name)
  end
  share:on_ready(crc, size, socket.on_ready)
  return true
end

local function local_drone_alive(except_unit)
  for drone_unit, socket in pairs(mod.drones) do
    if socket.is_local and drone_unit ~= except_unit and unit_alive(drone_unit) then return true end
  end
  return false
end

local function repick_due(drone_unit)
  if repick_at then return clock >= repick_at end
  return last_played ~= nil and radio:peek_next() == last_played and not local_drone_alive(drone_unit)
end

local trip_disco = function(drone)
  if not mod.initialized or not drone or not drone._world then return end
  mod._world = drone._world
  local drone_unit = drone._unit

  local socket = mod.drones[drone_unit] or { lights = {}, delta = 0 }
  if socket.remote then return end

  local account_id, is_local = DiscoShare.owner_account_of_unit(drone_unit)
  local song, play_id
  if account_id and is_local then
    if song_blocked() then
      if debug_on then deploy_line("blocked", "you") end
      return
    end
    if repick_due(drone_unit) then
      repick()
    end
    song, play_id = radio:play_next(drone_unit, on_song_finished(socket))
    if song then
      socket.is_local = true
      last_played = radio:peek_next()
      silent_hold_until = clock + SILENT_HOLD
    end
    if debug_on then deploy_outcome("you", song, play_id) end
  else
    local share = share_live()
    local announce = share and account_id and share:remote(account_id)
    if announce and trip_remote(socket, drone_unit, share, announce) then return end
    if song_blocked() then
      if debug_on then deploy_line("blocked", owner_label(drone_unit)) end
      return
    end
    song, play_id = radio:play_fallback(drone_unit, on_song_finished(socket))
    if debug_on then deploy_outcome(owner_label(drone_unit), song, play_id) end
  end

  if not song then return end

  local settings = mod:get("da_song_settings") or {}
  local song_settings = settings[song] or {}
  socket.interval = 60 / (song_settings.bpm or DEFAULT_BPM)
  mod.drones[drone_unit] = socket
  queue_lights(socket, drone_unit, song_settings.random_rainbow, song_settings.colour_one, song_settings.colour_two)
  if play_id then
    set_playing(socket, play_id)
    socket.song = song
    mod.song = song
  end
end

mod.register_audio_hook = function()
  mod:hook_require("scripts/components/area_buff_drone", function(AreaBuffDrone)
    mod:hook_safe(AreaBuffDrone, "_deploy", function(self)
      trip_disco(self)
    end)
    mod:hook_safe(AreaBuffDrone, "destroy", function(self, drone_unit)
      local socket = mod.drones[drone_unit]
      if socket then
        release_drone(socket)
        mod.drones[drone_unit] = nil
      end
    end)
  end)

  mod.simple_audio.hook_sound("buff_drone", function(_, sound_name)
    return not (mute_drone and is_enabled())
  end)
end

if in_gameplay() then
  refresh_cached_settings()
  sync_track_settings()
  if mod:setup_hooks() and not mod.initialized then
    mod:init()
  end
end
