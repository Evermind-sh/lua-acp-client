-- JSON-RPC 2.0 over newline-delimited JSON, both ways, with no I/O of its own: the host gives it a function that
-- sends text and feeds it whatever text arrives. It numbers and matches requests, calls a handler for each request
-- and notification the peer sends, answers "method not found" for the rest, and reports (never raises on) lines
-- that aren't JSON-RPC.
local json = require("acp.json")

-- A JSON-RPC error object.
local record Error
	code: integer
	message: string
	data: any
end

-- The marker a request handler returns when it will answer later, through the `Incoming` it was given.
local record Later
end

-- A request from the peer, kept until it is answered.
local record Incoming
	id: any
	method: string
	params: any
	-- True once the peer sent `$/cancel_request` for it.
	cancelled: boolean
	-- Called (once) when the peer cancels it while it is unanswered. Without one the request is answered with error
	-- -32800 (request cancelled) at once.
	on_cancel: function(Incoming)
	answered: boolean
	connection: Connection

	respond: function(self, result: any)
	fail: function(self, code: integer, message: string, data?: any)
end

-- What a request handler is given and returns: a result (nil sends `null`), nil and an `Error` to answer with an error,
-- or `rpc.later` to answer later with `request:respond(result)` or `request:fail(code, message)`. An error it raises
-- is answered as -32603 (internal error) and reported.
local type RequestHandler = function(params: any, request: Incoming): any, Error

local type NotificationHandler = function(params: any)

-- What a response callback is given: the result, or nil and the error.
local type ResponseCallback = function(result: any, err: Error)

-- How to make a connection.
local record ConnectionOptions
	-- Sends one line of text (it ends with "\n") to the peer.
	send: function(text: string)
	-- Hears about lines that aren't JSON-RPC, responses to no request and handlers that raised. Ignored when absent.
	on_error: function(message: string)
end

-- One side of a JSON-RPC conversation.
local record Connection
	send_text: function(text: string)
	on_error: function(message: string)
	next_id: integer
	-- Callbacks of the requests sent and not answered yet, by id.
	pending: {any: ResponseCallback}
	-- Ids whose answers are no longer wanted (see `forget`), dropped quietly when they come.
	forgotten: {any: boolean}
	-- Requests from the peer not answered yet, by id.
	incoming: {any: Incoming}
	requests: {string: RequestHandler}
	notifications: {string: NotificationHandler}
	-- Called with the method and params of a notification no handler takes.
	unhandled: function(method: string, params: any)
	-- The text of a line not ended yet, in pieces.
	partial: {string}
	closed: boolean
	-- The message `close` was given: what requests made after it fail with.
	closed_reason: string

	request: function(self, method: string, params: any, callback: ResponseCallback): integer
	notify: function(self, method: string, params?: any)
	cancel: function(self, id: any)
	forget: function(self, id: any)
	on_request: function(self, method: string, handler: RequestHandler)
	on_notification: function(self, method: string, handler: NotificationHandler)
	feed: function(self, text: string)
	close: function(self, message: string)
	send: function(self, message: {string: any})
	report: function(self, message: string)
	dispatch: function(self, line: string)
end

local record rpc
	type Connection = Connection
	type ConnectionOptions = ConnectionOptions
	type Error = Error
	type Incoming = Incoming
	type Later = Later
	type RequestHandler = RequestHandler
	type ResponseCallback = ResponseCallback

	-- The standard error codes, and ACP's.
	PARSE_ERROR: integer
	INVALID_REQUEST: integer
	METHOD_NOT_FOUND: integer
	INVALID_PARAMS: integer
	INTERNAL_ERROR: integer
	REQUEST_CANCELLED: integer
	AUTH_REQUIRED: integer

	later: Later
end

rpc.PARSE_ERROR = -32700
rpc.INVALID_REQUEST = -32600
rpc.METHOD_NOT_FOUND = -32601
rpc.INVALID_PARAMS = -32602
rpc.INTERNAL_ERROR = -32603
rpc.REQUEST_CANCELLED = -32800
rpc.AUTH_REQUIRED = -32000
rpc.later = {}

-- How much of a bad line a report quotes.
local QUOTE = 200

local connection_mt: metatable<Connection> = { __index = Connection }
local incoming_mt: metatable<Incoming> = { __index = Incoming }

-- A new connection that sends with `options.send`.
function rpc.new(options: ConnectionOptions): Connection
	assert(options.send, "rpc.new needs a send function")
	return setmetatable({
		send_text = options.send,
		on_error = options.on_error,
		next_id = 1,
		pending = {},
		forgotten = {},
		incoming = {},
		requests = {},
		notifications = {},
		partial = {},
		closed = false,
	}, connection_mt)
end

function Connection:report(message: string)
	if self.on_error then
		self.on_error(message)
	end
end

function Connection:send(message: {string: any})
	if self.closed then
		return
	end
	message.jsonrpc = "2.0"
	self.send_text(json.encode(message) .. "\n")
end

-- Sends a request and returns its id. `callback` gets the result, or nil and the error; it is also called with an
-- error when the connection closes first.
function Connection:request(method: string, params: any, callback: ResponseCallback): integer
	local id = self.next_id
	self.next_id = id + 1
	if self.closed then
		callback(nil, { code = rpc.INTERNAL_ERROR, message = self.closed_reason })
		return id
	end
	self.pending[id] = callback
	self:send({ id = id, method = method, params = params })
	return id
end

-- Sends a notification.
function Connection:notify(method: string, params?: any)
	self:send({ method = method, params = params })
end

-- Asks the peer to cancel request `id` (`$/cancel_request`). Its callback still gets whatever answer comes.
function Connection:cancel(id: any)
	if self.pending[id] then
		self:notify("$/cancel_request", { requestId = id })
	end
end

-- Drops the callback of request `id`: its answer, when it comes, is ignored. For requests given up on (a timeout).
function Connection:forget(id: any)
	if self.pending[id] then
		self.pending[id] = nil
		self.forgotten[id] = true
	end
end

-- Handles requests for `method` with `handler`.
function Connection:on_request(method: string, handler: RequestHandler)
	self.requests[method] = handler
end

-- Handles notifications for `method` with `handler`.
function Connection:on_notification(method: string, handler: NotificationHandler)
	self.notifications[method] = handler
end

-- Answers the request with `result` (nil sends null). Does nothing once it is answered.
function Incoming:respond(result: any)
	if self.answered then
		return
	end
	self.answered = true
	self.connection.incoming[self.id] = nil
	if result == nil then
		result = json.null
	end
	self.connection:send({ id = self.id, result = result })
end

-- Answers the request with an error. Does nothing once it is answered.
function Incoming:fail(code: integer, message: string, data?: any)
	if self.answered then
		return
	end
	self.answered = true
	self.connection.incoming[self.id] = nil
	self.connection:send({ id = self.id, error = { code = code, message = message, data = data } })
end

local function quote(line: string): string
	if #line > QUOTE then
		return line:sub(1, QUOTE) .. "..."
	end
	return line
end

-- Runs a request handler and answers with what it returns.
local function serve(self: Connection, request: Incoming, handler: RequestHandler)
	local ok, result, err = pcall(handler, request.params, request)
	if not ok then
		self:report(("the handler for %s raised: %s"):format(request.method, tostring(result)))
		request:fail(rpc.INTERNAL_ERROR, tostring(result))
	elseif result == rpc.later then
		return
	elseif err then
		local e = err as Error
		request:fail(e.code or rpc.INTERNAL_ERROR, e.message or "error", e.data)
	else
		request:respond(result)
	end
end

local function cancel_incoming(self: Connection, params: any)
	local id = params is table and (params as {string: any}).requestId
	local request = self.incoming[id]
	if not request then
		return
	end
	request.cancelled = true
	if request.on_cancel then
		request.on_cancel(request)
	else
		request:fail(rpc.REQUEST_CANCELLED, "request cancelled")
	end
end

-- Handles one line from the peer.
function Connection:dispatch(line: string)
	local ok, message = pcall(json.decode, line)
	if not ok then
		self:report(("not JSON (%s): %s"):format(tostring(message), quote(line)))
		return
	end
	if not message is {string: any} or json.is_array(message) then
		self:report("not a JSON-RPC message: " .. quote(line))
		return
	end
	local id, method = message.id, message.method
	if method is string then
		if id == nil then
			if method == "$/cancel_request" then
				cancel_incoming(self, message.params)
			elseif self.notifications[method] then
				local handled, raised = pcall((self.notifications[method] as function(any): any), message.params)
				if not handled then
					self:report(("the handler for %s raised: %s"):format(method, tostring(raised)))
				end
			elseif self.unhandled then
				self.unhandled(method, message.params)
			end
			return
		end
		local request: Incoming = setmetatable({
			id = id,
			method = method,
			params = message.params,
			cancelled = false,
			answered = false,
			connection = self,
		} as Incoming, incoming_mt)
		local handler = self.requests[method]
		if not handler then
			request:fail(rpc.METHOD_NOT_FOUND, "method not found: " .. method)
			return
		end
		self.incoming[id] = request
		serve(self, request, handler)
		return
	end
	if id ~= nil and (message.result ~= nil or message.error ~= nil) then
		local callback = self.pending[id]
		if callback then
			self.pending[id] = nil
			if message.error ~= nil then
				local e = message.error
				if not e is {string: any} then
					e = {}
				end
				local fields = e as {string: any}
				local code = fields.code
				local number_code = code is number and math.floor(code) or rpc.INTERNAL_ERROR
				callback(nil, { code = number_code, message = tostring(fields.message or "error"), data = fields.data })
			else
				callback(message.result, nil)
			end
		elseif self.forgotten[id] then
			self.forgotten[id] = nil
		else
			self:report("a response to no request: " .. quote(line))
		end
		return
	end
	self:report("not a JSON-RPC message: " .. quote(line))
end

-- Takes text from the peer, any amount: handles each complete line (blank ones are skipped) and keeps the rest for
-- the next call.
function Connection:feed(text: string)
	local start = 1
	while true do
		local stop = text:find("\n", start, true)
		if not stop then
			if start <= #text then
				self.partial[#self.partial + 1] = text:sub(start)
			end
			return
		end
		local piece = text:sub(start, stop - 1)
		if #self.partial > 0 then
			self.partial[#self.partial + 1] = piece
			piece = table.concat(self.partial)
			self.partial = {}
		end
		start = stop + 1
		if piece:find("%S") then
			self:dispatch(piece)
		end
	end
end

-- Ends the connection: every request still waiting gets an error with `message`, and nothing more is sent.
function Connection:close(message: string)
	if self.closed then
		return
	end
	self.closed = true
	self.closed_reason = message
	local pending = self.pending
	self.pending = {}
	local ids: {integer} = {}
	for id in pairs(pending) do
		ids[#ids + 1] = id as integer
	end
	table.sort(ids)
	for _, id in ipairs(ids) do
		pending[id](nil, { code = rpc.INTERNAL_ERROR, message = message })
	end
end

return rpc
