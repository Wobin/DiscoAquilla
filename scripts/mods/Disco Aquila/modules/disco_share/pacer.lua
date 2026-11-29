local next = next
local math_floor = math.floor
local math_max = math.max
local pairs = pairs
local rawget = rawget
local rawset = rawset
local setmetatable = setmetatable
local type = type

local Pacer = {}

Pacer.KEY = "__disco_share_pacer_1"
Pacer.TOTAL_SEND_RATE = 512 * 1024
Pacer.MIN_FRAME_BYTES = 4096

local KEY = Pacer.KEY
local WEAK_KEYS = { __mode = "k" }

local function count(set)
	local n = 0
	for _ in pairs(set) do
		n = n + 1
	end
	return n
end

function Pacer.shared()
	local state = rawget(_G, KEY)
	if type(state) == "table" and type(state.serves) == "table" and type(state.workers) == "table" then
		return state
	end
	state = {
		serves = {},
		workers = setmetatable({}, WEAK_KEYS),
	}
	rawset(_G, KEY, state)
	return state
end

function Pacer.join_serve(state, sid, job)
	local set = state.serves[sid]
	if not set then
		set = setmetatable({}, WEAK_KEYS)
		state.serves[sid] = set
	end
	set[job] = true
end

function Pacer.leave_serve(state, sid, job)
	local set = state.serves[sid]
	if not set then
		return
	end
	set[job] = nil
	if next(set) == nil then
		state.serves[sid] = nil
	end
end

function Pacer.send_rate(state, sid)
	local set = state.serves[sid]
	local jobs = set and count(set) or 0
	return Pacer.TOTAL_SEND_RATE / math_max(1, jobs)
end

function Pacer.set_worker(state, owner, working)
	state.workers[owner] = working and true or nil
end

function Pacer.frame_share(state, frame_bytes)
	local workers = count(state.workers)
	return math_max(Pacer.MIN_FRAME_BYTES, math_floor(frame_bytes / math_max(1, workers)))
end

return Pacer
