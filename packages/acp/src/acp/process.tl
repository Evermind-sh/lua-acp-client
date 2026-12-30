-- Child processes with non-blocking pipes, through LuaJIT's FFI: nothing to compile. Starts a command with its stdin,
-- stdout and (optionally) stderr on pipes, writes to it without ever blocking the host (output that doesn't fit the
-- pipe waits in a queue), reads what it has written, and stops it with its whole process group.
--
-- Runs on macOS and Linux. Each process is started in a process group of its own, so stopping it also stops what it
-- started (`npx` starts node, which starts the agent). Every pipe end is close-on-exec, so one child never holds
-- another's pipes open.
local found_ffi, ffi = pcall(require, "ffi")
assert(
	found_ffi and rawget(_G as {string: any}, "jit") ~= nil,
	"acp needs LuaJIT (its FFI library starts and talks to the agent; LÖVE's LuaJIT works too); this is " .. _VERSION
)
assert(ffi.os == "OSX" or ffi.os == "Linux", "acp runs on macOS and Linux only; this is " .. ffi.os)

local bit = require("bit")

local type CData = ffi.CData

-- The constants that differ between the systems, by `ffi.os`. The rest are the same on both.
local record Platform
	O_NONBLOCK: integer
	EAGAIN: integer
	CLOCK_MONOTONIC: integer
	nfds_t: string
end

-- How a process ended: `code` when it exited, `signal` when a signal killed it.
local record Exit
	code: integer
	signal: integer
end

-- What to do with the child's stderr: share the host's, give it to the host through `Process:poll`, or drop it.
local enum StderrMode
	"inherit"
	"pipe"
	"null"
end

-- How to start a process.
local record SpawnOptions
	-- The program and its arguments. The program is looked up on PATH unless it holds a slash.
	command: {string}
	-- The working directory; the host's when absent.
	cwd: string
	-- Variables to set (a string) or remove (false) on top of the host's environment.
	env: {string: string | boolean}
	-- "inherit" (the default), "pipe" or "null".
	stderr: StderrMode
end

-- What `process.run` got from a command it ran to the end: its exit code (or the signal that killed it) and all it
-- wrote.
local record Ran
	code: integer
	signal: integer
	stdout: string
	stderr: string
end

-- What `Process:poll` read. A field is nil when nothing came on that pipe.
local record Output
	stdout: string
	stderr: string
end

-- A running (or ended) child process.
local record Process
	-- The child's process id, which is also its process group's id.
	pid: integer
	-- True once the child has closed its stdout (usually because it exited).
	stdout_closed: boolean
	-- How it ended, once it has been reaped by `status`, `wait` or `stop`.
	exit: Exit

	stdin_fd: integer
	stdout_fd: integer
	stderr_fd: integer
	queue: {string}
	offset: integer
	queued: integer
	buffer: CData

	pending: function(self): integer
	flush: function(self): boolean, string
	write: function(self, data: string): boolean, string
	close_stdin: function(self)
	drain: function(self, fd: integer): string, boolean
	poll: function(self, timeout_ms: number): Output
	status: function(self): Exit
	wait: function(self, timeout_ms: number): Exit
	stop: function(self, grace_ms?: number): Exit
end

local record process
	type Exit = Exit
	type Output = Output
	type Process = Process
	type Ran = Ran
	type SpawnOptions = SpawnOptions
	type StderrMode = StderrMode

	-- The C functions, in a table specs can patch to make a call fail: `process.sys.pipe = function() ... end`.
	sys: {string: function(...: any): any}
end

local PLATFORMS: {string: Platform} = {
	OSX = { O_NONBLOCK = 0x4, EAGAIN = 35, CLOCK_MONOTONIC = 6, nfds_t = "unsigned int" },
	Linux = { O_NONBLOCK = 0x800, EAGAIN = 11, CLOCK_MONOTONIC = 1, nfds_t = "unsigned long" },
}

-- The constants for one system, for specs: `process.platform("Linux")`.
function process.platform(system: string): Platform
	return assert(PLATFORMS[system], "unsupported system " .. system)
end

local P = process.platform(ffi.os)

local F_GETFD, F_SETFD, F_GETFL, F_SETFL, FD_CLOEXEC = 1, 2, 3, 4, 1
local POLLIN, POLLOUT = 0x1, 0x4
local EINTR, EPIPE, ECHILD = 4, 32, 10
local SIGKILL, SIGPIPE, SIGTERM = 9, 13, 15
local WNOHANG = 1
local O_RDWR = 2
local X_OK = 1
local POSIX_SPAWN_SETPGROUP, POSIX_SPAWN_SETSIGDEF, POSIX_SPAWN_SETSIGMASK = 0x2, 0x4, 0x8
local READ_SIZE = 65536

-- posix_spawn_file_actions_t and posix_spawnattr_t are a pointer on macOS and a struct on Linux (80 and 336 bytes in
-- glibc), and sigset_t is 4 bytes on macOS and 128 in glibc: each gets a buffer larger than any of them.
local OPAQUE_BYTES = 1024

ffi.cdef(([[
	typedef %s acp_nfds_t;
	struct acp_pollfd { int fd; short events; short revents; };
	struct acp_timespec { long tv_sec; long tv_nsec; };
	int pipe(int fds[2]);
	int fcntl(int fd, int cmd, ...);
	int poll(struct acp_pollfd *fds, acp_nfds_t nfds, int timeout);
	ssize_t read(int fd, void *buf, size_t count);
	ssize_t write(int fd, const void *buf, size_t count);
	int close(int fd);
	int kill(int pid, int sig);
	int access(const char *path, int mode);
	int waitpid(int pid, int *status, int options);
	char *strerror(int errnum);
	int clock_gettime(int clock, struct acp_timespec *tp);
	void (*signal(int sig, void (*handler)(int)))(int);
	int sigemptyset(void *set);
	int sigaddset(void *set, int signo);
	int posix_spawnp(int *pid, const char *file, const void *file_actions, const void *attr, char *const argv[],
		char *const envp[]);
	int posix_spawn_file_actions_init(void *actions);
	int posix_spawn_file_actions_destroy(void *actions);
	int posix_spawn_file_actions_adddup2(void *actions, int fd, int newfd);
	int posix_spawn_file_actions_addopen(void *actions, int fd, const char *path, int flags, int mode);
	int posix_spawn_file_actions_addchdir_np(void *actions, const char *path);
	int posix_spawnattr_init(void *attr);
	int posix_spawnattr_destroy(void *attr);
	int posix_spawnattr_setflags(void *attr, short flags);
	int posix_spawnattr_setpgroup(void *attr, int pgroup);
	int posix_spawnattr_setsigdefault(void *attr, const void *signals);
	int posix_spawnattr_setsigmask(void *attr, const void *signals);
	char **environ;
	char ***_NSGetEnviron(void);
]]):format(P.nfds_t))

process.sys = {}
for _, name in ipairs({
	"pipe",
	"fcntl",
	"poll",
	"read",
	"write",
	"close",
	"kill",
	"waitpid",
	"posix_spawnp",
	"access",
	"posix_spawn_file_actions_addchdir_np",
}) do
	process.sys[name] = function(...: any): any
		return ffi.C[name](...)
	end
end
local sys = process.sys
local C = ffi.C

-- `what` failed with the current errno, as a message.
local function failure(what: string): string
	local errno = ffi.errno()
	return ("%s: %s"):format(what, ffi.string(C.strerror(errno)))
end

-- Milliseconds on a clock that never jumps, for timeouts.
function process.now(): number
	local ts = ffi.new("struct acp_timespec")
	C.clock_gettime(P.CLOCK_MONOTONIC, ts)
	return tonumber(ts.tv_sec) * 1000 + tonumber(ts.tv_nsec) / 1e6
end

-- Waits `ms` milliseconds.
function process.sleep(ms: number)
	sys.poll(nil, 0, math.floor(ms))
end

-- A write to a pipe whose reader has exited raises SIGPIPE, which kills the host by default. Ignore it, so the write
-- fails with EPIPE instead, unless the host has its own handler (then put that back). Children get the default back
-- (POSIX_SPAWN_SETSIGDEF).
local function ignore_sigpipe()
	local ignore = ffi.cast("void (*)(int)", 1)
	local previous = C.signal(SIGPIPE, ignore)
	if tonumber(ffi.cast("intptr_t", previous)) ~= 0 then
		C.signal(SIGPIPE, previous)
	end
end

local function set_flag(fd: integer, get: integer, set: integer, flag: integer): boolean
	local flags = sys.fcntl(fd, get) as integer
	return flags >= 0 and sys.fcntl(fd, set, ffi.new("int", bit.bor(flags, flag))) as integer >= 0
end

-- A pipe whose two ends are close-on-exec and whose `own` end (1 the read end, 2 the write end) doesn't block.
local function make_pipe(own: integer): CData, string
	local fds = ffi.new("int[2]")
	if sys.pipe(fds) as integer ~= 0 then
		return nil, failure("pipe")
	end
	local ok = set_flag(fds[0] as integer, F_GETFD, F_SETFD, FD_CLOEXEC)
		and set_flag(fds[1] as integer, F_GETFD, F_SETFD, FD_CLOEXEC)
		and set_flag(fds[own - 1] as integer, F_GETFL, F_SETFL, P.O_NONBLOCK)
	if not ok then
		local err = failure("fcntl")
		sys.close(fds[0])
		sys.close(fds[1])
		return nil, err
	end
	return fds
end

-- The host's environment as name -> value.
local function environment(): {string: string}
	local list = ffi.os == "OSX" and (C._NSGetEnviron() as CData)[0] as CData or C.environ as CData
	local env: {string: string} = {}
	local i = 0
	while list[i] ~= nil do
		local entry = ffi.string(list[i])
		local name, value = entry:match("^([^=]*)=(.*)$")
		if name then
			env[name] = value
		end
		i = i + 1
	end
	return env
end

-- The program `name` runs: itself when it holds a slash (a relative one from `cwd`, where the child starts, when
-- given), else the first executable of that name on PATH. Checked before spawning because not every system's
-- posix_spawnp reports a program that can't run (under emulation, the child just exits with 127).
local function find_program(name: string, cwd: string): string, string
	if name:find("/", 1, true) then
		local path = (cwd and name:sub(1, 1) ~= "/") and (cwd .. "/" .. name) or name
		if sys.access(path, X_OK) as integer == 0 then
			return name
		end
		return nil, failure("cannot start " .. name)
	end
	for dir in (os.getenv("PATH") or "/usr/bin:/bin"):gmatch("[^:]+") do
		local path = dir .. "/" .. name
		if sys.access(path, X_OK) as integer == 0 then
			return path
		end
	end
	return nil, ("cannot start %s: not found on PATH"):format(name)
end

-- The program `name` would run (see `find_program`), or nil and why not: `process.which("npx")`.
function process.which(name: string, cwd?: string): string, string
	return find_program(name, cwd)
end

local function decode_status(status: integer): Exit
	local signal = status % 128
	if signal == 0 then
		return { code = math.floor(status / 256) % 256 }
	end
	return { signal = signal }
end

local process_mt: metatable<Process> = { __index = Process }

local function close_fd(fd: integer)
	if fd >= 0 then
		sys.close(fd)
	end
end

-- Starts `options.command`. Returns the process, or nil and a message when it can't start (a missing program, a cwd
-- that doesn't exist). Raises on misuse (no command).
function process.spawn(options: SpawnOptions): Process, string
	local command = options.command
	assert(command and #command > 0, "process.spawn needs a command")
	local stderr_mode = options.stderr or "inherit"
	assert(stderr_mode == "inherit" or stderr_mode == "pipe" or stderr_mode == "null", "bad stderr mode")
	local _, missing = find_program(command[1], options.cwd)
	if missing then
		return nil, missing
	end
	if options.cwd and sys.access(options.cwd, X_OK) as integer ~= 0 then
		return nil, failure("cannot change to " .. options.cwd)
	end
	ignore_sigpipe()

	local stdin, err = make_pipe(2)
	if not stdin then
		return nil, err
	end
	local stdout, out_err = make_pipe(1)
	if not stdout then
		sys.close(stdin[0])
		sys.close(stdin[1])
		return nil, out_err
	end
	local stderr: CData
	if stderr_mode == "pipe" then
		local pipe_err: string
		stderr, pipe_err = make_pipe(1)
		if not stderr then
			for _, fd in ipairs({ stdin[0], stdin[1], stdout[0], stdout[1] }) do
				sys.close(fd)
			end
			return nil, pipe_err
		end
	end

	local actions = ffi.new("uint64_t[?]", OPAQUE_BYTES / 8)
	local attr = ffi.new("uint64_t[?]", OPAQUE_BYTES / 8)
	local signals = ffi.new("uint64_t[?]", OPAQUE_BYTES / 8)
	C.posix_spawn_file_actions_init(actions)
	C.posix_spawnattr_init(attr)
	C.posix_spawn_file_actions_adddup2(actions, stdin[0], 0)
	C.posix_spawn_file_actions_adddup2(actions, stdout[1], 1)
	if stderr then
		C.posix_spawn_file_actions_adddup2(actions, stderr[1], 2)
	elseif stderr_mode == "null" then
		C.posix_spawn_file_actions_addopen(actions, 2, "/dev/null", O_RDWR, 0)
	end
	local spawn_err: string
	if options.cwd and sys.posix_spawn_file_actions_addchdir_np(actions, options.cwd) as integer ~= 0 then
		spawn_err = "cannot change to " .. options.cwd
	end
	-- the child leads a new process group, with every signal at its default and none blocked
	C.posix_spawnattr_setflags(attr, bit.bor(POSIX_SPAWN_SETPGROUP, POSIX_SPAWN_SETSIGDEF, POSIX_SPAWN_SETSIGMASK))
	C.posix_spawnattr_setpgroup(attr, 0)
	C.sigemptyset(signals)
	C.posix_spawnattr_setsigmask(attr, signals)
	C.sigaddset(signals, SIGPIPE)
	C.posix_spawnattr_setsigdefault(attr, signals)

	local env = environment()
	for name, value in pairs(options.env or {}) do
		env[name] = value is string and value or nil
	end
	-- the strings stay referenced by `keep` while posix_spawnp reads them
	local keep: {string} = {}
	for name, value in pairs(env) do
		keep[#keep + 1] = name .. "=" .. value
	end
	local envp = ffi.new("char *[?]", #keep + 1)
	for i, entry in ipairs(keep) do
		envp[i - 1] = ffi.cast("char *", entry)
	end
	local argv = ffi.new("char *[?]", #command + 1)
	for i, word in ipairs(command) do
		argv[i - 1] = ffi.cast("char *", word)
	end

	local pid = ffi.new("int[1]")
	if not spawn_err then
		local code = sys.posix_spawnp(pid, command[1], actions, attr, argv, envp) as integer
		if code ~= 0 then
			spawn_err = ("cannot start %s: %s"):format(command[1], ffi.string(C.strerror(code)))
		end
	end
	C.posix_spawn_file_actions_destroy(actions)
	C.posix_spawnattr_destroy(attr)
	-- the child's ends belong to the child now
	sys.close(stdin[0])
	sys.close(stdout[1])
	if stderr then
		sys.close(stderr[1])
	end
	if spawn_err then
		sys.close(stdin[1])
		sys.close(stdout[0])
		if stderr then
			sys.close(stderr[0])
		end
		return nil, spawn_err
	end
	return setmetatable({
		pid = pid[0] as integer,
		stdin_fd = stdin[1] as integer,
		stdout_fd = stdout[0] as integer,
		stderr_fd = stderr and stderr[0] as integer or -1,
		stdout_closed = false,
		queue = {},
		offset = 0,
		queued = 0,
		buffer = ffi.new("char[?]", READ_SIZE),
	}, process_mt)
end

-- Runs `options.command` to the end with nothing on its stdin and returns its exit and everything it wrote, or nil
-- and a message when it can't start. Blocks until the command exits: for short helper commands (`curl`, `tar`), not
-- for agents. `options.stderr` is ignored; stderr is always captured.
function process.run(options: SpawnOptions): Ran, string
	local p, err = process.spawn({ command = options.command, cwd = options.cwd, env = options.env, stderr = "pipe" })
	if not p then
		return nil, err
	end
	p:close_stdin()
	local out, errors: {string}, {string} = {}, {}
	while not p.stdout_closed or p.stderr_fd >= 0 do
		local got = p:poll(-1)
		if got then
			out[#out + 1] = got.stdout
			errors[#errors + 1] = got.stderr
		end
	end
	local exit = p:wait(math.huge)
	return { code = exit.code, signal = exit.signal, stdout = table.concat(out), stderr = table.concat(errors) }
end

-- Bytes queued for the child's stdin that the pipe hasn't taken yet.
function Process:pending(): integer
	return self.queued
end

-- Writes as much of the queue as the pipe takes now, without blocking. Returns false and a message when the child
-- has closed its stdin (the queue is dropped then).
function Process:flush(): boolean, string
	while #self.queue > 0 do
		if self.stdin_fd < 0 then
			self.queue, self.queued, self.offset = {}, 0, 0
			return false, "the process's stdin is closed"
		end
		local chunk = self.queue[1]
		local n = math.floor(
			tonumber(sys.write(self.stdin_fd, ffi.cast("const char *", chunk) + self.offset, #chunk - self.offset))
		)
		if n < 0 then
			local errno = ffi.errno()
			if errno == P.EAGAIN then
				return true
			elseif errno ~= EINTR then
				local err = errno == EPIPE and "the process closed its stdin" or failure("write")
				self:close_stdin()
				self.queue, self.queued, self.offset = {}, 0, 0
				return false, err
			end
		else
			self.queued = self.queued - n
			self.offset = self.offset + n
			if self.offset == #chunk then
				table.remove(self.queue, 1)
				self.offset = 0
			end
		end
	end
	return true
end

-- Queues `data` for the child's stdin and writes what the pipe takes now; `poll` writes the rest as the child reads.
-- Returns false and a message when the child can no longer read.
function Process:write(data: string): boolean, string
	if #data > 0 then
		self.queue[#self.queue + 1] = data
		self.queued = self.queued + #data
	end
	return self:flush()
end

-- Closes the child's stdin, which tells a well-behaved child to finish.
function Process:close_stdin()
	close_fd(self.stdin_fd)
	self.stdin_fd = -1
end

-- Reads what `fd` holds now. Returns the text (nil when none) and whether the pipe reached its end.
function Process:drain(fd: integer): string, boolean
	local parts: {string} = {}
	while true do
		local n = math.floor(tonumber(sys.read(fd, self.buffer, READ_SIZE)))
		if n > 0 then
			parts[#parts + 1] = ffi.string(self.buffer, n)
		elseif n == 0 then
			return #parts > 0 and table.concat(parts) or nil, true
		elseif ffi.errno() ~= EINTR then
			-- EAGAIN: nothing more for now. Any other error ends the pipe like EOF would.
			return #parts > 0 and table.concat(parts) or nil, ffi.errno() ~= P.EAGAIN
		end
	end
end

-- Waits up to `timeout_ms` (0 to only look, negative for no limit) for output from the child or room in its stdin
-- pipe, writes queued input and returns what it read, or nil when nothing came.
function Process:poll(timeout_ms: number): Output
	local fds = ffi.new("struct acp_pollfd[3]")
	local count = 0
	local function watch(fd: integer, events: integer)
		if fd >= 0 then
			local entry = fds[count] as CData
			entry.fd = fd
			entry.events = events
			count = count + 1
		end
	end
	watch(self.stdout_fd, POLLIN)
	watch(self.stderr_fd, POLLIN)
	if self.queued > 0 then
		watch(self.stdin_fd, POLLOUT)
	end
	local ready = sys.poll(fds, count, math.floor(timeout_ms)) as integer
	if ready <= 0 then
		return nil
	end
	local out: Output = {}
	for i = 0, count - 1 do
		local entry = fds[i] as CData
		if entry.revents ~= 0 then
			local fd = entry.fd as integer
			if fd == self.stdin_fd then
				self:flush()
			else
				local text, ended = self:drain(fd)
				if fd == self.stdout_fd then
					out.stdout = text
					if ended then
						close_fd(fd)
						self.stdout_fd = -1
						self.stdout_closed = true
					end
				else
					out.stderr = text
					if ended then
						close_fd(fd)
						self.stderr_fd = -1
					end
				end
			end
		end
	end
	if out.stdout or out.stderr then
		return out
	end
	return nil
end

-- How the child ended, or nil while it runs. Reaps it.
function Process:status(): Exit
	if self.exit then
		return self.exit
	end
	local status = ffi.new("int[1]")
	local pid = sys.waitpid(self.pid, status, WNOHANG) as integer
	if pid == self.pid then
		self.exit = decode_status(status[0] as integer)
	elseif pid < 0 and ffi.errno() == ECHILD then
		-- someone else reaped it (a host that waits for every child); its status is lost
		self.exit = { code = -1 }
	end
	return self.exit
end

-- Waits up to `timeout_ms` for the child to end, and returns how it ended, or nil if it still runs.
function Process:wait(timeout_ms: number): Exit
	local deadline = process.now() + timeout_ms
	while not self:status() do
		if process.now() >= deadline then
			return nil
		end
		process.sleep(5)
	end
	return self.exit
end

-- Stops the child and everything in its process group: SIGTERM, then SIGKILL if the child is still running after
-- `grace_ms` (default 2000). Closes the pipes and returns how the child ended.
function Process:stop(grace_ms?: number): Exit
	self:close_stdin()
	-- the group outlives its leader while anything the child started still runs, so signal it even after an exit
	sys.kill(-self.pid, SIGTERM)
	if not self:wait(grace_ms or 2000) then
		sys.kill(-self.pid, SIGKILL)
		self:wait(1000)
	end
	sys.kill(-self.pid, SIGKILL)
	close_fd(self.stdout_fd)
	close_fd(self.stderr_fd)
	self.stdout_fd, self.stderr_fd = -1, -1
	self.queue, self.queued, self.offset = {}, 0, 0
	return self.exit
end

return process
