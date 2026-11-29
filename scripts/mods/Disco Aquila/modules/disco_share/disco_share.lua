local rawget = rawget
local type = type
local tostring = tostring
local pcall = pcall
local setmetatable = setmetatable
local string_gsub = string.gsub

local HANDLERS = { "on_state", "on_message", "on_peer" }

local function noop()
	return nil
end

local Inert = {
	available = false,
	set_tracks = noop,
	announce = noop,
	remote = noop,
	status = noop,
	on_ready = noop,
	mark_playing = noop,
	update = noop,
	shutdown = noop,
}
Inert.__index = Inert

local function inert()
	return setmetatable({}, Inert)
end

local function plain(text)
	return (string_gsub(tostring(text), "%%", ""))
end

local function method(object, name)
	return type(object) == "table" and type(object[name]) == "function"
end

local function mod_name(mod)
	if method(mod, "get_readable_name") then
		return tostring(mod:get_readable_name())
	end
	if method(mod, "get_name") then
		return tostring(mod:get_name())
	end
	return "this mod"
end

return function(load)
	local Crc32 = load("crc32")
	local Wire = load("wire")
	local Library = load("library")
	local Channel = load("channel")
	local Pacer = load("pacer")
	local CHANNEL_MAX_SIZE = Wire.PART_BYTES + 64

	local DiscoShare = {}
	DiscoShare.VERSION = "1.0.0"

	function DiscoShare.new(mod, cfg)
		local api = cfg.astropath_api_or_nil
		if type(api) ~= "table" or type(api.register) ~= "function" then
			mod:info(plain("Track sharing is unavailable: Astropath is not installed or loads after " .. mod_name(mod) .. "."))
			return inert()
		end

		local registered, chan, reason = pcall(api.register, cfg.channel_id, mod, { max_size = CHANNEL_MAX_SIZE })
		if not registered or not chan then
			mod:info(plain("Track sharing is unavailable: " .. tostring(registered and reason or chan)))
			return inert()
		end

		local deps = cfg.deps or {}
		local Mods = rawget(_G, "Mods")
		local lua = Mods and Mods.lua
		local io = deps.io or (lua and lua.io)
		local os = deps.os or (lua and lua.os) or {}
		if not io then
			mod:info("Track sharing is unavailable: file access is missing.")
			return inert()
		end
		local file_stat = deps.file_stat or load("file_stat")

		local library = Library.new({
			io = io,
			os = os,
			stat = file_stat.stat,
			list_dir = file_stat.list_dir,
			mkdir = file_stat.mkdir,
			open_read = file_stat.open_read,
			crc32 = Crc32,
			mod_dir = cfg.mod_dir,
			budget_bytes = cfg.budget_bytes,
			frame_bytes = cfg.frame_bytes,
			max_hash_bytes = Wire.MAX_TRACK_BYTES,
			now = cfg.now or os.time or function() return 0 end,
			io_prefix = deps.io_prefix,
		})
		library:load()
		if not library.writable then
			mod:info("The received folder cannot be written. Shared tracks will not be cached.")
		end

		local built, share = pcall(Channel.new, mod, cfg, api, chan, library, Wire, Pacer)
		if not built then
			for i = 1, #HANDLERS do
				local name = HANDLERS[i]
				if type(chan) == "table" and type(chan[name]) == "function" then
					pcall(chan[name], chan, nil)
				end
			end
			library:close()
			mod:info(plain("Track sharing is unavailable: " .. tostring(share)))
			return inert()
		end
		mod:info(plain("Track sharing is active on channel " .. tostring(cfg.channel_id) .. "."))
		return share
	end

	function DiscoShare.owner_account_of_unit(unit)
		local Managers = rawget(_G, "Managers")
		if type(Managers) ~= "table" then
			return nil
		end
		local state = Managers.state
		if type(state) ~= "table" then
			return nil
		end
		local spawn = state.player_unit_spawn
		if not method(spawn, "owner") then
			return nil
		end
		local player = spawn:owner(unit)
		if not method(player, "account_id") then
			return nil
		end
		local account_id = player:account_id()
		if account_id == nil then
			return nil
		end
		local manager = Managers.player
		local local_player = method(manager, "local_player_safe") and manager:local_player_safe(1)
		local is_local = false
		if local_player then
			if local_player == player then
				is_local = true
			elseif method(local_player, "account_id") and local_player:account_id() == account_id then
				is_local = true
			end
		end
		return account_id, is_local
	end

	return DiscoShare
end
