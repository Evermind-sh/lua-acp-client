-- Ignores SIGTERM, says "ready" and sleeps until killed: a hung child that only SIGKILL stops.
local ffi = require("ffi")
ffi.cdef([[
	void (*signal(int sig, void (*handler)(int)))(int);
	int poll(void *fds, unsigned long nfds, int timeout);
]])
ffi.C.signal(15, ffi.cast("void (*)(int)", 1))
io.stdout:write("ready\n")
io.stdout:flush()
while true do
	ffi.C.poll(nil, 0, 1000)
end
