-- Real Inflate/Deflate for headless mode (the stubs in _SimpleGraphic.def.lua return "").
-- Uses LuaJIT FFI on the zlib1.dll that ships in PoB's runtime/ folder.
local ffi = require("ffi")
ffi.cdef [[
int compress2(uint8_t *dest, unsigned long *destLen, const uint8_t *source, unsigned long sourceLen, int level);
unsigned long compressBound(unsigned long sourceLen);
int uncompress(uint8_t *dest, unsigned long *destLen, const uint8_t *source, unsigned long sourceLen);
]]
local z = ffi.load("zlib1")

function Deflate(data)
	local n = ffi.new("unsigned long[1]", z.compressBound(#data))
	local buf = ffi.new("uint8_t[?]", n[0])
	local rc = z.compress2(buf, n, data, #data, 9)
	if rc ~= 0 then return nil, "compress2 error " .. rc end
	return ffi.string(buf, n[0])
end

function Inflate(data)
	local size = math.max(#data * 8, 65536)
	for _ = 1, 8 do
		local n = ffi.new("unsigned long[1]", size)
		local buf = ffi.new("uint8_t[?]", size)
		local rc = z.uncompress(buf, n, data, #data)
		if rc == 0 then return ffi.string(buf, n[0]) end
		if rc ~= -5 then return nil, "uncompress error " .. rc end -- -5 = Z_BUF_ERROR, grow and retry
		size = size * 4
	end
	return nil, "inflated data too large"
end
