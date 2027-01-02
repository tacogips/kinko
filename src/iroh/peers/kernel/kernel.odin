// Pure rules for the names and ids of devices. Raven extracts this package to Lean.
package peers_kernel

NOT_HEX :: u8(16)

alphanumeric :: proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9')
}

valid_name :: proc(s: []u8) -> bool {
	if len(s) == 0 || len(s) > 64 { return false }
	if !alphanumeric(s[0]) { return false }
	for b in s {
		if !alphanumeric(b) && b != '.' && b != '_' && b != '-' { return false }
	}
	return true
}

hex_value :: proc(c: u8) -> u8 {
	if c >= '0' && c <= '9' { return c - '0' }
	if c >= 'a' && c <= 'f' { return c - 'a' + 10 }
	if c >= 'A' && c <= 'F' { return c - 'A' + 10 }
	return NOT_HEX
}

hex_char :: proc(n: u8) -> u8 {
	if n < 10 { return '0' + n }
	return 'a' + (n - 10)
}
