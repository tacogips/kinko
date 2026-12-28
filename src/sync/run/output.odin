package run

import "core:mem"
import "../../app"
import "../../fault"
import "../../gostd"

@(private)
Output_Buffer :: struct {
	bytes: [dynamic]byte,
	err: mem.Allocator_Error,
}

@(private)
buffer_output :: proc(b: ^Output_Buffer, a: mem.Allocator) -> gostd.Json_Out {
	b.bytes.allocator = a
	return {
		sink_data = b,
		sink = proc(data: rawptr, bytes: []byte) {
			b := cast(^Output_Buffer)data
			if b.err == nil { _, b.err = append(&b.bytes, ..bytes) }
		},
	}
}

@(private)
write_buffer :: proc(dst: ^app.Output, b: ^Output_Buffer) -> fault.Error {
	if b.err != nil do return fault.out_of_memory()
	return app.write(dst, b.bytes[:])
}
