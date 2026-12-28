package app

import "core:crypto"
import "core:unicode/utf8"

CONSOLE_UNITS :: 1024
Console_Input :: struct {
	high: u16,
	start, end: int,
	bytes: [3 * (CONSOLE_UNITS + 1)]byte,
}
Console_Source :: struct {
	data: rawptr,
	read: proc(data: rawptr, units: []u16) -> (n: int, code: u32),
}

@(private)
clear_console :: proc(c: ^Console_Input) {
	crypto.zero_explicit(c, size_of(Console_Input))
}

console_read :: proc(c: ^Console_Input, source: Console_Source, buffer: []byte) -> (n: int, code: u32) {
	assert(len(buffer) > 0)
	units: [CONSOLE_UNITS + 1]u16
	defer crypto.zero_explicit(&units, size_of(units))
	for c.start == c.end {
		prefix := 0
		if c.high != 0 {
			units[0] = c.high
			prefix = 1
		}
		count, source_code := source.read(source.data, units[prefix:prefix + min(len(buffer), CONSOLE_UNITS)])
		if source_code != 0 do return 0, source_code
		c.start, c.end, c.high = 0, 0, 0
		total := prefix + count
		for i := 0; i < total; i += 1 {
			r := rune(units[i])
			if r >= 0xd800 && r <= 0xdfff {
				if i + 1 == total && count > 0 {
					c.high = units[i]
					break
				}
				if r < 0xdc00 && i + 1 < total && units[i + 1] >= 0xdc00 && units[i + 1] <= 0xdfff {
					r = 0x10000 + ((r - 0xd800) << 10) + (rune(units[i + 1]) - 0xdc00)
					i += 1
				} else {
					r = 0xfffd
				}
			}
			encoded, width := utf8.encode_rune(r)
			copy(c.bytes[c.end:], encoded[:width])
			c.end += width
		}
		if count == 0 do break
	}
	for c.start < c.end && n < len(buffer) {
		b := c.bytes[c.start]
		if b == 0x1a && n > 0 do break
		crypto.zero_explicit(&c.bytes[c.start], 1)
		c.start += 1
		if b == 0x1a do break
		buffer[n] = b
		n += 1
	}
	return n, 0
}
