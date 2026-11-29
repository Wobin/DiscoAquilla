local string_byte = string.byte

local Wire = {}

Wire.VERSION = 2
Wire.REQUEST = 1
Wire.PART = 3
Wire.ACK = 4
Wire.SYNC = 5
Wire.PART_HEADER = 21
Wire.PART_BYTES = 64 * 1024
Wire.WINDOW_BYTES = 4 * Wire.PART_BYTES
Wire.MAX_TRACK_BYTES = 8 * 1024 * 1024 - 64
Wire.MAX_NAME_BYTES = 255

function Wire.encode_announce(api, a)
	local name = a.name
	if #name > Wire.MAX_NAME_BYTES then
		local cut = Wire.MAX_NAME_BYTES
		while cut > 0 do
			local next_byte = string_byte(name, cut + 1)
			if next_byte < 128 or next_byte > 191 then
				break
			end
			cut = cut - 1
		end
		name = name:sub(1, cut)
	end
	return api.writer()
		:u8(Wire.VERSION)
		:u16(a.seq)
		:u8(a.silent)
		:string(name)
		:string(a.ext)
		:u32(a.size)
		:u32(a.crc)
		:string(a.extra_bytes or "")
		:finish()
end

function Wire.decode_announce(api, data, ext_set)
	if type(data) ~= "string" then
		return nil
	end
	local r = api.reader(data)
	local version = r:u8()
	local seq = r:u16()
	local silent = r:u8()
	local name = r:string()
	local ext = r:string()
	local size = r:u32()
	local crc = r:u32()
	local extra_bytes = r:string()
	if not r:ok() or version ~= Wire.VERSION then
		return nil
	end
	if not (ext_set and ext_set[ext]) then
		return nil
	end
	if size > Wire.MAX_TRACK_BYTES or #name > Wire.MAX_NAME_BYTES then
		return nil
	end
	return {
		seq = seq,
		silent = silent,
		name = name,
		ext = ext,
		size = size,
		crc = crc,
		extra_bytes = extra_bytes,
	}
end

function Wire.encode_request(api, crc, size, receiver_epoch)
	return api.writer():u8(Wire.REQUEST):u32(crc):u32(size):u32(receiver_epoch):finish()
end

function Wire.encode_part(api, crc, size, offset, owner_epoch, receiver_epoch, bytes)
	return api.writer():u8(Wire.PART):u32(crc):u32(size):u32(offset):u32(owner_epoch):u32(receiver_epoch):bytes(bytes):finish()
end

function Wire.encode_ack(api, owner_epoch, receiver_epoch, sync_id, arrived)
	return api.writer():u8(Wire.ACK):u32(owner_epoch):u32(receiver_epoch):u32(sync_id):u32(arrived):finish()
end

function Wire.encode_sync(api, owner_epoch, receiver_epoch, sync_id, marker)
	return api.writer():u8(Wire.SYNC):u32(owner_epoch):u32(receiver_epoch):u32(sync_id):u32(marker):finish()
end

function Wire.decode_message(api, data)
	if type(data) ~= "string" then
		return nil
	end
	local r = api.reader(data)
	local kind = r:u8()
	local a = r:u32()
	local b = r:u32()
	local c = r:u32()
	if not r:ok() then
		return nil
	end
	if kind == Wire.REQUEST then
		if r:remaining() ~= 0 or b > Wire.MAX_TRACK_BYTES then
			return nil
		end
		return kind, a, b, c
	end
	if kind == Wire.PART then
		local owner_epoch = r:u32()
		local receiver_epoch = r:u32()
		if not r:ok() or b > Wire.MAX_TRACK_BYTES then
			return nil
		end
		local n = r:remaining()
		if n == 0 or n > Wire.PART_BYTES or c + n > b then
			return nil
		end
		return kind, a, b, c, owner_epoch, receiver_epoch, r:bytes(n)
	end
	if kind == Wire.ACK or kind == Wire.SYNC then
		local d = r:u32()
		if not r:ok() or r:remaining() ~= 0 then
			return nil
		end
		return kind, a, b, c, d
	end
	return nil
end

return Wire
