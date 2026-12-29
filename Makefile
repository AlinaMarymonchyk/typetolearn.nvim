.PHONY: test lint format demo

test:
	nvim --headless --noplugin -u tests/minimal_init.lua \
		-c "PlenaryBustedDirectory tests/ {minimal_init = 'tests/minimal_init.lua', sequential = true}"

lint:
	stylua --check lua plugin tests demo

format:
	stylua lua plugin tests demo

demo:
	vhs demo/demo.tape
