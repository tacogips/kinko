package gostd

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"

Json_Kind :: enum u8 { Null, Bool, Number, String, Array, Object }
Json_Member :: struct { name: string, value: Json_Value }
Json_Value :: struct {
	kind: Json_Kind,
	raw, text: string,
	items: []Json_Value,
	members: []Json_Member,
}
Json_Document :: struct {
	root: Json_Value,
	used: int,
	allocator: mem.Allocator,
	blocks: ^Json_Block,
}
Json_Error_Kind :: enum u8 { None, Syntax, Type, Out_Of_Memory }
Json_Error :: struct {
	kind: Json_Error_Kind,
	text: string,
	allocator: mem.Allocator,
}

@(private)
Json_Block :: struct {
	previous: ^Json_Block,
	size, used: int,
}

@(private)
Json_Frame :: struct {
	start, first: int,
	state: Json_State,
	key: string,
}

@(private)
Json_State :: enum u8 {
	Array_First, Array_Value, Array_After,
	Object_First, Object_Key, Object_Colon, Object_Value, Object_After,
}

@(private)
Json_Borrow :: enum u8 { None, ASCII, UTF8 }

@(private)
Json_Parser :: struct {
	input: string,
	i: int,
	doc: ^Json_Document,
	borrow: Json_Borrow,
	levels, depth: int,
	// Open frames share two stacks. Each frame owns the suffix from its first index.
	items: [dynamic]Json_Value,
	members: [dynamic]Json_Member,
}

json_destroy :: proc(doc: ^Json_Document) {
	for doc.blocks != nil {
		block := doc.blocks
		doc.blocks = block.previous
		size := block.size
		crypto.zero_explicit(cast(^byte)block, size)
		mem.free_with_size(block, size, doc.allocator)
	}
	doc^ = {}
}

json_error_destroy :: proc(e: ^Json_Error) {
	if e.allocator.procedure != nil do delete(e.text, e.allocator)
	e^ = {}
}

@(private)
json_oom :: proc() -> Json_Error {
	return {.Out_Of_Memory, "out of memory", {}}
}

@(private)
json_end :: proc() -> Json_Error {
	return {.Syntax, "unexpected end of JSON input", {}}
}

@(private)
json_alloc :: proc(doc: ^Json_Document, $T: typeid, n: int) -> ([]T, bool) {
	if n == 0 do return nil, true
	#assert(align_of(T) <= align_of(Json_Block))
	if n > (max(int) - size_of(Json_Block)) / size_of(T) do return nil, false
	count := n * size_of(T)
	block := doc.blocks
	start := 0
	if block != nil {
		padding := -block.used & (align_of(T) - 1)
		if count <= block.size - block.used - padding do start = block.used + padding
	}
	if start == 0 {
		start = size_of(Json_Block)
		// A scalar document needs only one exact allocation. Grow subsequent
		// blocks geometrically, leaving large requests in their own blocks.
		capacity := start + count
		if block != nil do capacity = max(capacity, clamp(block.size, 128, 32 * 1024) * 2)
		bytes, err := mem.alloc_bytes(capacity, align_of(Json_Block), doc.allocator)
		if err != nil do return nil, false
		block = cast(^Json_Block)raw_data(bytes)
		block^ = {doc.blocks, len(bytes), start}
		doc.blocks = block
	}
	block.used = start + count
	return (cast([^]T)mem.ptr_offset(cast(^byte)block, start))[:n], true
}

@(private)
json_whitespace :: proc(p: ^Json_Parser) {
	for p.i < len(p.input) && json_space(p.input[p.i]) do p.i += 1
}

@(private)
syntax :: proc(p: ^Json_Parser, context_text: string) -> Json_Error {
	if p.i == len(p.input) do return json_end()
	r, width := utf8.decode_rune_in_string(p.input[p.i:])
	allocator := p.doc.allocator
	character: string
	alloc_err: mem.Allocator_Error
	if r == 0xfffd && width == 1 {
		tmp: [1]byte = {p.input[p.i]}
		character, alloc_err = make_quote(string(tmp[:]), '\'', false, allocator)
	} else {
		character, alloc_err = quote_rune(r, allocator)
	}
	if alloc_err != nil do return json_oom()
	defer delete(character, allocator)
	message, err := strings.concatenate({"invalid character ", character, " ", context_text}, allocator)
	if err != nil do return json_oom()
	return {.Syntax, message, allocator}
}

@(private)
escape_error :: proc(p: ^Json_Parser, escape: string) -> Json_Error {
	allocator := p.doc.allocator
	display := escape
	mark := "`"
	owned := false
	for r in escape {
		if r == 0xfffd || is_space(r) || !is_print(r) || r == '`' {
			quoted, err := quote(escape, allocator)
			if err != nil do return json_oom()
			display, mark, owned = quoted, "", true
			break
		}
	}
	defer if owned do delete(display, allocator)
	message, err := strings.concatenate({"invalid escape sequence ", mark, display, mark, " in string"}, allocator)
	if err != nil do return json_oom()
	return {.Syntax, message, allocator}
}

@(private)
read_hex_digits :: proc(digits: string) -> (value: rune, ok: bool) {
	for i in 0..<len(digits) {
		b := digits[i]
		value <<= 4
		switch {
		case b >= '0' && b <= '9': value |= rune(b - '0')
		case b >= 'a' && b <= 'f': value |= rune(b - 'a' + 10)
		case b >= 'A' && b <= 'F': value |= rune(b - 'A' + 10)
		case: return 0, false
		}
	}
	return value, true
}

@(private)
decode_string :: proc(p: ^Json_Parser, out: ^Json_Out, unchanged: ^bool = nil) -> Json_Error {
	for p.i < len(p.input) {
		span := json_ascii_span(p.input[p.i:], false)
		if span != 0 {
			json_append_raw(out, p.input[p.i:p.i + span])
			p.i += span
			if p.i == len(p.input) do return json_end()
		}
		r, width := utf8.decode_rune_in_string(p.input[p.i:])
		switch {
		case r == '"':
			p.i += 1
			return {}
		case r < 32:
			return syntax(p, "in string")
		case r != '\\':
			if r == 0xfffd && width == 1 {
				if unchanged != nil do unchanged^ = false
				json_append_raw(out, "\uFFFD")
			} else {
				json_append_raw(out, p.input[p.i:p.i + width])
			}
			p.i += width
			continue
		}
		if unchanged != nil do unchanged^ = false
		start := p.i
		p.i += 1
		if p.i == len(p.input) do return json_end()
		b := p.input[p.i]
		p.i += 1
		switch b {
		case '"', '/', '\\': r = rune(b)
		case 'b': r = 8
		case 'f': r = 12
		case 'n': r = 10
		case 'r': r = 13
		case 't': r = 9
		case 'u':
			count := min(4, len(p.input) - p.i)
			decoded, valid := read_hex_digits(p.input[p.i:p.i + count])
			if !valid do return escape_error(p, p.input[start:p.i + count])
			if count < 4 do return json_end()
			p.i += 4
			r = decoded
			if r >= 0xd800 && r <= 0xdfff {
				r = 0xfffd
				if decoded < 0xdc00 && len(p.input) - p.i >= 6 && strings.has_prefix(p.input[p.i:], "\\u") {
					low, ok := read_hex_digits(p.input[p.i + 2:p.i + 6])
					if ok && low >= 0xdc00 && low <= 0xdfff {
						r = 0x10000 + ((decoded - 0xd800) << 10) + (low - 0xdc00)
						p.i += 6
					}
				}
			}
		case: return escape_error(p, p.input[start:p.i])
		}
		encoded, n := utf8.encode_rune(r)
		json_append_raw(out, string(encoded[:n]))
	}
	return json_end()
}

@(private)
json_string :: proc(p: ^Json_Parser) -> (string, Json_Error) {
	if p.depth > p.levels {
		p.i += 1
		count: Json_Out
		return "", decode_string(p, &count)
	}
	start := p.i + 1
	span := json_ascii_span(p.input[start:], false)
	tail := start + span
	if tail == len(p.input) do return "", json_end()
	p.i = tail + 1
	if p.input[tail] == '"' {
		if p.borrow != .None do return p.input[start:tail], {}
		data, ok := json_alloc(p.doc, byte, span)
		if !ok do return "", json_oom()
		copy(data, p.input[start:tail])
		return string(data), {}
	}
	// Escapes and invalid UTF-8 can change the length. Size only the suffix.
	p.i = tail
	count := Json_Out{used = span}
	unchanged := true
	if err := decode_string(p, &count, &unchanged); err.kind != .None do return "", err
	if p.borrow == .UTF8 && unchanged do return p.input[start:p.i - 1], {}
	data, ok := json_alloc(p.doc, byte, count.used)
	if !ok do return "", json_oom()
	copy(data[:span], p.input[start:tail])
	p.i = tail
	out := Json_Out{buffer = data, used = span}
	err := decode_string(p, &out)
	assert(err.kind == .None)
	return string(data), {}
}

@(private)
json_number :: proc(p: ^Json_Parser) -> Json_Error {
	if p.input[p.i] == '-' do p.i += 1
	if p.i == len(p.input) || !digit(p.input[p.i]) do return syntax(p, "in numeric literal")
	if p.input[p.i] == '0' {
		p.i += 1
	} else {
		for p.i < len(p.input) && digit(p.input[p.i]) do p.i += 1
	}
	if p.i < len(p.input) && p.input[p.i] == '.' {
		p.i += 1
		if p.i == len(p.input) || !digit(p.input[p.i]) do return syntax(p, "in numeric literal")
		for p.i < len(p.input) && digit(p.input[p.i]) do p.i += 1
	}
	if p.i < len(p.input) && (p.input[p.i] == 'e' || p.input[p.i] == 'E') {
		p.i += 1
		if p.i < len(p.input) && (p.input[p.i] == '+' || p.input[p.i] == '-') do p.i += 1
		if p.i == len(p.input) || !digit(p.input[p.i]) do return syntax(p, "in numeric literal")
		for p.i < len(p.input) && digit(p.input[p.i]) do p.i += 1
	}
	return {}
}

@(private)
json_literal :: proc(p: ^Json_Parser, literal: string) -> Json_Error {
	for i in 0..<len(literal) {
		if p.i == len(p.input) do return json_end()
		if p.input[p.i] != literal[i] {
			tmp: [64]byte
			return syntax(p, fmt.bprintf(tmp[:], "in literal %s (expecting '%c')", literal, rune(literal[i])))
		}
		p.i += 1
	}
	return {}
}

@(private)
json_scalar :: proc(p: ^Json_Parser) -> (Json_Value, Json_Error) {
	value: Json_Value
	start := p.i
	if start == len(p.input) do return {}, json_end()
	err: Json_Error
	switch p.input[p.i] {
	case '"':
		value.kind = .String
		value.text, err = json_string(p)
	case 't':
		value.kind = .Bool
		err = json_literal(p, "true")
	case 'f':
		value.kind = .Bool
		err = json_literal(p, "false")
	case 'n':
		err = json_literal(p, "null")
	case:
		if p.input[p.i] == '-' || digit(p.input[p.i]) {
			value.kind = .Number
			err = json_number(p)
		} else {
			err = syntax(p, "looking for beginning of value")
		}
	}
	if err.kind != .None do return {}, err
	value.raw = p.input[start:p.i]
	return value, {}
}

@(private)
push_value :: proc(p: ^Json_Parser, frames: ^[dynamic]Json_Frame, value: ^Json_Value, ready: ^bool) -> Json_Error {
	if p.i == len(p.input) do return json_end()
	b := p.input[p.i]
	if b != '[' && b != '{' {
		new_value, err := json_scalar(p)
		if err.kind != .None do return err
		value^, ready^ = new_value, true
		return {}
	}
	if p.depth == 10_000 do return {.Syntax, "exceeded max depth", {}}
	state := Json_State.Array_First if b == '[' else Json_State.Object_First
	first := len(p.items) if b == '[' else len(p.members)
	frame := Json_Frame{start = p.i, first = first, state = state}
	_, alloc_err := append(frames, frame)
	if alloc_err != nil do return json_oom()
	p.depth += 1
	p.i += 1
	return {}
}

@(private)
close_frame :: proc(p: ^Json_Parser, frames: ^[dynamic]Json_Frame, value: ^Json_Value, ready: ^bool, kind: Json_Kind) -> Json_Error {
	frame := &frames^[len(frames^) - 1]
	items: []Json_Value
	members: []Json_Member
	ok: bool
	if p.depth <= p.levels {
		if kind == .Array {
			items, ok = json_alloc(p.doc, Json_Value, len(p.items) - frame.first)
			if !ok do return json_oom()
			copy(items, p.items[frame.first:])
			_ = resize(&p.items, frame.first)
		} else {
			members, ok = json_alloc(p.doc, Json_Member, len(p.members) - frame.first)
			if !ok do return json_oom()
			copy(members, p.members[frame.first:])
			_ = resize(&p.members, frame.first)
		}
	}
	p.i += 1
	value^ = {kind = kind, raw = p.input[frame.start:p.i], items = items, members = members}
	ready^ = true
	pop(frames)
	p.depth -= 1
	return {}
}

@(private)
parse_document :: proc(p: ^Json_Parser, prefix: bool) -> Json_Error {
	frames: [dynamic]Json_Frame
	frames.allocator = p.doc.allocator
	p.items.allocator = p.doc.allocator
	p.members.allocator = p.doc.allocator
	defer delete(frames)
	defer delete(p.items)
	defer delete(p.members)
	value: Json_Value
	ready := false
	json_whitespace(p)
	err := push_value(p, &frames, &value, &ready)
	if err.kind != .None do return err
	for {
		if ready && len(frames) == 0 {
			if !prefix {
				json_whitespace(p)
				if p.i < len(p.input) do return syntax(p, "after top-level value")
			}
			p.doc.root = value
			p.doc.used = p.i
			return {}
		}
		frame := &frames[len(frames) - 1]
		if ready {
			if p.depth <= p.levels {
				alloc_err: mem.Allocator_Error
				if frame.state == .Array_After {
					_, alloc_err = append(&p.items, value)
				} else {
					_, alloc_err = append(&p.members, Json_Member{frame.key, value})
				}
				if alloc_err != nil do return json_oom()
			}
			ready = false
		}
		json_whitespace(p)
		if p.i == len(p.input) do return json_end()
		b := p.input[p.i]
		switch frame.state {
		case .Array_First, .Array_Value:
			if frame.state == .Array_First && b == ']' {
				err = close_frame(p, &frames, &value, &ready, .Array)
			} else {
				frame.state = .Array_After
				err = push_value(p, &frames, &value, &ready)
			}
		case .Array_After:
			switch b {
			case ']': err = close_frame(p, &frames, &value, &ready, .Array)
			case ',':
				frame.state = .Array_Value
				p.i += 1
			case: return syntax(p, "after array element")
			}
		case .Object_First, .Object_Key:
			if frame.state == .Object_First && b == '}' {
				err = close_frame(p, &frames, &value, &ready, .Object)
			} else if b == '"' {
				frame.key, err = json_string(p)
				frame.state = .Object_Colon
			} else {
				return syntax(p, "looking for beginning of object key string")
			}
		case .Object_Colon:
			if b != ':' do return syntax(p, "after object key")
			p.i += 1
			frame.state = .Object_Value
		case .Object_Value:
			frame.state = .Object_After
			err = push_value(p, &frames, &value, &ready)
		case .Object_After:
			switch b {
			case '}': err = close_frame(p, &frames, &value, &ready, .Object)
			case ',':
				frame.state = .Object_Key
				p.i += 1
			case: return syntax(p, "after object key:value pair")
			}
		}
		if err.kind != .None do return err
	}
}

// Raw values borrow input. Decoded text and nodes are owned by doc.
json_parse :: proc(doc: ^Json_Document, input: []byte, allocator: mem.Allocator, prefix := false) -> Json_Error {
	return json_parse_input(doc, input, allocator, prefix, .None, max(int))
}

// Like json_parse, with unescaped ASCII keys and strings aliasing input.
// Keep input alive and unchanged while using doc. The caller owns wiping input.
json_parse_borrowed :: proc(doc: ^Json_Document, input: []byte, allocator: mem.Allocator, prefix := false) -> Json_Error {
	return json_parse_input(doc, input, allocator, prefix, .ASCII, max(int))
}

// Raw values and unescaped, valid UTF-8 strings borrow input. Only the first
// levels of containers keep children. Deeper containers retain kind and raw text.
json_outline :: proc(doc: ^Json_Document, input: []byte, allocator: mem.Allocator, levels: int, prefix := false) -> Json_Error {
	assert(levels >= 1)
	return json_parse_input(doc, input, allocator, prefix, .UTF8, levels)
}

@(private)
json_parse_input :: proc(doc: ^Json_Document, input: []byte, allocator: mem.Allocator, prefix: bool, borrow: Json_Borrow, levels: int) -> Json_Error {
	json_destroy(doc)
	building := Json_Document{allocator = allocator}
	parser := Json_Parser{input = string(input), doc = &building, borrow = borrow, levels = levels}
	err := parse_document(&parser, prefix)
	if err.kind != .None {
		json_destroy(&building)
		return err
	}
	doc^ = building
	return {}
}
