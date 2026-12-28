// Pure decisions used by slap. Raven extracts this package to Lean, so keep it
// to fixed-width integers, booleans and plain branches.
package kernel

MAX_COUNT :: i64(0x7FFF_FFFF_FFFF_FFFF)

// flag_byte maps a field name byte to its flag name byte.
flag_byte :: proc(b: u8) -> u8 {
	if b == 95 { // '_'
		return 45 // '-'
	}
	return b
}

// values_present returns how many of the wanted values follow the argument at
// index. It needs 0 <= index < length and wanted >= 0.
values_present :: proc(index, wanted, length: i64) -> i64 {
	return min(wanted, length - index - 1)
}

// range_ok accepts a `required` range, whose maximum is exclusive, when it
// admits a non-empty list and rejects at least one length.
range_ok :: proc(minimum, maximum: i64) -> bool {
	return minimum < maximum && maximum >= 2 && !(minimum == 0 && maximum == MAX_COUNT)
}
