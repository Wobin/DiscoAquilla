local tonumber = tonumber
local tostring = tostring
local type = type
local pcall = pcall
local pairs = pairs
local setmetatable = setmetatable
local string_format = string.format
local string_match = string.match
local string_gmatch = string.gmatch
local string_gsub = string.gsub
local string_find = string.find
local table_sort = table.sort
local table_concat = table.concat
local table_insert = table.insert
local table_remove = table.remove
local math_min = math.min
local math_floor = math.floor

local Library = {}
Library.__index = Library

local DEFAULT_BUDGET = 64 * 1024 * 1024
local DEFAULT_FRAME_BYTES = 12288
local SAVE_RETRY = 5
local PROBE_NAME = "probe.tmp"
local INDEX_NAME = "index.txt"
local INDEX_PART = INDEX_NAME .. ".part"
local INDEX_VERSION = 1

local function split_tabs(line)
	local fields = {}
	local n = 0
	local start = 1
	while true do
		local at = line:find("\t", start, true)
		n = n + 1
		if not at then
			fields[n] = line:sub(start)
			break
		end
		fields[n] = line:sub(start, at - 1)
		start = at + 1
	end
	return fields
end

local function parse_number(text)
	local n = tonumber(text)
	if not n or n ~= n or n < 0 or n ~= math_floor(n) or n > 9007199254740991 then
		return nil
	end
	return n
end

local function valid_file_name(name)
	return string_match(name, "^%x%x%x%x%x%x%x%x%.%w+$") ~= nil
end

local function file_of(sa_path)
	return string_match(sa_path, "[^/\\]*$")
end

local function succeeded(result)
	return result ~= nil and result ~= false
end

function Library.new(deps)
	local self = setmetatable({}, Library)
	self.io = deps.io
	self.os = deps.os
	self.stat = deps.stat
	self.list_dir = deps.list_dir
	self.mkdir = deps.mkdir
	self.open_read = deps.open_read
	self.crc32 = deps.crc32
	self.now = deps.now or deps.os.time
	self.budget_bytes = deps.budget_bytes or DEFAULT_BUDGET
	self.frame_bytes = deps.frame_bytes or DEFAULT_FRAME_BYTES
	self.max_hash_bytes = deps.max_hash_bytes
	self.mod_dir = deps.mod_dir
	self.io_prefix = deps.io_prefix or "../"
	self.received_dir = deps.mod_dir .. "received/"
	self.io_dir = self.io_prefix .. self.received_dir
	self.index_path = self.io_dir .. INDEX_NAME
	self.index_part = self.io_dir .. INDEX_PART
	self.writable = true
	self.locals = {}
	self.received = {}
	self.playing = {}
	self.jobs = {}
	self.hash_jobs = {}
	self.dirty = false
	self.save_after = nil
	return self
end

function Library:shareable(path)
	return self.open_read ~= nil or not string_find(path, "[\128-\255]")
end

function Library:_open(path)
	local open_read = self.open_read
	if open_read then
		return open_read(self.io_prefix .. path)
	end
	return self.io.open(self.io_prefix .. path, "rb")
end

function Library:_parse_index(text)
	local lines = {}
	for raw in string_gmatch(text, "[^\n]+") do
		local line = string_gsub(raw, "\r$", "")
		if line ~= "" then
			lines[#lines + 1] = line
		end
	end
	local header = split_tabs(lines[1] or "")
	local version = header[1] == "V" and #header == 2 and parse_number(header[2]) or nil
	if version and version > INDEX_VERSION then
		return "foreign"
	end
	local entries = 0
	for i = 1, #lines do
		if string_match(lines[i], "^[LR]\t") then
			entries = entries + 1
		end
	end
	local trailer = split_tabs(lines[#lines] or "")
	local trusted = version == INDEX_VERSION and #trailer == 2 and trailer[1] == "E" and parse_number(trailer[2]) == entries
	for i = 1, #lines do
		local f = split_tabs(lines[i])
		if f[1] == "L" and #f == 5 and trusted then
			local size, crc = parse_number(f[3]), parse_number(f[5])
			if f[2] ~= "" and f[4] ~= "" and size and crc then
				self.locals[f[2]] = { size = size, mtime = f[4], crc = crc }
			end
		elseif f[1] == "R" and #f == 5 then
			local size, crc, last_used = parse_number(f[3]), parse_number(f[4]), parse_number(f[5])
			if valid_file_name(f[2]) and size and crc and last_used then
				self.received[f[2]] = { size = size, crc = crc, last_used = last_used }
			end
		end
	end
	return trusted and "trusted" or "untrusted"
end

function Library:_read_index()
	local from_part = false
	local f = self.io.open(self.index_path, "rb")
	if not f then
		f = self.io.open(self.index_part, "rb")
		from_part = f ~= nil
	end
	if not f then
		return "none", false
	end
	local text = f:read("*a")
	f:close()
	if type(text) ~= "string" then
		return "untrusted", from_part
	end
	return self:_parse_index(text), from_part
end

function Library:_remove(io_path)
	local remove = self.os.remove
	if remove then
		remove(io_path)
	end
end

function Library:_probe()
	local path = self.io_dir .. PROBE_NAME
	local f = self.io.open(path, "wb")
	if not f then
		return false
	end
	local ok = f:write("probe")
	f:close()
	self:_remove(path)
	return ok ~= nil
end

function Library:load()
	self.locals = {}
	self.received = {}
	local trust, from_part = self:_read_index()
	local foreign = trust == "foreign"
	local sweep = trust == "trusted" or trust == "none"

	if self.mkdir then
		self.mkdir(self.io_dir)
	end

	self.writable = self:_probe()

	if self.stat then
		for file, entry in pairs(self.received) do
			local size = self.stat(self.io_dir .. file)
			if not size or size ~= entry.size then
				if size and self.writable and sweep then
					self:_remove(self.io_dir .. file)
				end
				self.received[file] = nil
			end
		end
	end

	if self.stat then
		for path in pairs(self.locals) do
			if not self.stat(self.io_prefix .. path) then
				self.locals[path] = nil
			end
		end
	end

	if self.writable and self.list_dir and sweep then
		local listed, names = pcall(self.list_dir, self.io_dir)
		if listed and names then
			for i = 1, #names do
				local name = names[i]
				if name ~= INDEX_NAME and not (from_part and name == INDEX_PART) and not self.received[name] then
					self:_remove(self.io_dir .. name)
				end
			end
		end
	end

	self:_evict()
	if foreign then
		self.dirty = false
		return
	end
	self:save()
end

function Library:_save_failed()
	self.dirty = true
	self.save_after = self.now() + SAVE_RETRY
	return false
end

function Library:_write_index(path, text)
	local f = self.io.open(path, "wb")
	if not f then
		return false
	end
	local wrote = f:write(text)
	local closed = f:close()
	return succeeded(wrote) and succeeded(closed)
end

function Library:save()
	if not self.writable then
		return false
	end
	local lines = { "V\t" .. INDEX_VERSION }
	local paths = {}
	for path in pairs(self.locals) do
		paths[#paths + 1] = path
	end
	table_sort(paths)
	for i = 1, #paths do
		local e = self.locals[paths[i]]
		lines[#lines + 1] = string_format("L\t%s\t%d\t%s\t%d", paths[i], e.size, e.mtime, e.crc)
	end
	local files = {}
	for file in pairs(self.received) do
		files[#files + 1] = file
	end
	table_sort(files)
	for i = 1, #files do
		local e = self.received[files[i]]
		lines[#lines + 1] = string_format("R\t%s\t%d\t%d\t%d", files[i], e.size, e.crc, e.last_used)
	end
	lines[#lines + 1] = "E\t" .. (#paths + #files)
	local text = table_concat(lines, "\n") .. "\n"
	local rename = self.os.rename
	if rename then
		if not self:_write_index(self.index_part, text) then
			self:_remove(self.index_part)
			return self:_save_failed()
		end
		self:_remove(self.index_path)
		if not rename(self.index_part, self.index_path) then
			return self:_save_failed()
		end
	elseif not self:_write_index(self.index_path, text) then
		return self:_save_failed()
	end
	self.dirty = false
	self.save_after = nil
	return true
end

function Library:_evict(except)
	local total = 0
	local files = {}
	for file, e in pairs(self.received) do
		total = total + e.size
		if not self.playing[file] and file ~= except then
			files[#files + 1] = file
		end
	end
	if total <= self.budget_bytes then
		return
	end
	local received = self.received
	table_sort(files, function(a, b)
		if received[a].last_used ~= received[b].last_used then
			return received[a].last_used < received[b].last_used
		end
		return a < b
	end)
	for i = 1, #files do
		if total <= self.budget_bytes then
			break
		end
		local file = files[i]
		total = total - received[file].size
		self:_remove(self.io_dir .. file)
		received[file] = nil
		self.dirty = true
	end
end

function Library:_drop_job(job)
	if job.handle then
		job.handle:close()
		job.handle = nil
	end
	if job.kind == "hash" and self.hash_jobs[job.path] == job then
		self.hash_jobs[job.path] = nil
	end
	for i = 1, #self.jobs do
		if self.jobs[i] == job then
			table_remove(self.jobs, i)
			return
		end
	end
end

function Library:_front()
	local jobs = self.jobs
	local at = 1
	while jobs[at] and jobs[at].kind == "receive" do
		at = at + 1
	end
	return at
end

function Library:hashing(path)
	return self.hash_jobs[path] ~= nil
end

function Library:prioritize(path)
	local job = self.hash_jobs[path]
	if not job then
		return
	end
	local jobs = self.jobs
	for i = 1, #jobs do
		if jobs[i] == job then
			table_remove(jobs, i)
			break
		end
	end
	table_insert(jobs, self:_front(), job)
end

function Library:queue_local(tracks)
	if not self.stat then
		return
	end
	for i = 1, #tracks do
		local path = tracks[i].path
		local size, mtime
		if path and self:shareable(path) then
			size, mtime = self.stat(self.io_prefix .. path)
			if not size and self.locals[path] then
				self.locals[path] = nil
				self.dirty = true
			end
		end
		if size and self.max_hash_bytes and size > self.max_hash_bytes then
			size = nil
		end
		if size then
			local entry = self.locals[path]
			if not (entry and entry.size == size and entry.mtime == mtime) then
				if entry then
					self.locals[path] = nil
					self.dirty = true
				end
				for j = #self.jobs, 1, -1 do
					local job = self.jobs[j]
					if job.kind == "hash" and job.path == path then
						self:_drop_job(job)
					end
				end
				local job = {
					kind = "hash",
					path = path,
					size = size,
					mtime = mtime,
					read = 0,
					crc = self.crc32.new(),
				}
				self.jobs[#self.jobs + 1] = job
				self.hash_jobs[path] = job
			end
		end
	end
end

function Library:_finish_hash(job)
	if job.handle then
		job.handle:close()
		job.handle = nil
	end
	self.locals[job.path] = { size = job.size, mtime = job.mtime, crc = self.crc32.finish(job.crc) }
	self.dirty = true
end

function Library:_fail_receive(job)
	if job.out then
		job.out:close()
		job.out = nil
		self:_remove(job.target)
	end
	job.on_done(nil)
end

function Library:_begin_write(job)
	if self.crc32.finish(job.crc) ~= job.expected_crc then
		job.on_done(nil)
		return false
	end
	job.file = string_format("%08x", job.expected_crc) .. "." .. job.ext
	job.final_path = self.io_dir .. job.file
	job.target = self.os.rename and (job.final_path .. ".part") or job.final_path
	job.out = self.io.open(job.target, "wb")
	if not job.out then
		job.on_done(nil)
		return false
	end
	job.written = 0
	job.phase = "write"
	return true
end

function Library:_finish_write(job)
	local closed = job.out:close()
	job.out = nil
	if not succeeded(closed) then
		self:_remove(job.target)
		job.on_done(nil)
		return
	end
	local rename = self.os.rename
	if rename then
		self:_remove(job.final_path)
		if not rename(job.target, job.final_path) then
			self:_remove(job.target)
			job.on_done(nil)
			return
		end
	end
	self.received[job.file] = { size = job.size, crc = job.expected_crc, last_used = self.now() }
	self.dirty = true
	self:_evict(job.file)
	self:save()
	job.on_done(self.received_dir .. job.file)
end

function Library:has_work()
	return #self.jobs > 0
end

function Library:step(budget)
	budget = budget or self.frame_bytes
	while budget > 0 and #self.jobs > 0 do
		local job = self.jobs[1]
		if job.kind == "hash" then
			if not job.handle then
				job.handle = self:_open(job.path)
				if not job.handle then
					self:_drop_job(job)
				end
			end
			if job.handle then
				local want = math_min(budget, job.size - job.read)
				if want > 0 then
					local chunk = job.handle:read(want)
					if not chunk or #chunk == 0 then
						self:_drop_job(job)
					else
						job.crc = self.crc32.update(job.crc, chunk, 1, #chunk)
						job.read = job.read + #chunk
						budget = budget - #chunk
					end
				end
				if job.handle and job.read >= job.size then
					self:_drop_job(job)
					self:_finish_hash(job)
				end
			end
		else
			if job.phase ~= "write" then
				local want = math_min(budget, job.size - job.read)
				if want > 0 then
					job.crc = self.crc32.update(job.crc, job.bytes, job.read + 1, job.read + want)
					job.read = job.read + want
					budget = budget - want
				end
				if job.read >= job.size and not self:_begin_write(job) then
					table_remove(self.jobs, 1)
				end
			else
				local want = math_min(budget, job.size - job.written)
				if want > 0 then
					if not succeeded(job.out:write(job.bytes:sub(job.written + 1, job.written + want))) then
						table_remove(self.jobs, 1)
						self:_fail_receive(job)
						want = 0
						job = nil
					else
						job.written = job.written + want
						budget = budget - want
					end
				end
				if job and job.written >= job.size then
					table_remove(self.jobs, 1)
					self:_finish_write(job)
				end
			end
		end
	end
	if #self.jobs == 0 and self.dirty and (self.save_after == nil or self.now() >= self.save_after) then
		self:save()
	end
	return #self.jobs > 0
end

function Library:local_crc(path)
	local e = self.locals[path]
	if e then
		return e.crc, e.size
	end
	return nil
end

function Library:find(crc, size)
	for path, e in pairs(self.locals) do
		if e.crc == crc and e.size == size then
			if not self.stat then
				return path
			end
			local live_size, live_mtime = self.stat(self.io_prefix .. path)
			if live_size == e.size and live_mtime == e.mtime then
				return path
			end
			self.locals[path] = nil
			self.dirty = true
		end
	end
	for file, e in pairs(self.received) do
		if e.crc == crc and e.size == size then
			return self.received_dir .. file
		end
	end
	return nil
end

function Library:receive(crc, size, ext, bytes, on_done)
	if not self.writable or type(bytes) ~= "string" or #bytes ~= size or type(ext) ~= "string" or not string_match(ext, "^%w+$") then
		on_done(nil)
		return
	end
	local file = string_format("%08x", crc) .. "." .. ext
	local existing = self.received[file]
	if existing and existing.crc == crc and existing.size == size then
		existing.last_used = self.now()
		self.dirty = true
		on_done(self.received_dir .. file)
		return
	end
	table_insert(self.jobs, self:_front(), {
		kind = "receive",
		expected_crc = crc,
		size = size,
		ext = ext,
		bytes = bytes,
		on_done = on_done,
		read = 0,
		crc = self.crc32.new(),
	})
end

function Library:close()
	local jobs = self.jobs
	self.jobs = {}
	self.hash_jobs = {}
	for i = 1, #jobs do
		local job = jobs[i]
		if job.handle then
			job.handle:close()
			job.handle = nil
		end
		if job.out then
			job.out:close()
			job.out = nil
			self:_remove(job.target)
		end
	end
	if self.dirty then
		self:save()
	end
end

function Library:mark_playing(sa_path, playing)
	local file = file_of(sa_path)
	self.playing[file] = playing and true or nil
end

function Library:touch(sa_path)
	local e = self.received[file_of(sa_path)]
	if e then
		e.last_used = self.now()
		self.dirty = true
	end
end

return Library
