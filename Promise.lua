-- Minimal Promise: resolve/reject, andThen/catch/finally, Promise.all.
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

local function defer(fn, ...)
	if task then
		task.defer(fn, ...)
	else
		fn(...)
	end
end

local function isThenable(value)
	return type(value) == "table" and type(value.andThen) == "function"
end

function Promise.new(executor)
	local self = setmetatable({ _status = PENDING, _value = nil, _callbacks = {} }, Promise)

	-- two-step forward declaration: resolve's body references reject, and
	-- vice versa, before both are assigned. Lua closures capture the
	-- variable (upvalue), not its value at definition time, so this only
	-- works if both locals already exist before either function body runs.
	local resolve, reject

	resolve = function(value)
		if self._status ~= PENDING then
			return
		end
		if isThenable(value) then
			value:andThen(resolve, reject)
			return
		end
		self._status = RESOLVED
		self._value = value
		self:_flush()
	end

	reject = function(reason)
		if self._status ~= PENDING then
			return
		end
		self._status = REJECTED
		self._value = reason
		self:_flush()
	end

	local ok, err = pcall(executor, resolve, reject)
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

function Promise:_runCallback(cb)
	defer(function()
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
			result:andThen(cb.resolve, cb.reject)
		else
			cb.resolve(result)
		end
	end)
end

function Promise:andThen(onResolve, onReject)
	return Promise.new(function(resolve, reject)
		local cb = { onResolve = onResolve, onReject = onReject, resolve = resolve, reject = reject }
		if self._status == PENDING then
			table.insert(self._callbacks, cb)
		else
			self:_runCallback(cb)
		end
	end)
end

function Promise:catch(onReject)
	return self:andThen(nil, onReject)
end

--- fn runs whether the promise resolves or rejects, and doesn't change
--- the outcome -- a resolved value passes through, a rejection re-raises
--- so it keeps propagating to any further :catch downstream.
function Promise:finally(fn)
	return self:andThen(function(value)
		fn()
		return value
	end, function(reason)
		fn()
		error(reason, 0)
	end)
end

function Promise:getStatus()
	return self._status
end

function Promise.resolve(value)
	if isThenable(value) then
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

--- Resolves with an array of results once every promise resolves, in
--- input order; rejects as soon as any one promise rejects.
function Promise.all(promises)
	return Promise.new(function(resolve, reject)
		local results = {}
		local remaining = #promises
		if remaining == 0 then
			resolve(results)
			return
		end
		for i, p in ipairs(promises) do
			p:andThen(function(value)
				results[i] = value
				remaining = remaining - 1
				if remaining == 0 then
					resolve(results)
				end
			end, reject)
		end
	end)
end

return Promise
