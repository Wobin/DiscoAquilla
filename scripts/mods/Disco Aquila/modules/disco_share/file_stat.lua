local DIRECTORY_ATTRIBUTE = 16
local GET_FILE_EX_INFO_STANDARD = 0
local CP_UTF8 = 65001
local WIDE_START = 1024
local READ_START = 65536
local GENERIC_READ = 0x80000000
local FILE_SHARE_ALL = 7
local OPEN_EXISTING = 3
local FILE_ATTRIBUTE_NORMAL = 0x80
local INVALID_HANDLE_VALUE = -1

local pcall = pcall
local rawget = rawget
local tonumber = tonumber
local setmetatable = setmetatable
local string_format = string.format
local table_sort = table.sort

local function attributes_are_directory(attributes)
	return attributes % (DIRECTORY_ATTRIBUTE * 2) >= DIRECTORY_ATTRIBUTE
end

local function get_ffi()
	local Mods = rawget(_G, "Mods")
	return Mods and Mods.lua and Mods.lua.ffi
end

local function declare(ffi)
	pcall(ffi.cdef, "int CreateDirectoryA(const char* name, void* security);")
	pcall(ffi.cdef, [[
		typedef struct {
			uint32_t attributes;
			uint32_t created[2];
			uint32_t accessed[2];
			uint32_t written[2];
			uint32_t size_high;
			uint32_t size_low;
			uint32_t reserved0;
			uint32_t reserved1;
			char name[260];
			char alternate[14];
		} DISCO_SHARE_FIND_DATA;
		void *FindFirstFileA(const char *pattern, void *data);
		int FindNextFileA(void *handle, void *data);
		int FindClose(void *handle);
	]])
	pcall(ffi.cdef, [[
		int DISCO_SHARE_MultiByteToWideChar(unsigned int code_page, unsigned int flags, const char *text, int length, void *wide, int wide_length) __asm__("MultiByteToWideChar");
		int DISCO_SHARE_GetFileAttributesExW(const void *name, int level, void *info) __asm__("GetFileAttributesExW");
	]])
	pcall(ffi.cdef, [[void *DISCO_SHARE_CreateFileW(const void *name, uint32_t access, uint32_t share, void *security, uint32_t disposition, uint32_t flags, void *template_file) __asm__("CreateFileW");]])
	pcall(ffi.cdef, [[int DISCO_SHARE_ReadFile(void *file, void *buffer, uint32_t to_read, void *got, void *overlapped) __asm__("ReadFile");]])
	pcall(ffi.cdef, [[int DISCO_SHARE_CloseHandle(void *handle) __asm__("CloseHandle");]])
end

local function build_wide(ffi)
	local C = ffi.C
	local convert = C.DISCO_SHARE_MultiByteToWideChar
	local wide = {
		capacity = WIDE_START,
		buffer = ffi.new("uint16_t[?]", WIDE_START),
	}
	wide.pointer = ffi.cast("void *", wide.buffer)

	function wide.of(text)
		local needed = convert(CP_UTF8, 0, text, -1, nil, 0)
		if needed <= 0 then
			return nil
		end
		if needed > wide.capacity then
			wide.buffer = ffi.new("uint16_t[?]", needed)
			wide.pointer = ffi.cast("void *", wide.buffer)
			wide.capacity = needed
		end
		if convert(CP_UTF8, 0, text, -1, wide.pointer, wide.capacity) <= 0 then
			return nil
		end
		return wide.pointer
	end

	return wide
end

local function build_stat(ffi, wide)
	local get_attributes = ffi.C.DISCO_SHARE_GetFileAttributesExW
	local info = ffi.new("uint32_t[9]")
	local info_pointer = ffi.cast("void *", info)

	return function(path)
		local name = wide.of(path)
		if not name then
			return nil
		end

		if get_attributes(name, GET_FILE_EX_INFO_STANDARD, info_pointer) == 0 then
			return nil
		end

		if attributes_are_directory(tonumber(info[0])) then
			return nil
		end

		local size = tonumber(info[7]) * 4294967296 + tonumber(info[8])

		return size, string_format("%08x%08x", tonumber(info[6]), tonumber(info[5]))
	end
end

local function build_open_read(ffi, wide)
	local C = ffi.C
	local create_file = C.DISCO_SHARE_CreateFileW
	local read_file = C.DISCO_SHARE_ReadFile
	local close_handle = C.DISCO_SHARE_CloseHandle
	local ffi_string = ffi.string
	local ffi_cast = ffi.cast
	local ffi_gc = ffi.gc
	local read_buffer = {
		capacity = READ_START,
		buffer = ffi.new("uint8_t[?]", READ_START),
	}
	read_buffer.pointer = ffi.cast("void *", read_buffer.buffer)
	local got = ffi.new("uint32_t[1]")
	local got_pointer = ffi.cast("void *", got)

	local function finalize(file)
		pcall(close_handle, file)
	end

	local Handle = {}
	Handle.__index = Handle

	function Handle:read(n)
		local file = self.file
		if not file or not n or n <= 0 then
			return nil
		end
		if n > read_buffer.capacity then
			read_buffer.buffer = ffi.new("uint8_t[?]", n)
			read_buffer.pointer = ffi.cast("void *", read_buffer.buffer)
			read_buffer.capacity = n
		end
		got[0] = 0
		local called, result = pcall(read_file, file, read_buffer.pointer, n, got_pointer, nil)
		if not called or result == 0 then
			return nil
		end
		local count = got[0]
		if count <= 0 then
			return nil
		end
		return ffi_string(read_buffer.buffer, count)
	end

	function Handle:close()
		local file = self.file
		if not file then
			return nil
		end
		self.file = nil
		ffi_gc(file, nil)
		local called, result = pcall(close_handle, file)
		return called and result ~= 0
	end

	return function(path)
		local name = wide.of(path)
		if not name then
			return nil
		end
		local file = create_file(name, GENERIC_READ, FILE_SHARE_ALL, nil, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nil)
		if file == nil or ffi_cast("intptr_t", file) == INVALID_HANDLE_VALUE then
			return nil
		end
		return setmetatable({ file = ffi_gc(file, finalize) }, Handle)
	end
end

local function build_list_dir(ffi)
	local C = ffi.C

	return function(dir)
		local data = ffi.new("DISCO_SHARE_FIND_DATA")
		local pointer = ffi.cast("void *", data)
		local handle = C.FindFirstFileA(dir .. "*", pointer)

		if tonumber(ffi.cast("intptr_t", handle)) == -1 then
			return nil
		end

		local names = {}

		repeat
			local name = ffi.string(data.name)

			if name ~= "." and name ~= ".." and not attributes_are_directory(tonumber(data.attributes)) then
				names[#names + 1] = name
			end
		until C.FindNextFileA(handle, pointer) == 0

		C.FindClose(handle)
		table_sort(names)

		return names
	end
end

local function build_mkdir(ffi)
	local create = ffi.C.CreateDirectoryA

	return function(dir)
		local path = ""

		for part in dir:gsub("\\", "/"):gmatch("[^/]+") do
			path = path .. part .. "/"

			if part ~= ".." and part ~= "." and not part:find(":", 1, true) then
				pcall(create, path, nil)
			end
		end
	end
end

local function contained(fn)
	return function(...)
		local called, a, b = pcall(fn, ...)
		if not called then
			return nil
		end
		return a, b
	end
end

local function build()
	local ffi = get_ffi()

	if not ffi then
		return {}
	end

	declare(ffi)

	local api = {}
	local ok_wide, wide = pcall(build_wide, ffi)
	if ok_wide then
		local ok, stat = pcall(build_stat, ffi, wide)
		api.stat = ok and contained(stat) or nil
		local ok_open, open_read = pcall(build_open_read, ffi, wide)
		api.open_read = ok_open and contained(open_read) or nil
	end
	local ok_list, list_dir = pcall(build_list_dir, ffi)
	api.list_dir = ok_list and contained(list_dir) or nil
	local ok_mk, mkdir = pcall(build_mkdir, ffi)
	api.mkdir = ok_mk and mkdir or nil

	return api
end

local built, api = pcall(build)
api = built and api or {}

return { stat = api.stat, list_dir = api.list_dir, mkdir = api.mkdir, open_read = api.open_read }
