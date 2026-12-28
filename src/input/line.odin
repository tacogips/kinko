package input

import "core:crypto"
import "core:strings"

import "../app"
import "../fault"
import "../secret"

// Owns buffered input and any deferred read error. Do not copy after use.
Line_Reader :: struct {
	input: ^app.Input,
	data: [4096]byte,
	start, end: int,
	pending: fault.Error,
}

line_reader_destroy :: proc(r: ^Line_Reader) {
	wipe(r.data[:])
	fault.destroy(&r.pending)
	r^ = {}
}

// Replaces out with the line including its newline, or the partial line on a read error.
read_line :: proc(r: ^Line_Reader, out: ^secret.Secret) -> fault.Error {
	truncate(out, 0)
	for {
		if r.start == r.end {
			if r.pending.kind != .None {
				err := r.pending
				r.pending = {}
				return err
			}
			r.start = 0
			r.end, r.pending = app.read(r.input, r.data[:])
			if r.end == 0 {
				if r.pending.kind != .None do continue
				return end_of_input()
			}
		}
		available := r.data[r.start:r.end]
		lf := strings.index_byte(string(available), '\n')
		part := available[:lf + 1] if lf >= 0 else available
		if secret.add(out, part) != nil {
			truncate(out, 0)
			return fault.out_of_memory()
		}
		r.start += len(part)
		wipe(part)
		if lf >= 0 do return {}
	}
}

@(private)
end_of_input :: proc() -> fault.Error {
	return fault.fixed(1, "EOF", .End_Of_Input)
}

@(private)
wipe :: proc(bytes: []byte) {
	if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
}

@(private)
truncate :: proc(value: ^secret.Secret, used: int) {
	assert(value.allocator.procedure != nil)
	wipe(value.data[used:value.used])
	value.used = used
}

@(private)
move_secret :: proc(dst, src: ^secret.Secret) {
	secret.destroy(dst)
	dst^ = src^
	src^ = {}
}
