# luau-promise-lite

A minimal Promise: `resolve`/`reject`, `andThen`/`catch`/`finally`,
`Promise.all`.

## Overview

```lua
local Promise = require(path.to.Promise)

Promise.new(function(resolve, reject)
	local success, result = pcall(someRiskyThing)
	if success then resolve(result) else reject(result) end
end)
	:andThen(function(value)
		return value * 2
	end)
	:catch(function(reason)
		warn("failed:", reason)
	end)
```

- `andThen` chains, transforms values, and flattens a returned promise
  (return a `Promise` from a handler and the chain waits on it instead of
  resolving with the promise object itself).
- An error thrown inside `andThen`/executor is caught and turned into a
  rejection, so it propagates to the next `catch` instead of crashing.
- `finally(fn)` runs `fn` regardless of outcome and doesn't change the
  result -- a resolved value passes through, a rejection keeps propagating.
- `Promise.all(promises)` resolves with results in input order once every
  promise resolves, or rejects as soon as any one does.

## On Roblox vs. this repo's test suite

Real Promises defer `.then`-style callbacks to a microtask so they never
run synchronously, even for an already-settled promise -- this avoids the
class of bugs where a callback sometimes runs synchronously and sometimes
asynchronously depending on timing ("Zalgo"). This library uses
`task.defer` for that on Roblox, and falls back to a direct call outside
it, since there's no scheduler to defer onto there -- which is exactly the
environment this repo's `test.lua` runs under, so its assertions run
deterministically and synchronously by design.

## License

MIT, see `LICENSE`.
