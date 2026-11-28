-- Minimal Promise for Luau & Lua 5.1:
-- resolve/reject, andThen/catch/finally, combinators (all, race, allSettled, any),
-- try, delay, cancellation propagation (cancel/onCancel), and unhandled rejection hooks.
--
-- Real Promises defer .then callbacks to a microtask so they never run
-- synchronously even for an already-settled promise (avoids "Zalgo",
-- the class of bugs where a callback sometimes runs sync and sometimes
-- async depending on timing). This uses task.defer for that on Roblox,
-- and falls back to a direct call outside it (this repo's test suite),
-- since there's no scheduler to defer onto there.

local Promise = {}
Promise.__index = Promise

local PENDING = "Pending"
local RESOLVED = "Resolved"
local REJECTED = "Rejected"
local CANCELLED = "Cancelled"

Promise.Status = {
	Pending = PENDING,
	Resolved = RESOLVED,
	Rejected = REJECTED,
	Cancelled = CANCELLED,
}

local unpack = table.unpack or unpack

local unhandledListeners = {}
local pendingUnhandled = {}
local unhandledScheduled = false

local aggregateErrorMt = {
	__tostring = function(self)
		local count = 0
		for _ in pairs(self) do
			count = count + 1
		end
		return string.format("AggregateError: All promises were rejected (%d errors)", count)
	end,
}

local function makeAggregateError(errors)
	return setmetatable(errors or {}, aggregateErrorMt)
end

local function hasTaskDefer()
	return type(task) == "table" and type(task.defer) == "function"
end

local function defer(fn, ...)
	if hasTaskDefer() then
		task.defer(fn, ...)
	else
		fn(...)
	end
end

local function isThenable(value)
	return type(value) == "table" and type(value.andThen) == "function"
end

local function isPromise(value)
	return type(value) == "table" and getmetatable(value) == Promise
end

--- Flushes any pending unhandled rejections and notifies registered listeners.
--- Called automatically via task.defer when available, or manually in sync environments.
function Promise.flushUnhandledRejections()
	unhandledScheduled = false
	local snapshot = {}
	for p in pairs(pendingUnhandled) do
		table.insert(snapshot, p)
	end
	pendingUnhandled = {}

	for _, p in ipairs(snapshot) do
		if p._status == REJECTED and not p._handled and not p._unhandledReported then
			p._unhandledReported = true
			for _, listener in ipairs(unhandledListeners) do
				pcall(listener, p, p._value)
			end
		end
	end
end

local function scheduleUnhandledCheck(promise)
	if promise._handled or promise._unhandledReported then
		return
	end
	pendingUnhandled[promise] = true
	if hasTaskDefer() and not unhandledScheduled then
		unhandledScheduled = true
		task.defer(Promise.flushUnhandledRejections)
	end
end

--- Registers a callback invoked as fn(promise, reason) when a promise rejects
--- without any attached rejection handler. Returns an unsubscribe function.
function Promise.onUnhandledRejection(fn)
	assert(type(fn) == "function", "Promise.onUnhandledRejection expects a function")
	table.insert(unhandledListeners, fn)
	return function()
		for i = #unhandledListeners, 1, -1 do
			if unhandledListeners[i] == fn then
				table.remove(unhandledListeners, i)
				break
			end
		end
	end
end

local function assimilate(target, thenable, resolve, reject)
	if thenable == target then
		reject("TypeError: Cannot resolve a promise with itself")
		return
	end

	if isPromise(thenable) then
		if thenable._status == CANCELLED then
			target:cancel()
			return
		end
		local sub = thenable:andThen(resolve, reject)
		target:onCancel(function()
			sub:cancel()
		end)
		sub:onCancel(function()
			target:cancel()
		end)
		return
	end

	local ok, err = pcall(thenable.andThen, thenable, resolve, reject)
	if not ok then
		reject(err)
	end
end

function Promise.new(executor)
	local self = setmetatable({
		_status = PENDING,
		_value = nil,
		_callbacks = {},
		_cancelHooks = {},
		_handled = false,
		_unhandledReported = false,
	}, Promise)

	-- Two-step forward declaration: resolve's body references reject, and
	-- vice versa, before both are assigned. Lua closures capture the
	-- variable (upvalue), not its value at definition time, so this only
	-- works if both locals already exist before either function body runs.
	local resolve, reject

	resolve = function(value)
		if self._status ~= PENDING then
			return
		end
		if isThenable(value) then
			assimilate(self, value, resolve, reject)
			return
		end
		self._status = RESOLVED
		self._value = value
		self._cancelHooks = {}
		self:_flush()
	end

	reject = function(reason)
		if self._status ~= PENDING then
			return
		end
		self._status = REJECTED
		self._value = reason
		self._cancelHooks = {}
		self:_flush()
		scheduleUnhandledCheck(self)
	end

	local function onCancel(fn)
		return self:onCancel(fn)
	end

	local ok, err = pcall(executor, resolve, reject, onCancel)
	if not ok then
		reject(err)
	end

	return self
end

function Promise:_flush()
	local callbacks = self._callbacks
	self._callbacks = {}
	for _, cb in ipairs(callbacks) do
		self:_runCallback(cb)
	end
end

function Promise:_removeConsumer(cb)
	if self._status ~= PENDING then
		return
	end
	for i, entry in ipairs(self._callbacks) do
		if entry == cb then
			table.remove(self._callbacks, i)
			if #self._callbacks == 0 then
				self:cancel()
			end
			return
		end
	end
end

function Promise:_runCallback(cb)
	defer(function()
		if cb.cancelled or (cb.promise and cb.promise._status == CANCELLED) then
			return
		end
		local handler = self._status == RESOLVED and cb.onResolve or cb.onReject
		if not handler then
			if self._status == RESOLVED then
				cb.resolve(self._value)
			else
				cb.reject(self._value)
			end
			return
		end
		local ok, result = pcall(handler, self._value)
		if not ok then
			cb.reject(result)
		elseif isThenable(result) then
			assimilate(cb.promise, result, cb.resolve, cb.reject)
		else
			cb.resolve(result)
		end
	end)
end

--- Registers a cancellation hook. Invoked immediately if already cancelled.
--- Returns true if the promise was already cancelled, false otherwise.
function Promise:onCancel(fn)
	if self._status == CANCELLED then
		pcall(fn)
		return true
	end
	if self._status == PENDING then
		table.insert(self._cancelHooks, fn)
	end
	return false
end

--- Cancels a pending promise, running its onCancel hooks and propagating
--- cancellation to unshared upstream parents and pending downstream consumers.
function Promise:cancel()
	if self._status ~= PENDING then
		return
	end
	self._status = CANCELLED

	local callbacks = self._callbacks
	self._callbacks = {}

	local hooks = self._cancelHooks
	self._cancelHooks = {}

	for _, fn in ipairs(hooks) do
		pcall(fn)
	end

	for _, cb in ipairs(callbacks) do
		cb.cancelled = true
		if cb.promise then
			cb.promise:cancel()
		end
	end
end

function Promise:andThen(onResolve, onReject)
	self._handled = true
	pendingUnhandled[self] = nil

	local cb = {
		onResolve = onResolve,
		onReject = onReject,
		cancelled = false,
	}

	local child = Promise.new(function(resolve, reject, onCancel)
		cb.resolve = resolve
		cb.reject = reject
		onCancel(function()
			cb.cancelled = true
			self:_removeConsumer(cb)
		end)
	end)
	cb.promise = child

	if self._status == CANCELLED then
		child:cancel()
	elseif self._status == PENDING then
		table.insert(self._callbacks, cb)
	else
		self:_runCallback(cb)
	end

	return child
end

function Promise:catch(onReject)
	return self:andThen(nil, onReject)
end

--- fn runs whether the promise resolves or rejects, and doesn't change
--- the outcome -- a resolved value passes through, a rejection re-raises
--- so it keeps propagating to any further :catch downstream.
function Promise:finally(fn)
	return self:andThen(function(value)
		local res = fn()
		if isThenable(res) then
			return Promise.resolve(res):andThen(function()
				return value
			end)
		end
		return value
	end, function(reason)
		local res = fn()
		if isThenable(res) then
			return Promise.resolve(res):andThen(function()
				return Promise.reject(reason)
			end)
		end
		return Promise.reject(reason)
	end)
end

function Promise:getStatus()
	return self._status
end

function Promise.resolve(value)
	if isPromise(value) then
		return value
	end
	return Promise.new(function(resolve)
		resolve(value)
	end)
end

function Promise.reject(reason)
	return Promise.new(function(_, reject)
		reject(reason)
	end)
end

--- Calls fn(...) inside pcall and wraps the result or thrown error in a Promise.
function Promise.try(fn, ...)
	local args = { ... }
	local argc = select("#", ...)
	return Promise.new(function(resolve)
		resolve(fn(unpack(args, 1, argc)))
	end)
end

--- Returns a Promise that resolves after `seconds`.
--- Uses `schedulerFn(seconds, callback)` when provided, `task.delay` when running
--- under Roblox/Luau task scheduler, or resolves immediately as a sync fallback.
function Promise.delay(seconds, schedulerFn)
	local duration = seconds or 0
	if duration < 0 then
		duration = 0
	end

	return Promise.new(function(resolve, _, onCancel)
		local cancelled = false
		local handle = nil

		local function finish(elapsed)
			if cancelled then
				return
			end
			resolve(elapsed ~= nil and elapsed or duration)
		end

		onCancel(function()
			cancelled = true
			if type(handle) == "function" then
				pcall(handle)
			elseif type(handle) == "table" and type(handle.cancel) == "function" then
				pcall(handle.cancel, handle)
			elseif handle ~= nil and type(task) == "table" and type(task.cancel) == "function" then
				pcall(task.cancel, handle)
			end
		end)

		local sched = schedulerFn
		if not sched and type(task) == "table" and type(task.delay) == "function" then
			sched = task.delay
		end

		if sched then
			handle = sched(duration, finish)
		else
			finish(duration)
		end
	end)
end

--- Resolves with an array of results once every promise resolves, in
--- input order; rejects as soon as any one promise rejects.
function Promise.all(promises)
	local count = #promises
	if count == 0 then
		return Promise.resolve({})
	end

	local outer
	local shouldCancelOuter = false
	local function cancelOuter()
		if outer then
			outer:cancel()
		else
			shouldCancelOuter = true
		end
	end

	outer = Promise.new(function(resolve, reject, onCancel)
		local results = {}
		local remaining = count
		local settled = false
		local branches = {}

		local function cancelBranches(skipIndex)
			for idx, branch in ipairs(branches) do
				if idx ~= skipIndex then
					branch:cancel()
				end
			end
		end

		onCancel(function()
			settled = true
			cancelBranches(nil)
		end)

		for i = 1, count do
			local branch = Promise.resolve(promises[i]):andThen(function(value)
				if settled then
					return
				end
				results[i] = value
				remaining = remaining - 1
				if remaining == 0 then
					settled = true
					resolve(results)
				end
			end, function(reason)
				if settled then
					return
				end
				settled = true
				cancelBranches(i)
				reject(reason)
			end)
			branches[i] = branch
			branch:onCancel(function()
				if not settled then
					settled = true
					cancelBranches(i)
					cancelOuter()
				end
			end)
			if settled then
				branch:cancel()
			end
		end
	end)

	if shouldCancelOuter then
		outer:cancel()
	end
	return outer
end

--- Settles as soon as the first promise in `promises` resolves or rejects.
function Promise.race(promises)
	local count = #promises
	if count == 0 then
		return Promise.new(function() end)
	end

	local outer
	local shouldCancelOuter = false
	local function cancelOuter()
		if outer then
			outer:cancel()
		else
			shouldCancelOuter = true
		end
	end

	outer = Promise.new(function(resolve, reject, onCancel)
		local active = count
		local settled = false
		local branches = {}

		local function cancelOthers(winnerIdx)
			for idx, branch in ipairs(branches) do
				if idx ~= winnerIdx then
					branch:cancel()
				end
			end
		end

		onCancel(function()
			settled = true
			cancelOthers(nil)
		end)

		for i = 1, count do
			local branch = Promise.resolve(promises[i]):andThen(function(value)
				if settled then
					return
				end
				settled = true
				cancelOthers(i)
				resolve(value)
			end, function(reason)
				if settled then
					return
				end
				settled = true
				cancelOthers(i)
				reject(reason)
			end)
			branches[i] = branch
			branch:onCancel(function()
				if not settled then
					active = active - 1
					if active == 0 then
						settled = true
						cancelOuter()
					end
				end
			end)
			if settled then
				branch:cancel()
			end
		end
	end)

	if shouldCancelOuter then
		outer:cancel()
	end
	return outer
end

--- Resolves with an array of outcome records ({ status, value | reason })
--- in input order once every promise in `promises` has settled.
function Promise.allSettled(promises)
	local count = #promises
	if count == 0 then
		return Promise.resolve({})
	end

	return Promise.new(function(resolve, _, onCancel)
		local results = {}
		local remaining = count
		local outerCancelled = false
		local branches = {}

		onCancel(function()
			outerCancelled = true
			for _, branch in ipairs(branches) do
				branch:cancel()
			end
		end)

		local function finishOne()
			remaining = remaining - 1
			if remaining == 0 and not outerCancelled then
				resolve(results)
			end
		end

		for i = 1, count do
			local branch = Promise.resolve(promises[i]):andThen(function(value)
				results[i] = { status = RESOLVED, value = value }
				finishOne()
			end, function(reason)
				results[i] = { status = REJECTED, reason = reason }
				finishOne()
			end)
			branches[i] = branch
			branch:onCancel(function()
				if not outerCancelled then
					results[i] = { status = CANCELLED }
					finishOne()
				end
			end)
			if outerCancelled then
				branch:cancel()
			end
		end
	end)
end

--- Resolves with the first fulfilled value; rejects with an AggregateError
--- table of all rejection reasons if every promise rejects.
function Promise.any(promises)
	local count = #promises
	if count == 0 then
		return Promise.reject(makeAggregateError({}))
	end

	local outer
	local shouldCancelOuter = false
	local function cancelOuter()
		if outer then
			outer:cancel()
		else
			shouldCancelOuter = true
		end
	end

	outer = Promise.new(function(resolve, reject, onCancel)
		local errors = {}
		local remaining = count
		local rejectedCount = 0
		local settled = false
		local branches = {}

		local function cancelOthers(winnerIdx)
			for idx, branch in ipairs(branches) do
				if idx ~= winnerIdx then
					branch:cancel()
				end
			end
		end

		onCancel(function()
			settled = true
			cancelOthers(nil)
		end)

		local function checkAllDone()
			remaining = remaining - 1
			if remaining == 0 and not settled then
				settled = true
				if rejectedCount == 0 then
					cancelOuter()
				else
					reject(makeAggregateError(errors))
				end
			end
		end

		for i = 1, count do
			local branch = Promise.resolve(promises[i]):andThen(function(value)
				if settled then
					return
				end
				settled = true
				cancelOthers(i)
				resolve(value)
			end, function(reason)
				if settled then
					return
				end
				errors[i] = reason
				rejectedCount = rejectedCount + 1
				checkAllDone()
			end)
			branches[i] = branch
			branch:onCancel(function()
				if not settled then
					errors[i] = CANCELLED
					checkAllDone()
				end
			end)
			if settled then
				branch:cancel()
			end
		end
	end)

	if shouldCancelOuter then
		outer:cancel()
	end
	return outer
end

return Promise
