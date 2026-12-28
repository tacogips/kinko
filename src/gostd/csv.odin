package gostd

import "core:strings"

Csv_Error :: enum u8 { None, Bare_Quote, Quote, Out_Of_Memory }

// Newly appended fields are owned by the caller and use items' allocator.
csv_first_record :: proc(raw: string, items: ^[dynamic]string) -> (line, column: int, err: Csv_Error) {
	line = 1
	start := 0
	for start < len(raw) {
		if raw[start] == '\n' {
			start += 1
		} else if raw[start] == '\r' && start + 1 < len(raw) && raw[start + 1] == '\n' {
			start += 2
		} else {
			break
		}
		line += 1
	}
	end := len(raw)
	if end > start && raw[end - 1] == '\r' do end -= 1
	if start == end do return 0, 0, .None
	allocator := items.allocator
	if allocator.procedure == nil {
		if len(items^) != 0 do return 0, 0, .Out_Of_Memory
		allocator = context.allocator
	}
	initial := len(items^)
	success := false
	defer if !success {
		for field in items^[initial:] do delete(field, allocator)
		resize(items, initial)
	}
	row_start := start
	for {
		field := ""
		if start < end && raw[start] == '"' {
			start += 1
			quoted_start := start
			failure_column := start - row_start + 1
			stripped := 0
			finished := false
			for start < end {
				b := raw[start]
				start += 1
				failure_column = start - row_start + 1
				if b == '\n' {
					if start > quoted_start + 1 && raw[start - 2] == '\r' {
						stripped += 1
						failure_column -= 1
					}
					if start < end {
						line += 1
						row_start = start
						failure_column = 1
					}
				}
				if b != '"' do continue
				if start < end && raw[start] == '"' {
					stripped += 1
					start += 1
					failure_column += 1
					continue
				}
				if !csv_end(raw, start, end) && raw[start] != ',' {
					return line, start - row_start, .Quote
				}
				finished = true
				break
			}
			if !finished do return line, failure_column, .Quote
			bytes, alloc_err := make([]byte, start - 1 - quoted_start - stripped, allocator)
			if alloc_err != nil do return 0, 0, .Out_Of_Memory
			n := 0
			for pos := quoted_start; pos < start - 1; pos += 1 {
				if raw[pos] == '\r' && raw[pos + 1] == '\n' do continue
				bytes[n] = raw[pos]
				n += 1
				if raw[pos] == '"' do pos += 1
			}
			field = string(bytes)
		} else {
			field_start := start
			for !csv_end(raw, start, end) && raw[start] != ',' {
				if raw[start] == '"' do return line, start - row_start + 1, .Bare_Quote
				start += 1
			}
			copied, alloc_err := strings.clone(raw[field_start:start], allocator)
			if alloc_err != nil do return 0, 0, .Out_Of_Memory
			field = copied
		}
		if _, alloc_err := append(items, field); alloc_err != nil {
			delete(field, allocator)
			return 0, 0, .Out_Of_Memory
		}
		if csv_end(raw, start, end) do break
		start += 1
	}
	success = true
	return 0, 0, .None
}

@(private)
csv_end :: proc(raw: string, i, end: int) -> bool {
	return i == end || raw[i] == '\n' || (raw[i] == '\r' && i + 1 < end && raw[i + 1] == '\n')
}
