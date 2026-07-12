-- No `task` global here, so callbacks run synchronously (documented
-- fallback) -- deterministic and fine for these assertions.
-- Runnable under lua5.1 or luau: lua5.1 test.lua
local Promise = require("Promise")

local function test_resolve_and_andthen()
	local received
	Promise.new(function(resolve)
		resolve(42)
	end):andThen(function(value)
		received = value
	end)
	assert(received == 42)
end

local function test_reject_and_catch()
	local received
	Promise.new(function(_, reject)
		reject("boom")
	end):catch(function(reason)
		received = reason
	end)
	assert(received == "boom")
end

local function test_error_in_executor_rejects()
	local received
	Promise.new(function()
		error("thrown during executor", 0)
	end):catch(function(reason)
		received = reason
	end)
	assert(received == "thrown during executor")
end

local function test_chaining_transforms_value()
	local received
	Promise.resolve(2)
		:andThen(function(v) return v * 10 end)
		:andThen(function(v) return v + 1 end)
		:andThen(function(v) received = v end)
	assert(received == 21)
end

local function test_rejection_skips_andthen_until_catch()
	local ranResolveHandler = false
	local received
	Promise.reject("nope")
		:andThen(function() ranResolveHandler = true end)
		:andThen(function() ranResolveHandler = true end)
		:catch(function(reason) received = reason end)
	assert(ranResolveHandler == false, "expected onResolve handlers to be skipped after a rejection")
	assert(received == "nope")
end

local function test_error_thrown_in_andthen_propagates_to_catch()
	local received
	Promise.resolve(1)
		:andThen(function() error("inside andThen", 0) end)
		:catch(function(reason) received = reason end)
	assert(received == "inside andThen")
end

local function test_assimilates_a_returned_promise()
	local received
	Promise.resolve(1)
		:andThen(function()
			return Promise.new(function(resolve)
				resolve("from inner promise")
			end)
		end)
		:andThen(function(value) received = value end)
	assert(received == "from inner promise")
end

local function test_finally_runs_on_success_and_preserves_value()
	local finallyRan = false
	local received
	Promise.resolve("value")
		:finally(function() finallyRan = true end)
		:andThen(function(v) received = v end)
	assert(finallyRan == true)
	assert(received == "value", "expected finally to pass the resolved value through unchanged")
end

local function test_finally_runs_on_rejection_and_repropagates()
	local finallyRan = false
	local received
	Promise.reject("failed")
		:finally(function() finallyRan = true end)
		:catch(function(reason) received = reason end)
	assert(finallyRan == true)
	assert(received == "failed", "expected finally to re-raise the rejection for downstream catch")
end

local function test_promise_all_resolves_in_order()
	local received
	Promise.all({ Promise.resolve(1), Promise.resolve(2), Promise.resolve(3) }):andThen(function(results)
		received = results
	end)
	assert(#received == 3 and received[1] == 1 and received[2] == 2 and received[3] == 3)
end

local function test_promise_all_rejects_on_first_failure()
	local received
	Promise.all({ Promise.resolve(1), Promise.reject("bad"), Promise.resolve(3) }):catch(function(reason)
		received = reason
	end)
	assert(received == "bad")
end

local function test_promise_all_empty_resolves_immediately()
	local received
	Promise.all({}):andThen(function(results)
		received = results
	end)
	assert(type(received) == "table" and #received == 0)
end

local function test_get_status()
	local p1 = Promise.resolve(1)
	assert(p1:getStatus() == "Resolved")
	local p2 = Promise.reject("x")
	assert(p2:getStatus() == "Rejected")
end

test_resolve_and_andthen()
test_reject_and_catch()
test_error_in_executor_rejects()
test_chaining_transforms_value()
test_rejection_skips_andthen_until_catch()
test_error_thrown_in_andthen_propagates_to_catch()
test_assimilates_a_returned_promise()
test_finally_runs_on_success_and_preserves_value()
test_finally_runs_on_rejection_and_repropagates()
test_promise_all_resolves_in_order()
test_promise_all_rejects_on_first_failure()
test_promise_all_empty_resolves_immediately()
test_get_status()

print("ok")
