.PHONY: test

test:
	lua5.1 test.lua
	luajit test.lua
