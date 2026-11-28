-- Comprehensive test suite for Promise.lua.
-- Runs cleanly under Lua 5.1, LuaJIT, and Luau (without Luau-only syntax).
-- Outside Roblox, `task` is nil so callbacks run synchronously unless mocked.

local Promise = require("Promise")

local suites = {}
local totalPassed = 0

local function suite(name, tests)
	table.insert(suites, { name = name, tests = tests })
end

local function makeDeferred()
	local res, rej
	local p = Promise.new(function(resolve, reject)
		res = resolve
		rej = reject
	end)
	return p, res, rej
end

-- 1. Core resolution, rejection & chaining
suite("core & chaining", {
	resolve_and_andthen = function()
		local received
		Promise.new(function(resolve)
			resolve(42)
		end):andThen(function(value)
			received = value
		end)
		assert(received == 42)
	end,

	reject_and_catch = function()
		local received
		Promise.new(function(_, reject)
			reject("boom")
		end):catch(function(reason)
			received = reason
		end)
		assert(received == "boom")
	end,

	error_in_executor_rejects = function()
		local received
		Promise.new(function()
			error("thrown during executor", 0)
		end):catch(function(reason)
			received = reason
		end)
		assert(received == "thrown during executor")
	end,

	chaining_transforms_value = function()
		local received
		Promise.resolve(2)
			:andThen(function(v) return v * 10 end)
			:andThen(function(v) return v + 1 end)
			:andThen(function(v) received = v end)
		assert(received == 21)
	end,

	rejection_skips_andthen_until_catch = function()
		local ranResolveHandler = false
		local received
		Promise.reject("nope")
			:andThen(function() ranResolveHandler = true end)
			:andThen(function() ranResolveHandler = true end)
			:catch(function(reason) received = reason end)
		assert(ranResolveHandler == false, "expected onResolve handlers to be skipped")
		assert(received == "nope")
	end,

	catch_recovers_chain = function()
		local received
		Promise.reject("bad")
			:catch(function(reason) return "recovered:" .. reason end)
			:andThen(function(v) received = v end)
		assert(received == "recovered:bad")
	end,

	error_thrown_in_andthen_propagates_to_catch = function()
		local received
		Promise.resolve(1)
			:andThen(function() error("inside andThen", 0) end)
			:catch(function(reason) received = reason end)
		assert(received == "inside andThen")
	end,

	assimilates_returned_promise = function()
		local received
		Promise.resolve(1)
			:andThen(function()
				return Promise.new(function(resolve)
					resolve("from inner promise")
				end)
			end)
			:andThen(function(value) received = value end)
		assert(received == "from inner promise")
	end,

	assimilates_foreign_thenable = function()
		local received
		local thenable = {
			andThen = function(_, onResolve)
				onResolve("foreign")
			end,
		}
		Promise.resolve(thenable):andThen(function(v)
			received = v
		end)
		assert(received == "foreign")
	end,

	self_resolution_rejects = function()
		local p, resolve
		local err
		p = Promise.new(function(res)
			resolve = res
		end)
		p:catch(function(reason)
			err = reason
		end)
		resolve(p)
		assert(p:getStatus() == "Rejected")
		assert(type(err) == "string")
	end,

	finally_runs_on_success_and_preserves_value = function()
		local finallyRan = false
		local received
		Promise.resolve("value")
			:finally(function() finallyRan = true end)
			:andThen(function(v) received = v end)
		assert(finallyRan == true)
		assert(received == "value")
	end,

	finally_runs_on_rejection_and_repropagates = function()
		local finallyRan = false
		local received
		Promise.reject("failed")
			:finally(function() finallyRan = true end)
			:catch(function(reason) received = reason end)
		assert(finallyRan == true)
		assert(received == "failed")
	end,

	finally_waits_for_returned_promise = function()
		local p, resolveWait = makeDeferred()
		local done = false
		Promise.resolve("ok")
			:finally(function() return p end)
			:andThen(function(v) done = v end)
		assert(done == false)
		resolveWait("ignored")
		assert(done == "ok")
	end,

	finally_error_overrides_outcome = function()
		local err1, err2
		Promise.resolve("ok")
			:finally(function() error("finally boom", 0) end)
			:catch(function(r) err1 = r end)
		Promise.reject("orig")
			:finally(function() error("finally override", 0) end)
			:catch(function(r) err2 = r end)
		assert(err1 == "finally boom")
		assert(err2 == "finally override")
	end,

	get_status_and_constants = function()
		local pPending = Promise.new(function() end)
		assert(pPending:getStatus() == Promise.Status.Pending)
		assert(Promise.resolve(1):getStatus() == Promise.Status.Resolved)
		local pRejected = Promise.reject("x")
		assert(pRejected:getStatus() == Promise.Status.Rejected)
		pRejected:catch(function() end)
	end,
})

-- 2. Promise.all
suite("Promise.all", {
	resolves_in_order = function()
		local received
		Promise.all({ Promise.resolve(1), Promise.resolve(2), Promise.resolve(3) })
			:andThen(function(results) received = results end)
		assert(#received == 3 and received[1] == 1 and received[2] == 2 and received[3] == 3)
	end,

	resolves_async_out_of_order_in_input_order = function()
		local p1, res1 = makeDeferred()
		local p2, res2 = makeDeferred()
		local received
		Promise.all({ p1, p2 }):andThen(function(r) received = r end)
		res2("second")
		assert(received == nil)
		res1("first")
		assert(received[1] == "first" and received[2] == "second")
	end,

	rejects_on_first_failure_and_cancels_remaining = function()
		local slowCancelled = false
		local slow = Promise.new(function(_, _, onCancel)
			onCancel(function() slowCancelled = true end)
		end)
		local received
		Promise.all({ slow, Promise.reject("bad") }):catch(function(reason)
			received = reason
		end)
		assert(received == "bad")
		assert(slowCancelled == true)
	end,

	empty_resolves_immediately = function()
		local received
		Promise.all({}):andThen(function(results) received = results end)
		assert(type(received) == "table" and #received == 0)
	end,

	accepts_plain_values_and_nil_results = function()
		local received
		Promise.all({ "a", Promise.resolve(nil), 3 }):andThen(function(r) received = r end)
		assert(received[1] == "a" and received[2] == nil and received[3] == 3)
	end,

	cancels_when_input_cancels_or_outer_cancels = function()
		local cancelled = Promise.new(function() end)
		cancelled:cancel()
		local a1 = Promise.all({ cancelled, Promise.resolve(1) })
		assert(a1:getStatus() == "Cancelled")

		local p1Cancelled, p2Cancelled = false, false
		local p1 = Promise.new(function(_, _, onCancel) onCancel(function() p1Cancelled = true end) end)
		local p2 = Promise.new(function(_, _, onCancel) onCancel(function() p2Cancelled = true end) end)
		local a2 = Promise.all({ p1, p2 })
		a2:cancel()
		assert(a2:getStatus() == "Cancelled")
		assert(p1Cancelled and p2Cancelled)
	end,
})

-- 3. Promise.race
suite("Promise.race", {
	first_resolved_wins_and_cancels_loser = function()
		local p1, res1 = makeDeferred()
		local loserCancelled = false
		local p2 = Promise.new(function(_, _, onCancel)
			onCancel(function() loserCancelled = true end)
		end)
		local winner
		Promise.race({ p1, p2 }):andThen(function(v) winner = v end)
		res1("fast")
		assert(winner == "fast")
		assert(loserCancelled == true)
	end,

	first_rejected_wins = function()
		local p1, _, rej1 = makeDeferred()
		local p2 = Promise.new(function() end)
		local err
		Promise.race({ p1, p2 }):catch(function(reason) err = reason end)
		rej1("boom")
		assert(err == "boom")
	end,

	empty_stays_pending = function()
		local p = Promise.race({})
		assert(p:getStatus() == "Pending")
	end,

	cancels_only_when_all_inputs_cancel = function()
		local p1 = Promise.new(function() end)
		local p2, res2 = makeDeferred()
		local raceP = Promise.race({ p1, p2 })
		local got
		raceP:andThen(function(v) got = v end)
		p1:cancel()
		assert(raceP:getStatus() == "Pending")
		res2("survivor")
		assert(got == "survivor")

		local a = Promise.new(function() end)
		local b = Promise.new(function() end)
		local r2 = Promise.race({ a, b })
		a:cancel()
		b:cancel()
		assert(r2:getStatus() == "Cancelled")
	end,
})

-- 4. Promise.allSettled
suite("Promise.allSettled", {
	collects_mixed_outcomes_in_order = function()
		local pCancel = Promise.new(function() end)
		local pDelay, resDelay = makeDeferred()
		local results
		Promise.allSettled({
			Promise.resolve(10),
			Promise.reject("err"),
			pCancel,
			pDelay,
			"plain",
		}):andThen(function(r) results = r end)

		pCancel:cancel()
		assert(results == nil)
		resDelay(40)

		assert(#results == 5)
		assert(results[1].status == "Resolved" and results[1].value == 10)
		assert(results[2].status == "Rejected" and results[2].reason == "err")
		assert(results[3].status == "Cancelled")
		assert(results[4].status == "Resolved" and results[4].value == 40)
		assert(results[5].status == "Resolved" and results[5].value == "plain")
	end,

	empty_resolves_immediately = function()
		local results
		Promise.allSettled({}):andThen(function(r) results = r end)
		assert(type(results) == "table" and #results == 0)
	end,
})

-- 5. Promise.any
suite("Promise.any", {
	resolves_with_first_fulfilled_ignoring_rejections = function()
		local slowCancelled = false
		local slow = Promise.new(function(_, _, onCancel)
			onCancel(function() slowCancelled = true end)
		end)
		local pWin, resWin = makeDeferred()
		local got
		Promise.any({
			Promise.reject("e1"),
			pWin,
			slow,
		}):andThen(function(v) got = v end)
		assert(got == nil)
		resWin("ok")
		assert(got == "ok")
		assert(slowCancelled == true)
	end,

	rejects_with_aggregate_errors_when_all_reject = function()
		local err
		Promise.any({
			Promise.reject("first"),
			Promise.reject("second"),
		}):catch(function(reason) err = reason end)
		assert(type(err) == "table")
		assert(err[1] == "first" and err[2] == "second" and #err == 2)
		assert(tostring(err):find("AggregateError", 1, true) ~= nil)
	end,

	empty_rejects_immediately = function()
		local err
		Promise.any({}):catch(function(reason) err = reason end)
		assert(type(err) == "table" and #err == 0)
	end,
})

-- 6. Promise.try & Promise.delay
suite("Promise.try & delay", {
	try_resolves_and_preserves_varargs = function()
		local received
		Promise.try(function(a, b, c)
			assert(b == nil)
			return a + c
		end, 10, nil, 5):andThen(function(v) received = v end)
		assert(received == 15)
	end,

	try_catches_errors_as_rejections = function()
		local received
		Promise.try(function()
			error("sync boom", 0)
		end):catch(function(reason) received = reason end)
		assert(received == "sync boom")
	end,

	try_assimilates_returned_promise = function()
		local p, res = makeDeferred()
		local received
		Promise.try(function() return p end):andThen(function(v) received = v end)
		assert(received == nil)
		res("nested")
		assert(received == "nested")
	end,

	delay_sync_fallback_without_task = function()
		local got
		Promise.delay(0.25):andThen(function(elapsed) got = elapsed end)
		assert(got == 0.25)
	end,

	delay_with_mock_scheduler_and_cancel = function()
		local scheduled = {}
		local handleCancelled = false
		local function mockScheduler(secs, cb)
			table.insert(scheduled, { secs = secs, cb = cb })
			return function()
				handleCancelled = true
			end
		end

		local got
		local p1 = Promise.delay(1.5, mockScheduler):andThen(function(elapsed) got = elapsed end)
		assert(p1:getStatus() == "Pending")
		assert(scheduled[1].secs == 1.5)
		scheduled[1].cb(1.52)
		assert(got == 1.52)

		local p2 = Promise.delay(5, mockScheduler)
		p2:cancel()
		assert(p2:getStatus() == "Cancelled")
		assert(handleCancelled == true)
		scheduled[2].cb(5) -- late timer firing must be ignored
		assert(p2:getStatus() == "Cancelled")
	end,

	delay_uses_task_delay_when_present = function()
		local cancelledHandle = nil
		local fired = nil
		_G.task = {
			defer = function(fn, ...)
				fn(...)
			end,
			delay = function(secs, cb)
				fired = { secs = secs, cb = cb }
				return "thread-1"
			end,
			cancel = function(handle)
				cancelledHandle = handle
			end,
		}
		local ok, err = pcall(function()
			local got
			local p1 = Promise.delay(0.5):andThen(function(dt) got = dt end)
			assert(p1:getStatus() == "Pending")
			assert(fired.secs == 0.5)
			fired.cb(0.51)
			assert(got == 0.51)

			local p2 = Promise.delay(2)
			p2:cancel()
			assert(cancelledHandle == "thread-1")
		end)
		_G.task = nil
		assert(ok, err)
	end,
})

-- 7. Cancellation propagation & onCancel
suite("cancellation", {
	on_cancel_hook_and_idempotency = function()
		local count = 0
		local p = Promise.new(function(_, _, onCancel)
			onCancel(function() count = count + 1 end)
		end)
		p:cancel()
		p:cancel()
		assert(p:getStatus() == "Cancelled")
		assert(count == 1)

		local lateHookRan = false
		local already = p:onCancel(function() lateHookRan = true end)
		assert(already == true and lateHookRan == true)

		local resolved = Promise.resolve("done")
		resolved:cancel()
		assert(resolved:getStatus() == "Resolved")
	end,

	upward_propagation_stops_when_sibling_exists = function()
		local rootCancelled = false
		local root = Promise.new(function(_, _, onCancel)
			onCancel(function() rootCancelled = true end)
		end)

		local branchA = root:andThen(function(v) return v end)
		local branchB = root:andThen(function(v) return v end)

		branchA:cancel()
		assert(branchA:getStatus() == "Cancelled")
		assert(root:getStatus() == "Pending")
		assert(rootCancelled == false)

		branchB:cancel()
		assert(branchB:getStatus() == "Cancelled")
		assert(root:getStatus() == "Cancelled")
		assert(rootCancelled == true)
	end,

	downward_propagation_through_chain = function()
		local root = Promise.new(function() end)
		local ranThen, ranCatch = false, false
		local child = root
			:andThen(function() ranThen = true end)
			:catch(function() ranCatch = true end)

		root:cancel()
		assert(root:getStatus() == "Cancelled")
		assert(child:getStatus() == "Cancelled")
		assert(ranThen == false and ranCatch == false)

		local chainedAfterCancel = root:andThen(function() ranThen = true end)
		assert(chainedAfterCancel:getStatus() == "Cancelled")
		assert(ranThen == false)
	end,

	cancels_assimilated_inner_promise = function()
		local innerCancelled = false
		local inner = Promise.new(function(_, _, onCancel)
			onCancel(function() innerCancelled = true end)
		end)
		local outer = Promise.resolve(1):andThen(function()
			return inner
		end)
		outer:cancel()
		assert(outer:getStatus() == "Cancelled")
		assert(inner:getStatus() == "Cancelled")
		assert(innerCancelled == true)
	end,
})

-- 8. Unhandled rejection hook
suite("unhandled rejections", {
	fires_for_unhandled_and_respects_unsubscribe = function()
		Promise.flushUnhandledRejections()
		local seen = {}
		local unsub = Promise.onUnhandledRejection(function(p, reason)
			table.insert(seen, { p = p, reason = reason })
		end)

		local pBad = Promise.reject("orphaned")
		Promise.reject("caught"):catch(function() end)
		local pCancelled = Promise.new(function() end)
		pCancelled:cancel()

		Promise.flushUnhandledRejections()
		assert(#seen == 1)
		assert(seen[1].p == pBad and seen[1].reason == "orphaned")

		-- Flushing again does not double-report
		Promise.flushUnhandledRejections()
		assert(#seen == 1)

		unsub()
		Promise.reject("after-unsub")
		Promise.flushUnhandledRejections()
		assert(#seen == 1)
	end,

	fires_automatically_with_task_defer = function()
		local queue = {}
		_G.task = {
			defer = function(fn, ...)
				local args = { ... }
				local argc = select("#", ...)
				local unpack = table.unpack or unpack
				table.insert(queue, function()
					fn(unpack(args, 1, argc))
				end)
			end,
		}
		local ok, err = pcall(function()
			local seen = {}
			local unsub = Promise.onUnhandledRejection(function(_, reason)
				table.insert(seen, reason)
			end)

			-- Handled across a passthrough andThen -> must NOT fire
			Promise.reject("handled-later")
				:andThen(function(v) return v end)
				:catch(function() end)

			-- Unhandled -> MUST fire once queue drains
			Promise.reject("unhandled-async")

			while #queue > 0 do
				local job = table.remove(queue, 1)
				job()
			end
			unsub()

			assert(#seen == 1 and seen[1] == "unhandled-async")
		end)
		_G.task = nil
		assert(ok, err)
	end,

	faulty_listener_does_not_block_others = function()
		Promise.flushUnhandledRejections()
		local secondSaw
		local u1 = Promise.onUnhandledRejection(function()
			error("bad listener", 0)
		end)
		local u2 = Promise.onUnhandledRejection(function(_, reason)
			secondSaw = reason
		end)
		Promise.reject("isolated")
		Promise.flushUnhandledRejections()
		u1()
		u2()
		assert(secondSaw == "isolated")
	end,
})

for _, s in ipairs(suites) do
	local count = 0
	for name, fn in pairs(s.tests) do
		local ok, err = pcall(fn)
		if not ok then
			error(string.format("[%s :: %s] %s", s.name, name, tostring(err)), 0)
		end
		count = count + 1
		totalPassed = totalPassed + 1
	end
	print(string.format("  [PASS] %-24s (%d tests)", s.name, count))
end

print(string.format("ok (%d tests passed)", totalPassed))
