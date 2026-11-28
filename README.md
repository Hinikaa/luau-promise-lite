<div align="center">
  <img src="logo.png" alt="luau-promise-lite logo" width="110" />
  <h1>luau-promise-lite</h1>
  <p>A single-file Promise library for Luau, Lua 5.1, and LuaJIT with combinators, cancellation propagation, injectable delays, and unhandled rejection hooks.</p>

  <p>
    <a href="https://github.com/Hinikaa/luau-promise-lite/actions/workflows/ci.yml">
      <img src="https://github.com/Hinikaa/luau-promise-lite/actions/workflows/ci.yml/badge.svg" alt="CI" />
    </a>
    <a href="LICENSE">
      <img src="https://img.shields.io/github/license/Hinikaa/luau-promise-lite" alt="License" />
    </a>
    <img src="https://img.shields.io/badge/Lua-5.1%20%7C%20Luau-9ece6a" alt="Lua 5.1 | Luau" />
    <img src="https://img.shields.io/badge/deps-zero-blue" alt="Zero Dependencies" />
  </p>
</div>

![luau-promise-lite demo](demo.gif)

## What is luau-promise-lite?

`luau-promise-lite` is a compact (~690-line), dependency-free Promise implementation written to be valid **Lua 5.1**, **LuaJIT**, and **Luau** simultaneously. There is no build step, no Luau-only type syntax in executable code, and no Roblox-only hard requirement: on Roblox it schedules microtasks with `task.defer` and timers with `task.delay`, while in standalone Lua 5.1 / LuaJIT it falls back cleanly to synchronous execution or an injected scheduler function.

It covers the primitives you actually reach for in async Lua: `andThen`/`catch`/`finally` chaining with thenable assimilation, `Promise.all`, `Promise.race`, `Promise.allSettled`, `Promise.any`, `Promise.try`, `Promise.delay`, bidirectional cancellation propagation via `cancel()`/`onCancel`, and `Promise.onUnhandledRejection`.

## Install

`luau-promise-lite` is a single file. Drop [`Promise.lua`](Promise.lua) anywhere in your project and `require` it:

```sh
curl -fsSLO https://raw.githubusercontent.com/Hinikaa/luau-promise-lite/main/Promise.lua
```

To run the test suite locally (requires `lua5.1` and `luajit`):

```sh
git clone https://github.com/Hinikaa/luau-promise-lite.git
cd luau-promise-lite
make test
```

## Quick tour

### Chaining, error recovery, and `finally`

```lua
local Promise = require("Promise")

Promise.try(function(userId)
	return fetchProfile(userId)
end, 42)
	:andThen(function(profile)
		return Promise.delay(0.1):andThen(function()
			return profile.displayName
		end)
	end)
	:catch(function(err)
		return "guest (" .. tostring(err) .. ")"
	end)
	:finally(function()
		cleanupTempState()
	end)
	:andThen(print)
```

Returning a `Promise` (or any table with `:andThen`) from a handler flattens automatically. Any error thrown inside an executor, `Promise.try`, `andThen`, or `finally` turns into a rejection and flows to the next `:catch`.

### Combinators (`all`, `race`, `allSettled`, `any`)

```lua
-- Wait for all; rejects on the first failure and cancels remaining branches
Promise.all({ fetchA(), fetchB(), fetchC() }):andThen(function(results)
	print(results[1], results[2], results[3])
end)

-- Settle with whichever finishes first (resolve or reject)
Promise.race({ fetchFast(), Promise.delay(2):andThen(function() error("timeout", 0) end) })

-- Collect every outcome without short-circuiting
Promise.allSettled({ Promise.resolve(1), Promise.reject("boom") }):andThen(function(outcomes)
	-- outcomes[1] = { status = "Resolved", value = 1 }
	-- outcomes[2] = { status = "Rejected", reason = "boom" }
end)

-- Resolve on the first success; reject with AggregateError table if all fail
Promise.any({ fetchPrimary(), fetchMirror() })
```

### Cancellation & `onCancel`

```lua
local request = Promise.new(function(resolve, _, onCancel)
	local aborted = false
	onCancel(function()
		aborted = true
	end)
	startWork(function(result)
		if not aborted then
			resolve(result)
		end
	end)
end)

local derived = request:andThen(transform)
derived:cancel() -- cancels `derived`, and cancels `request` if no other consumers remain
```

### Injectable `Promise.delay` & unhandled rejections

```lua
-- Inject a custom timer scheduler (defaults to task.delay on Roblox, sync fallback otherwise)
local p = Promise.delay(0.5, function(seconds, done)
	return myEventLoop:after(seconds, done)
end)

-- Listen for rejections that have no downstream :catch / onReject handler
local disconnect = Promise.onUnhandledRejection(function(promise, reason)
	warn("Unhandled rejection:", reason)
end)
```

## API reference

### Constructors & utilities

| Function | Description |
|---|---|
| `Promise.new(executor)` | Creates a pending promise; calls `executor(resolve, reject, onCancel)` inside `pcall`. |
| `Promise.resolve(value)` | Returns `value` if already a `Promise`; otherwise resolves (or assimilates a thenable). |
| `Promise.reject(reason)` | Returns a promise immediately rejected with `reason`. |
| `Promise.try(fn, ...)` | Runs `fn(...)` under `pcall` (preserving `nil` varargs) and wraps the result or error. |
| `Promise.delay(seconds, schedulerFn)` | Resolves after `seconds` using `schedulerFn(seconds, cb)`, `task.delay`, or immediate sync fallback. |
| `Promise.onUnhandledRejection(fn)` | Registers `fn(promise, reason)` for unhandled rejections; returns an unsubscribe function. |
| `Promise.flushUnhandledRejections()` | Flushes pending unhandled rejection checks manually in environments without `task.defer`. |

### Combinators

| Function | Settles when | Outcome |
|---|---|---|
| `Promise.all(promises)` | All resolve, or first rejects/cancels | Resolves with ordered array of values; rejects on first error and cancels remaining unshared branches. |
| `Promise.race(promises)` | First settles (or all cancel) | Resolves/rejects with the first settled promise and cancels losers; stays pending if input is empty. |
| `Promise.allSettled(promises)` | Every input settles or cancels | Resolves with `{ status = "Resolved" \| "Rejected" \| "Cancelled", value \| reason }` entries. |
| `Promise.any(promises)` | First resolves, or all reject | Resolves with first fulfillment; rejects with an `AggregateError` array of reasons if all reject. |

### Instance methods & status constants

| Member | Description |
|---|---|
| `promise:andThen(onResolve, onReject)` | Attaches handlers and returns a chained child `Promise`. |
| `promise:catch(onReject)` | Shorthand for `promise:andThen(nil, onReject)`. |
| `promise:finally(fn)` | Runs `fn()` on resolve or reject (waiting if `fn()` returns a thenable) while preserving the outcome. |
| `promise:cancel()` | Cancels a pending promise, runs `onCancel` hooks, and propagates cancellation. |
| `promise:onCancel(fn)` | Registers a cancellation hook (runs immediately and returns `true` if already cancelled). |
| `promise:getStatus()` | Returns `"Pending"`, `"Resolved"`, `"Rejected"`, or `"Cancelled"`. |
| `Promise.Status` | Table of status strings: `Pending`, `Resolved`, `Rejected`, `Cancelled`. |

## What luau-promise-lite doesn't do

- **No coroutine yielding helpers (`:await()` / `Promise.promisify`).** Coroutine yielding semantics differ across Roblox's scheduler and plain Lua 5.1; `luau-promise-lite` sticks to callback chains and combinators so behavior stays identical everywhere.
- **No multi-value resolution tuples.** Promises resolve with a single value (wrap multiple values in a table if needed), avoiding `select("#", ...)` / `{...}` allocations on every chain step.
- **No `:timeout()`, `:tap()`, or `:retry()` convenience wrappers.** You can compose them in a few lines with `Promise.race`, `Promise.delay`, and `andThen`.
- **No async microtask queue outside Roblox.** When `task.defer` is absent (such as CLI `lua5.1` / `luajit`), callbacks run synchronously and unhandled rejection checks flush via `Promise.flushUnhandledRejections()` rather than spinning up a custom event loop.

## How it compares

| Feature | `luau-promise-lite` | `evaera/roblox-lua-promise` | Raw `pcall` + callbacks |
|---|---|---|---|
| Footprint | **1 file (~690 lines)** | Multi-module (~1,700+ lines) | Inline boilerplate |
| Lua 5.1 & LuaJIT compatible | **Yes** | No (Luau / Roblox `task` & types) | Yes |
| Roblox `task.defer` / `task.delay` | **Yes (auto-detected)** | Yes | Manual |
| Combinators (`all`, `race`, `allSettled`, `any`) | **Yes** | Yes (`all`, `race`, `allSettled`, `any`) | Manual |
| Consumer-tracked `cancel()` / `onCancel` | **Yes** | Yes | Manual |
| `onUnhandledRejection` hook | **Yes** | Yes | No |
| Coroutine `:await()` / `:timeout()` sugar | No | **Yes** | Manual |

## Under the hood

- **Zalgo prevention with zero scheduler lock-in:** When `task.defer` exists, settled callbacks always run on the next deferred cycle so call order never depends on whether a promise settled synchronously or asynchronously. Outside Roblox, `defer` invokes the callback directly so unit tests run deterministically with no event loop.
- **Two-step forward declarations:** Inside `Promise.new`, `local resolve, reject` are declared before assignment because `resolve` passes `reject` into `assimilate` and `reject` relies on shared upvalue state — Lua captures the variable slot, not its initial `nil`.
- **Bidirectional cancellation propagation:** Each `:andThen` registers a callback entry on its parent. Cancelling a child removes its entry; if a pending parent's consumer count drops to zero, the parent cancels itself too. Cancelling a parent cancels all pending downstream children, and cancelling a promise mid-assimilation cancels its inner `Promise` branch as well.
- **Leak-free unhandled rejection tracking:** Newly rejected promises register in a pending map keyed by promise identity; attaching any `:andThen`/`:catch` clears the entry immediately. When `task.defer` is present, a single microtask flush reports any remaining unhandled rejections once per promise.
- **Cross-dialect portability:** Uses `table.unpack or unpack`, avoids Luau-only type annotations and `continue`, and runs identically under `lua5.1`, `luajit`, and Luau.

## License

MIT — see [`LICENSE`](LICENSE).
