local bit = rawget(_G, "bit") or require("bit")

local bxor = bit.bxor
local band = bit.band
local rshift = bit.rshift
local bnot = bit.bnot
local string_byte = string.byte

local POLY = 0xEDB88320

local TABLE = {}
for n = 0, 255 do
	local c = n
	for _ = 1, 8 do
		if band(c, 1) ~= 0 then
			c = bxor(rshift(c, 1), POLY)
		else
			c = rshift(c, 1)
		end
	end
	TABLE[n] = c
end

local Crc32 = {}

function Crc32.new()
	return -1
end

function Crc32.update(crc, s, i, j)
	i = i or 1
	j = j or #s
	for k = i, j do
		crc = bxor(TABLE[band(bxor(crc, string_byte(s, k)), 0xFF)], rshift(crc, 8))
	end
	return crc
end

function Crc32.finish(crc)
	return bnot(crc) % 4294967296
end

function Crc32.of(s)
	return Crc32.finish(Crc32.update(Crc32.new(), s, 1, #s))
end

return Crc32
