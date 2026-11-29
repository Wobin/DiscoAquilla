local pairs = pairs
local next = next
local type = type
local setmetatable = setmetatable
local pcall = pcall
local string_lower = string.lower
local string_match = string.match
local string_gsub = string.gsub
local tostring = tostring
local table_concat = table.concat
local math_min = math.min
local math_max = math.max
local math_huge = math.huge

local REQUEST_TIMEOUT = 10
local MAX_TIMEOUTS = 3
local BACKOFF = { 10, 30 }
local MAX_VERIFY_FAILS = 2
local MIN_UPLOAD_HOLD = 1
local ACK_TIMEOUT = 30
local SYNC_INTERVAL = 10
local U32 = 4294967296

local Channel = {}
Channel.__index = Channel

local epochs_made = 0

local function new_epoch(library, owner)
	epochs_made = epochs_made + 1
	local os = type(library.os) == "table" and library.os or {}
	local seconds = type(os.time) == "function" and os.time() or 0
	local cpu = type(os.clock) == "function" and os.clock() or 0
	local epoch = library.crc32.of(tostring(seconds) .. ":" .. tostring(cpu) .. ":" .. epochs_made .. ":" .. tostring(owner))
	if epoch == 0 then
		epoch = 1
	end
	return epoch
end

local function key_of(crc, size)
	return crc .. ":" .. size
end

local function ext_of(path)
	local ext = type(path) == "string" and string_match(path, "%.([%w]+)$")
	return ext and string_lower(ext)
end

local function plain(text)
	return (string_gsub(tostring(text), "%%", ""))
end

local function call_flag(fn)
	if fn == nil then
		return true
	end
	return fn() and true or false
end

local REASON_VERIFY = "the file did not verify"
local REASON_NO_REPLY = "the owner did not reply"
local REASON_UNREACHABLE = "the owner could not be reached"
local REASON_GONE = "the owner left or withdrew the track"
local REASON_RETARGET = "the owner announced another track"

local function call_cap(fn)
	if fn == nil then
		return math_huge
	end
	local cap = fn()
	if type(cap) ~= "number" then
		return math_huge
	end
	return cap
end

function Channel.new(mod, cfg, api, chan, library, wire, pacer)
	local self = setmetatable({}, Channel)
	self.available = true
	self.mod = mod
	self.cfg = cfg
	self.api = api
	self.chan = chan
	self.library = library
	self.wire = wire
	self.pacer = pacer
	self.pace = pacer.shared()
	self.ext_set = {}
	local extensions = cfg.extensions or {}
	for i = 1, #extensions do
		self.ext_set[string_lower(extensions[i])] = true
	end
	self.now = 0
	self.seq = 0
	self.last_path = nil
	self.pending = nil
	self.current = nil
	self.previous = nil
	self.published = false
	self.remotes = {}
	self.remote_keys = {}
	self.fetches = {}
	self.busy = {}
	self.uploads = {}
	self.serves = {}
	self.links = {}
	self.streams = {}
	self.sync_seq = 0
	self.link_base = 0
	self.epoch = new_epoch(library, self)
	self.frame_bytes = library.frame_bytes
	self.unshareable = {}
	self.heard = call_flag(cfg.hear)
	self.cap = call_cap(cfg.max_fetch_bytes)
	self.closed = false
	self.published_name = nil
	self.event_failed = false

	chan:on_state(function(peer, data)
		self:_on_state(peer, data)
	end)
	chan:on_message(function(peer, data)
		self:_on_message(peer, data)
	end)
	chan:on_peer(function(peer, connected)
		self:_on_peer(peer, connected)
	end)

	if self.heard then
		self:_replay_states()
	end

	return self
end

function Channel:set_tracks(tracks)
	if self.closed or type(tracks) ~= "table" then
		return nil
	end
	local library = self.library
	for i = 1, #tracks do
		local track = tracks[i]
		local path = type(track) == "table" and track.path
		if type(path) == "string" and not library:shareable(path) and not self.unshareable[path] then
			self.unshareable[path] = true
			self.mod:info(plain("Track cannot be shared because of its file name: " .. tostring(track.name or path)))
		end
	end
	library:queue_local(tracks)
	return nil
end

function Channel:_emit(kind, fields)
	local on_event = self.cfg.on_event
	if type(on_event) ~= "function" then
		return
	end
	local ok, err = pcall(on_event, kind, fields)
	if not ok and not self.event_failed then
		self.event_failed = true
		self.mod:info(plain("Track sharing event handler failed: " .. tostring(err)))
	end
end

function Channel:_withdrawn(was_published)
	if was_published and self.cfg.on_event then
		self:_emit("withdraw", { name = self.published_name })
	end
end

function Channel:_clear()
	local was = self.published
	self.pending = nil
	self.current = nil
	self.previous = nil
	self.published = false
	self.chan:set_state(nil)
	self:_withdrawn(was)
end

function Channel:_unpublish()
	if self.published then
		self.published = false
		self.chan:set_state(nil)
		self:_withdrawn(true)
	end
end

function Channel:announce(spec)
	if self.closed then
		return nil
	end
	if spec == nil or not call_flag(self.cfg.announce) then
		self:_clear()
		return nil
	end
	local path = spec.path
	local ext = ext_of(path)
	if not ext or not self.ext_set[ext] then
		self:_clear()
		return nil
	end
	if path ~= self.last_path then
		self.seq = (self.seq + 1) % 65536
		self.last_path = path
	end
	local extra_bytes = ""
	local codec = self.cfg.extra
	if codec then
		local writer = self.api.writer()
		codec.encode(writer, spec.extra)
		extra_bytes = writer:finish()
	end
	self.pending = {
		seq = self.seq,
		silent = spec.silent and 1 or 0,
		name = type(spec.name) == "string" and spec.name or "",
		ext = ext,
		path = path,
		extra_bytes = extra_bytes,
	}
	local library = self.library
	if not library:local_crc(path) then
		if not library:hashing(path) then
			library:queue_local({ { path = path } })
		end
		library:prioritize(path)
	end
	self:_try_publish()
	return nil
end

function Channel:_try_publish()
	local p = self.pending
	local library = self.library
	local crc, size = library:local_crc(p.path)
	if not crc then
		if not library:hashing(p.path) then
			self.pending = nil
			self:_unpublish()
		end
		return
	end
	self.pending = nil
	if size == 0 or size > self.wire.MAX_TRACK_BYTES then
		self:_clear()
		return
	end
	local current = self.current
	if not (current and current.crc == crc and current.size == size) then
		self.previous = current
	end
	self.current = { crc = crc, size = size, path = p.path, name = p.name }
	self.published = true
	self.published_name = p.name
	self.chan:set_state(self.wire.encode_announce(self.api, {
		seq = p.seq,
		silent = p.silent,
		name = p.name,
		ext = p.ext,
		size = size,
		crc = crc,
		extra_bytes = p.extra_bytes,
	}))
	if self.cfg.on_event then
		self:_emit("announce", { name = p.name, size = size, seq = p.seq, silent = p.silent ~= 0 })
	end
end

function Channel:_served_path(crc, size)
	local c, p = self.current, self.previous
	if c and c.crc == crc and c.size == size then
		return c.path, c.name
	end
	if p and p.crc == crc and p.size == size then
		return p.path, p.name
	end
	return nil
end

function Channel:_on_state(peer, data)
	if self.closed then
		return
	end
	local id = peer.account_id
	if id == nil then
		return
	end
	local sid = peer.steam_id
	local a = data ~= nil and self.wire.decode_announce(self.api, data, self.ext_set)
	local extra
	if a and self.cfg.extra then
		extra = self.cfg.extra.decode(self.api.reader(a.extra_bytes))
		if extra == nil then
			a = nil
		end
	end
	if not a then
		local had = self.remotes[id]
		self.remotes[id] = nil
		self.remote_keys[id] = nil
		self:_drop_source(sid)
		if had and self.cfg.on_event then
			self:_emit("cleared", { peer_name = peer.name or had.peer_name })
		end
		return
	end
	local key = key_of(a.crc, a.size)
	local keys = self.remote_keys[id]
	if not keys then
		self.remote_keys[id] = { current = key }
	elseif keys.current ~= key then
		keys.previous = keys.current
		keys.current = key
		self:_retarget(sid, key, keys.previous)
	end
	self.remotes[id] = {
		name = a.name,
		seq = a.seq,
		crc = a.crc,
		size = a.size,
		silent = a.silent ~= 0,
		extra = extra,
		peer_name = peer.name,
	}
	self:_want(peer, a.crc, a.size, a.ext, a.name)
	if self.cfg.on_event then
		local have = self.library:find(a.crc, a.size) ~= nil
		local queued = self.fetches[key] ~= nil
		self:_emit("remote", {
			peer_name = peer.name,
			name = a.name,
			size = a.size,
			have = have,
			capped = not have and not queued and a.size > call_cap(self.cfg.max_fetch_bytes),
			queued = queued,
			silent = a.silent ~= 0,
			heard = call_flag(self.cfg.hear),
		})
	end
end

function Channel:_want(peer, crc, size, ext, name)
	if not call_flag(self.cfg.hear) or not self.library.writable then
		return
	end
	if self.library:find(crc, size) then
		return
	end
	local key = key_of(crc, size)
	local sid = peer.steam_id
	local fetch = self.fetches[key]
	if not fetch and size > call_cap(self.cfg.max_fetch_bytes) then
		return
	end
	if fetch then
		if not fetch.exhausted[sid] then
			fetch.sources[sid] = peer
		end
		return
	end
	fetch = {
		key = key,
		crc = crc,
		size = size,
		ext = ext,
		name = name,
		peer_name = peer.name,
		sources = { [sid] = peer },
		asked = {},
		timeouts = {},
		exhausted = {},
		callbacks = {},
		verify_fails = 0,
		state = "idle",
		next_at = self.now,
		peer = nil,
		deadline = nil,
		touched = false,
	}
	self.fetches[key] = fetch
	self:_schedule(fetch)
end

function Channel:_release(fetch)
	for sid, f in pairs(self.busy) do
		if f == fetch then
			self.busy[sid] = nil
		end
	end
end

function Channel:_fail(fetch, reason, peer_name)
	self.fetches[fetch.key] = nil
	self:_release(fetch)
	fetch.callbacks = {}
	fetch.parts = nil
	fetch.state = "failed"
	if self.cfg.on_event then
		self:_emit("fetch_failed", { peer_name = peer_name or fetch.peer_name, name = fetch.name, reason = reason })
	end
end

function Channel:_pick_source(fetch)
	local sid = fetch.peer
	if sid and fetch.sources[sid] then
		return sid
	end
	local free
	for candidate in pairs(fetch.sources) do
		if not self.busy[candidate] then
			return candidate
		end
		free = free or candidate
	end
	return free
end

function Channel:_schedule(fetch)
	if fetch.state == "waiting" then
		if fetch.touched then
			fetch.touched = false
			fetch.deadline = self.now + REQUEST_TIMEOUT
			return
		end
		if self.now < fetch.deadline then
			return
		end
		local sid = fetch.peer
		if self.busy[sid] == fetch then
			self.busy[sid] = nil
		end
		local n = (fetch.timeouts[sid] or 0) + 1
		fetch.timeouts[sid] = n
		fetch.state = "idle"
		if n >= MAX_TIMEOUTS then
			fetch.sources[sid] = nil
			fetch.exhausted[sid] = true
			fetch.peer = nil
			fetch.next_at = self.now
		else
			fetch.next_at = self.now + BACKOFF[n]
		end
	end
	if fetch.state ~= "idle" or self.now < fetch.next_at then
		return
	end
	local sid = self:_pick_source(fetch)
	if not sid then
		self:_fail(fetch, REASON_NO_REPLY)
		return
	end
	local holder = self.busy[sid]
	if holder and holder ~= fetch then
		return
	end
	local peer = fetch.sources[sid]
	if not self.chan:send(peer, self.wire.encode_request(self.api, fetch.crc, fetch.size, self.epoch)) then
		fetch.sources[sid] = nil
		fetch.exhausted[sid] = true
		if fetch.peer == sid then
			fetch.peer = nil
		end
		if not next(fetch.sources) then
			self:_fail(fetch, REASON_UNREACHABLE, peer and peer.name)
		end
		return
	end
	fetch.asked[sid] = true
	fetch.peer = sid
	fetch.peer_name = peer.name
	fetch.state = "waiting"
	fetch.touched = false
	fetch.deadline = self.now + REQUEST_TIMEOUT
	fetch.parts = {}
	fetch.received = 0
	self.busy[sid] = fetch
end

function Channel:_drop_fetch_source(fetch, sid, exhaust)
	local gone = fetch.sources[sid]
	fetch.sources[sid] = nil
	if exhaust then
		fetch.exhausted[sid] = true
	end
	if fetch.peer == sid and fetch.state == "waiting" then
		fetch.state = "idle"
		fetch.next_at = self.now
		fetch.peer = nil
	end
	if self.busy[sid] == fetch then
		self.busy[sid] = nil
	end
	if fetch.state ~= "verifying" and not next(fetch.sources) then
		self:_fail(fetch, exhaust and REASON_GONE or REASON_RETARGET, gone and gone.name)
	end
end

function Channel:_drop_source(sid)
	for _, fetch in pairs(self.fetches) do
		if fetch.sources[sid] then
			self:_drop_fetch_source(fetch, sid, true)
		end
	end
	self.busy[sid] = nil
end

function Channel:_retarget(sid, current, previous)
	for key, fetch in pairs(self.fetches) do
		if key ~= current and key ~= previous and fetch.sources[sid] then
			self:_drop_fetch_source(fetch, sid, false)
		end
	end
end

function Channel:_on_peer(peer, connected)
	if self.closed or connected then
		return
	end
	local sid = peer.steam_id
	if peer.account_id ~= nil then
		self.remotes[peer.account_id] = nil
		self.remote_keys[peer.account_id] = nil
	end
	self.uploads[sid] = nil
	self:_drop_serve(sid)
	self.links[sid] = nil
	self:_drop_source(sid)
end

function Channel:_drop_serve(sid)
	local job = self.serves[sid]
	if job then
		self.serves[sid] = nil
		self.pacer.leave_serve(self.pace, sid, job)
		if job.handle then
			job.handle:close()
			job.handle = nil
		end
	end
end

function Channel:_on_message(peer, data)
	if self.closed then
		return
	end
	local wire = self.wire
	local kind, a, b, c, d, e, f = wire.decode_message(self.api, data)
	if kind == wire.REQUEST then
		self:_serve(peer, a, b, c)
	elseif kind == wire.PART then
		self:_on_part(peer, a, b, c, d, e, f)
	elseif kind == wire.ACK then
		self:_on_ack(peer, a, b, c, d)
	elseif kind == wire.SYNC then
		self:_on_sync(peer, a, b, c, d)
	end
end

function Channel:_on_sync(peer, owner_epoch, receiver_epoch, sync_id, marker)
	if receiver_epoch ~= self.epoch then
		return
	end
	local sid = peer.steam_id
	local stream = self.streams[sid]
	if not stream then
		stream = { owner_epoch = 0, sync_id = 0, arrived = 0 }
		self.streams[sid] = stream
	end
	stream.owner_epoch = owner_epoch
	stream.sync_id = sync_id
	stream.arrived = marker
	self.chan:send(peer, self.wire.encode_ack(self.api, owner_epoch, receiver_epoch, sync_id, marker))
end

function Channel:_on_part(peer, crc, size, offset, owner_epoch, receiver_epoch, bytes)
	if receiver_epoch ~= self.epoch then
		return
	end
	local stream = self.streams[peer.steam_id]
	if not stream or stream.owner_epoch ~= owner_epoch then
		return
	end
	local arrived = (stream.arrived + #bytes) % U32
	stream.arrived = arrived
	self.chan:send(peer, self.wire.encode_ack(self.api, owner_epoch, receiver_epoch, stream.sync_id, arrived))
	self:_receive_part(peer, crc, size, offset, bytes)
end

function Channel:_on_ack(peer, owner_epoch, receiver_epoch, sync_id, arrived)
	local link = self.links[peer.steam_id]
	if not link or owner_epoch ~= self.epoch or receiver_epoch ~= link.receiver_epoch or sync_id ~= link.sync_id then
		return
	end
	if not link.confirmed then
		if arrived == link.arrived then
			link.confirmed = true
			link.moved_at = self.now
		end
		return
	end
	local ahead = (arrived - link.arrived) % U32
	if ahead == 0 or ahead > (link.sent - link.arrived) % U32 then
		return
	end
	link.arrived = arrived
	link.moved_at = self.now
end

function Channel:_send_sync(link, marker)
	self.sync_seq = (self.sync_seq + 1) % U32
	link.sync_id = self.sync_seq
	link.sync_at = self.now
	self.chan:send(link.peer, self.wire.encode_sync(self.api, self.epoch, link.receiver_epoch, link.sync_id, marker))
end

function Channel:_link_for(sid, peer, receiver_epoch, served)
	local link = self.links[sid]
	if link and link.receiver_epoch == receiver_epoch then
		link.peer = peer
		return link, false
	end
	if not link and not served then
		return nil, false
	end
	if not link then
		link = {}
		self.links[sid] = link
	end
	link.peer = peer
	link.receiver_epoch = receiver_epoch
	link.sent = self.link_base
	link.arrived = self.link_base
	link.confirmed = false
	link.moved_at = self.now
	self:_send_sync(link, link.sent)
	return link, true
end

function Channel:_probe_links()
	local now = self.now
	local serves = self.serves
	for sid, link in pairs(self.links) do
		if serves[sid] and now - link.sync_at >= SYNC_INTERVAL and (not link.confirmed or (link.sent ~= link.arrived and now - link.moved_at >= SYNC_INTERVAL)) then
			self:_send_sync(link, link.sent)
		end
	end
end

function Channel:_serve(peer, crc, size, receiver_epoch)
	local path, name = self:_served_path(crc, size)
	local sid = peer.steam_id
	local link, fresh = self:_link_for(sid, peer, receiver_epoch, path ~= nil)
	if fresh and self.serves[sid] then
		self:_drop_serve(sid)
	end
	if not path then
		return
	end
	local hold = self.uploads[sid]
	if not fresh and hold and hold.crc == crc and hold.size == size and self.now < hold.until_t then
		return
	end
	if self.serves[sid] then
		self:_drop_serve(sid)
	end
	local handle = self.library:_open(path)
	if not handle then
		return
	end
	local job = {
		sid = sid,
		peer = peer,
		crc = crc,
		size = size,
		handle = handle,
		link = link,
		offset = 0,
		ack_at = self.now,
		buf = {},
		buffered = 0,
		allowance = self.wire.PART_BYTES,
	}
	self.serves[sid] = job
	self.pacer.join_serve(self.pace, sid, job)
	if self.cfg.on_event then
		self:_emit("serve", { peer_name = peer.name, name = name, size = size })
	end
end

function Channel:_send_part(sid, job, part_len)
	local buf = job.buf
	local bytes = table_concat(buf)
	for i = #buf, 1, -1 do
		buf[i] = nil
	end
	job.buffered = 0
	if job.offset + part_len == job.size and job.handle:read(1) ~= nil then
		self:_drop_serve(sid)
		return false
	end
	local link = job.link
	if not self.chan:send(job.peer, self.wire.encode_part(self.api, job.crc, job.size, job.offset, self.epoch, link.receiver_epoch, bytes)) then
		self:_drop_serve(sid)
		return false
	end
	link.sent = (link.sent + part_len) % U32
	job.offset = job.offset + part_len
	job.allowance = job.allowance - part_len
	return true
end

function Channel:_step_serve(sid, job, dt, budget)
	if self:_served_path(job.crc, job.size) == nil then
		self:_drop_serve(sid)
		return budget
	end
	local wire = self.wire
	local part_bytes = wire.PART_BYTES
	job.allowance = job.allowance + dt * self.pacer.send_rate(self.pace, sid)
	local part_len = math_min(part_bytes, job.size - job.offset)
	local want = math_min(budget, part_len - job.buffered)
	if want > 0 then
		local chunk = job.handle:read(want)
		if type(chunk) ~= "string" or #chunk == 0 then
			self:_drop_serve(sid)
			return budget
		end
		job.buf[#job.buf + 1] = chunk
		job.buffered = job.buffered + #chunk
		budget = budget - #chunk
	end
	local link = job.link
	if not link.confirmed or (link.sent - link.arrived) % U32 + part_len > wire.WINDOW_BYTES then
		if self.now - math_max(job.ack_at, link.moved_at) > ACK_TIMEOUT then
			self:_drop_serve(sid)
			return budget
		end
	elseif job.buffered == part_len and job.allowance >= part_len then
		if not self:_send_part(sid, job, part_len) then
			return budget
		end
	end
	if job.allowance > part_bytes then
		job.allowance = part_bytes
	end
	if job.offset >= job.size then
		self:_drop_serve(sid)
		self.uploads[sid] = { crc = job.crc, size = job.size, until_t = self.now + MIN_UPLOAD_HOLD }
	end
	return budget
end

function Channel:_step_serves(dt, budget)
	for sid, job in pairs(self.serves) do
		budget = self:_step_serve(sid, job, dt, budget)
	end
end

function Channel:_receive_part(peer, crc, size, offset, bytes)
	local fetch = self.fetches[key_of(crc, size)]
	local sid = peer.steam_id
	if not fetch or fetch.state == "verifying" or not fetch.asked[sid] then
		return
	end
	if offset == 0 then
		local old = fetch.peer
		if old ~= sid then
			if old ~= nil and self.busy[old] == fetch then
				self.busy[old] = nil
			end
			if self.busy[sid] == nil then
				self.busy[sid] = fetch
			end
		end
		fetch.parts = {}
		fetch.received = 0
		fetch.peer = sid
		fetch.peer_name = peer.name
	elseif not (fetch.parts and fetch.peer == sid and offset == fetch.received) then
		return
	end
	local parts = fetch.parts
	parts[#parts + 1] = bytes
	fetch.received = fetch.received + #bytes
	if fetch.state == "idle" then
		fetch.state = "waiting"
		if not self.busy[sid] then
			self.busy[sid] = fetch
		end
	end
	fetch.deadline = self.now + REQUEST_TIMEOUT
	fetch.touched = true
	if fetch.received == size then
		local whole = table_concat(parts)
		fetch.parts = nil
		self:_release(fetch)
		fetch.state = "verifying"
		self.library:receive(crc, size, fetch.ext, whole, function(sa_path)
			self:_verified(fetch, sa_path)
		end)
	end
end

function Channel:_verified(fetch, sa_path)
	if self.fetches[fetch.key] ~= fetch then
		return
	end
	fetch.parts = nil
	if sa_path then
		self.fetches[fetch.key] = nil
		self:_release(fetch)
		local callbacks = fetch.callbacks
		fetch.callbacks = {}
		if self.cfg.on_event then
			self:_emit("fetched", { peer_name = fetch.peer_name, name = fetch.name, size = fetch.size })
		end
		for i = 1, #callbacks do
			callbacks[i](sa_path)
		end
		return
	end
	fetch.verify_fails = fetch.verify_fails + 1
	if fetch.verify_fails > MAX_VERIFY_FAILS or not fetch.sources[fetch.peer] then
		self:_fail(fetch, REASON_VERIFY)
		return
	end
	fetch.state = "idle"
	fetch.next_at = self.now
end

function Channel:remote(account_id)
	if self.closed or not call_flag(self.cfg.hear) then
		return nil
	end
	return self.remotes[account_id]
end

function Channel:status(crc, size)
	if self.closed then
		return nil
	end
	local path = self.library:find(crc, size)
	if path then
		return "ready", path
	end
	if self.fetches[key_of(crc, size)] then
		return "fetching"
	end
	return "none"
end

function Channel:on_ready(crc, size, fn)
	if self.closed or type(fn) ~= "function" then
		return nil
	end
	local path = self.library:find(crc, size)
	if path then
		fn(path)
		return nil
	end
	local fetch = self.fetches[key_of(crc, size)]
	if not fetch then
		return nil
	end
	local callbacks = fetch.callbacks
	for i = 1, #callbacks do
		if callbacks[i] == fn then
			return nil
		end
	end
	callbacks[#callbacks + 1] = fn
	return nil
end

function Channel:mark_playing(sa_path, playing)
	if self.closed or type(sa_path) ~= "string" then
		return nil
	end
	self.library:mark_playing(sa_path, playing)
	if playing then
		self.library:touch(sa_path)
	end
	return nil
end

function Channel:update(dt)
	if self.closed then
		return nil
	end
	dt = dt or 0
	self.now = self.now + dt
	local pacer = self.pacer
	local pace = pacer.shared()
	self.pace = pace
	local library = self.library
	local share = pacer.frame_share(pace, self.frame_bytes)
	library:step(share)
	if next(self.serves) then
		self:_step_serves(dt, share)
	end
	if next(self.links) then
		self:_probe_links()
	end
	pacer.set_worker(pace, self, library:has_work() or next(self.serves) ~= nil)
	local heard = call_flag(self.cfg.hear)
	local cap = call_cap(self.cfg.max_fetch_bytes)
	local replay = cap > self.cap
	self.cap = cap
	if heard and not self.heard then
		replay = true
	end
	self.heard = heard
	if replay and heard then
		self:_replay_states()
	end
	if self.pending then
		self:_try_publish()
	end
	for _, fetch in pairs(self.fetches) do
		self:_schedule(fetch)
	end
	return nil
end

function Channel:_replay_states()
	local peers = self.chan:peers()
	for i = 1, #peers do
		local peer = peers[i]
		self:_on_state(peer, self.chan:get_state(peer))
	end
end

function Channel:shutdown()
	if self.closed then
		return nil
	end
	self.closed = true
	self.chan:set_state(nil)
	self.chan:on_state(nil)
	self.chan:on_message(nil)
	self.chan:on_peer(nil)
	for sid in pairs(self.serves) do
		self:_drop_serve(sid)
	end
	self.pacer.set_worker(self.pace, self, false)
	self.library:close()
	self.links = {}
	self.streams = {}
	self.fetches = {}
	self.busy = {}
	self.remotes = {}
	self.remote_keys = {}
	return nil
end

return Channel
