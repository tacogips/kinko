package cli_kernel

@(raven_checked)
digit_fits :: proc(n, digit, base, limit: u64) -> bool {
	if base == 0 do return false
	if digit > limit do return false
	return n <= (limit - digit) / base
}

@(raven_checked)
push_digit :: proc(n, digit, base: u64) -> u64 {
	return n * base + digit
}

@(raven_checked)
classify :: proc(open, dash, second_dash: bool, length: i64) -> u8 {
	if !open || !dash || length <= 1 do return 0
	if !second_dash do return 3
	if length == 2 do return 1
	return 2
}

@(raven_checked)
stays_open :: proc(open: bool, class: u8, stop_at_operand: bool) -> bool {
	return open && class != 1 && !(class == 0 && stop_at_operand)
}
