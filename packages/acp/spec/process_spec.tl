local assert = require("luassert")
local ffi = require("ffi")
local process = require("acp.process")

local type Process = process.Process

local FIXTURES = "packages/acp/spec/fixtures/"
local EBADF, EIO, EINTR, ECHILD = 9, 5, 4, 10

-- Everything the process writes to stdout until it closes it (or `timeout_ms` passes).
local function read_all(p: Process, timeout_ms?: number): string, string
	local out, err: {string}, {string} = {}, {}
	local deadline = process.now() + (timeout_ms or 5000)
	while not p.stdout_closed and process.now() < deadline do
		local got = p:poll(100)
		if got then
			out[#out + 1] = got.stdout
			err[#err + 1] = got.stderr
		end
	end
	return table.concat(out), table.concat(err)
end

local function alive(pid: integer): boolean
	return process.sys.kill(pid, 0) as integer == 0
end

-- Patches one C function for the length of `body`.
local function patched(name: string, replacement: function(...: any): any, body: function())
	local original = process.sys[name]
	process.sys[name] = replacement
	local ok, err = pcall(body as function(): any)
	process.sys[name] = original
	assert(ok, tostring(err))
end

local function failing(errno: integer, result?: integer): function(...: any): any
	return function(): any
		ffi.errno(errno)
		return result or -1
	end
end

describe("process", function()
	it("runs a command and reads its output until it exits", function()
		local p = assert(process.spawn({ command = { "sh", "-c", "echo hello; exit 3" } }))
		assert.is_true(p.pid > 0)
		assert.are.equal("hello\n", read_all(p))
		assert.are.same({ code = 3 }, p:wait(2000))
		assert.are.same({ code = 3 }, p:status())
	end)

	it("runs a command to the end and returns its exit and output", function()
		local ran = assert(process.run({ command = { "sh", "-c", "echo out; echo err >&2; exit 4" } }))
		assert.are.same({ code = 4, stdout = "out\n", stderr = "err\n" }, ran)
		ran = assert(process.run({ command = { "sh", "-c", "kill -9 $$" } }))
		assert.are.equal(9, ran.signal)
		local missing, err = process.run({ command = { "no-such-program-anywhere" } })
		assert.is_nil(missing)
		assert.are.equal("cannot start no-such-program-anywhere: not found on PATH", err)
	end)

	it("finds a program as spawn would", function()
		assert.truthy(process.which("sh"):match("/sh$"))
		assert.are.equal("./sh", process.which("./sh", "/bin"))
		local path, err = process.which("no-such-program-anywhere")
		assert.is_nil(path)
		assert.are.equal("cannot start no-such-program-anywhere: not found on PATH", err)
	end)

	it("pipes stderr apart from stdout when asked", function()
		local p = assert(process.spawn({ command = { "sh", "-c", "echo out; echo err >&2" }, stderr = "pipe" }))
		local out, err = read_all(p)
		assert.are.equal("out\n", out)
		-- stderr may close after stdout: read what is left
		while p.stderr_fd >= 0 do
			local got = p:poll(100)
			err = err .. (got and got.stderr or "")
		end
		assert.are.equal("err\n", err)
		p:stop()
	end)

	it("drops stderr when asked", function()
		local p = assert(process.spawn({ command = { "sh", "-c", "echo gone >&2; echo kept" }, stderr = "null" }))
		assert.are.equal("kept\n", read_all(p))
		p:stop()
	end)

	it("starts in the working directory and environment it is given", function()
		local p = assert(process.spawn({
			command = { "sh", "-c", 'pwd; echo "$ACP_TEST_VALUE ${HOME-unset}"' },
			cwd = "/",
			env = { ACP_TEST_VALUE = "set", HOME = false },
		}))
		assert.are.equal("/\nset unset\n", read_all(p))
		p:stop()
	end)

	it("finds a relative command from the working directory it is given", function()
		-- /bin/sh relative to / is bin/sh; from anywhere else that path doesn't exist
		local p = assert(process.spawn({ command = { "./bin/sh", "-c", "pwd" }, cwd = "/" }))
		assert.are.equal("/\n", read_all(p))
		p:stop()
		local q, err = process.spawn({ command = { "./acp-no-such-program" }, cwd = "/" })
		assert.is_nil(q)
		assert.are.equal("cannot start ./acp-no-such-program: No such file or directory", err)
	end)

	it("says why a command can't start", function()
		local p, err = process.spawn({ command = { "acp-no-such-command" } })
		assert.is_nil(p)
		assert.are.equal("cannot start acp-no-such-command: not found on PATH", err)
		local _, path_err = process.spawn({ command = { "/acp/no/such/program" } })
		assert.are.equal("cannot start /acp/no/such/program: No such file or directory", path_err)
		local q, cwd_err = process.spawn({ command = { "true" }, cwd = "/acp/no/such/dir" })
		assert.is_nil(q)
		assert.are.equal("cannot change to /acp/no/such/dir: No such file or directory", cwd_err)
		assert(process.spawn({ command = { "/bin/sh", "-c", "exit 0" } })):stop()
	end)

	it("refuses a missing command or a bad stderr mode", function()
		assert.has_error(function()
			process.spawn({ command = {} })
		end, "process.spawn needs a command")
		assert.has_error(function()
			process.spawn({ command = { "true" }, stderr = "loud" as process.StderrMode })
		end, "bad stderr mode")
	end)

	it("writes a 5 MiB line through without blocking, while reading the echo", function()
		local p = assert(process.spawn({ command = { "luajit", FIXTURES .. "echo.lua" } }))
		local line = string.rep("0123456789abcdef", 5 * 65536)
		assert.is_true(p:write(line .. "\n"))
		-- the pipe holds far less than the line: the rest waits in the queue
		assert.is_true(p:pending() > 0)
		local got: {string} = {}
		local size = 0
		local deadline = process.now() + 10000
		while size < #line + 9 and process.now() < deadline do
			local out = p:poll(100)
			if out and out.stdout then
				got[#got + 1] = out.stdout
				size = size + #out.stdout
			end
		end
		assert.are.equal(0, p:pending())
		assert.is_true(table.concat(got) == #line .. " " .. line .. "\n")
		p:write("")
		p:close_stdin()
		assert.are.same({ code = 0 }, p:wait(2000))
		p:stop()
	end)

	it("returns nil from poll when nothing comes in time", function()
		local p = assert(process.spawn({ command = { "luajit", FIXTURES .. "echo.lua" } }))
		local before = process.now()
		assert.is_nil(p:poll(50))
		assert.is_true(process.now() - before >= 40)
		p:stop()
	end)

	it("fails a write to a child that has exited, without killing the host", function()
		local p = assert(process.spawn({ command = { "true" } }))
		p:wait(2000)
		local ok, err = p:write("hello\n")
		assert.is_false(ok)
		assert.are.equal("the process closed its stdin", err)
		assert.are.equal(0, p:pending())
		local again, closed = p:write(string.rep("y", 100000))
		assert.is_false(again)
		assert.are.equal("the process's stdin is closed", closed)
	end)

	it("stops a child with SIGTERM, and with SIGKILL when it ignores that", function()
		local quick = assert(process.spawn({ command = { "sleep", "30" } }))
		assert.are.same({ signal = 15 }, quick:stop(2000))
		local stubborn = assert(process.spawn({ command = { "luajit", FIXTURES .. "ignore_term.lua" } }))
		local ready = ""
		while not ready:find("ready") do
			local got = stubborn:poll(1000)
			ready = ready .. (got and got.stdout or "")
		end
		local before = process.now()
		assert.are.same({ signal = 9 }, stubborn:stop(200))
		assert.is_true(process.now() - before >= 200)
	end)

	it("stops what the child started, even after the child itself has exited", function()
		local p = assert(process.spawn({ command = { "sh", "-c", "sleep 30 > /dev/null 2>&1 & echo $!" } }))
		local out = read_all(p)
		local grandchild = math.floor(tonumber(out:match("%d+")))
		p:wait(2000)
		assert.is_true(alive(grandchild))
		p:stop(1000)
		local deadline = process.now() + 2000
		while alive(grandchild) and process.now() < deadline do
			process.sleep(10)
		end
		assert.is_false(alive(grandchild))
	end)

	it("returns nil from wait while the child runs", function()
		local p = assert(process.spawn({ command = { "sleep", "30" } }))
		assert.is_nil(p:wait(30))
		assert.is_nil(p:status())
		p:stop()
	end)

	it("gives each system's constants", function()
		assert.are.equal(0x800, process.platform("Linux").O_NONBLOCK)
		assert.are.equal(35, process.platform("OSX").EAGAIN)
		assert.has_error(function()
			process.platform("Windows")
		end, "unsupported system Windows")
	end)

	describe("when a system call fails", function()
		it("reports a pipe that can't be made, for each of the three pipes", function()
			for fail_at = 1, 3 do
				local calls = 0
				local original = process.sys.pipe
				patched("pipe", function(fds: any): any
					calls = calls + 1
					if calls == fail_at then
						ffi.errno(24)
						return -1
					end
					return original(fds)
				end, function()
					local p, err = process.spawn({ command = { "true" }, stderr = "pipe" })
					assert.is_nil(p)
					assert.matches("^pipe: Too many open files", err)
				end)
			end
		end)

		it("reports fcntl failing", function()
			patched("fcntl", failing(EBADF), function()
				local p, err = process.spawn({ command = { "true" } })
				assert.is_nil(p)
				assert.matches("^fcntl: Bad file descriptor", err)
			end)
		end)

		it("reports a program posix_spawnp can't start", function()
			patched("posix_spawnp", failing(0, 8), function()
				local p, err = process.spawn({ command = { "true" } })
				assert.is_nil(p)
				assert.are.equal("cannot start true: Exec format error", err)
			end)
		end)

		it("reports a working directory it can't set", function()
			patched("posix_spawn_file_actions_addchdir_np", failing(0, 1), function()
				local p, err = process.spawn({ command = { "true" }, cwd = "/", stderr = "pipe" })
				assert.is_nil(p)
				assert.are.equal("cannot change to /", err)
			end)
		end)

		it("retries a write or read that a signal interrupted", function()
			local p = assert(process.spawn({ command = { "luajit", FIXTURES .. "echo.lua" } }))
			local original_write, original_read = process.sys.write, process.sys.read
			local interrupted = false
			patched("write", function(...: any): any
				if not interrupted then
					interrupted = true
					ffi.errno(EINTR)
					return -1
				end
				return original_write(...)
			end, function()
				assert.is_true(p:write("hi\n"))
			end)
			interrupted = false
			patched("read", function(...: any): any
				if not interrupted then
					interrupted = true
					ffi.errno(EINTR)
					return -1
				end
				return original_read(...)
			end, function()
				local out = ""
				while out ~= "2 hi\n" do
					local got = p:poll(1000)
					out = out .. (got and got.stdout or "")
				end
			end)
			p:stop()
		end)

		it("drops the queue when a write fails for another reason", function()
			local p = assert(process.spawn({ command = { "luajit", FIXTURES .. "echo.lua" } }))
			patched("write", failing(EBADF), function()
				local ok, err = p:write("hi\n")
				assert.is_false(ok)
				assert.matches("^write: Bad file descriptor", err)
				assert.are.equal(0, p:pending())
			end)
			p:stop()
		end)

		it("ends a pipe whose read fails", function()
			local p = assert(process.spawn({ command = { "sh", "-c", "echo hi; sleep 30" } }))
			patched("read", failing(EIO), function()
				while not p.stdout_closed do
					p:poll(1000)
				end
			end)
			p:stop()
		end)

		it("gives up on the status of a child someone else reaped", function()
			local p = assert(process.spawn({ command = { "true" } }))
			process.sleep(50)
			patched("waitpid", failing(ECHILD), function()
				assert.are.same({ code = -1 }, p:status())
			end)
			p:stop()
		end)
	end)
end)
