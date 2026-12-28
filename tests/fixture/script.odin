package fixture

import "core:io"

import "../../src/app"

Script :: struct {
	bytes: string,
	chunk: int,
	hook: proc(ctx: rawptr),
	hook_ctx: rawptr,
	used: int,
	fired: bool,
}

script_input :: proc(s: ^Script, in_: ^app.Input) {
	app.destroy_input(in_)
	in_.stream = {script_read, s}
}

@(private)
script_read :: proc(data: rawptr, mode: io.Stream_Mode, bytes: []byte, offset: i64, whence: io.Seek_From) -> (i64, io.Error) {
	s := (^Script)(data)
	if mode == .Query do return i64(io.Stream_Mode_Set{.Read, .Query}), nil
	if mode != .Read do return 0, .Unsupported
	if !s.fired {
		s.fired = true
		if s.hook != nil do s.hook(s.hook_ctx)
	}
	if s.used >= len(s.bytes) do return 0, .EOF
	count := min(len(bytes), len(s.bytes) - s.used)
	if s.chunk > 0 do count = min(count, s.chunk)
	copy(bytes[:count], s.bytes[s.used:s.used + count])
	s.used += count
	return i64(count), nil
}
