package cli

import "kernel"

Number_Error :: enum u8 { None, Syntax, Range }

// Parse a Go base-0 signed integer. Validate the unsigned magnitude first,
// then apply the sign, including the one extra negative value.
parse_int :: proc(s: string) -> (i64, Number_Error) {
	if s == "" do return 0, .Syntax
	negative := s[0] == '-'
	begin := 0
	if negative || s[0] == '+' do begin += 1
	if begin == len(s) do return 0, .Syntax

	base: u64 = 10
	previous_digit := false
	if len(s) - begin >= 2 && s[begin] == '0' {
		base = 8
		prefix_len := 2
		switch s[begin + 1] {
		case 'b', 'B': base = 2
		case 'o', 'O': base = 8
		case 'x', 'X': base = 16
		case: prefix_len = 1
		}
		begin += prefix_len
		previous_digit = true
	}
	if begin == len(s) do return 0, .Syntax

	magnitude: u64
	valid_separators := true
	for b in transmute([]byte)s[begin:] {
		if b == '_' {
			valid_separators = valid_separators && previous_digit
			previous_digit = false
			continue
		}
		digit: u64
		switch b {
		case '0'..='9': digit = u64(b - '0')
		case 'a'..='f': digit = 10 + u64(b - 'a')
		case 'A'..='F': digit = 10 + u64(b - 'A')
		case: return 0, .Syntax
		}
		if digit >= base do return 0, .Syntax
		if !kernel.digit_fits(magnitude, digit, base, max(u64)) do return 0, .Range
		magnitude = kernel.push_digit(magnitude, digit, base)
		previous_digit = true
	}
	if !valid_separators || !previous_digit do return 0, .Syntax
	limit := u64(max(i64)) + u64(negative)
	if magnitude > limit do return 0, .Range
	if negative && magnitude == limit do return min(i64), .None
	n := i64(magnitude)
	return -n if negative else n, .None
}
