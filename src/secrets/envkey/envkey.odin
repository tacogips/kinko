package envkey

Key_State :: enum u8 { Empty, Valid, Invalid }

@(raven_checked)
is_start :: proc(b: u8) -> bool {
	return (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95
}

@(raven_checked)
is_part :: proc(b: u8) -> bool {
	return is_start(b) || (b >= 48 && b <= 57)
}

@(raven_checked)
key_step :: proc(state: Key_State, b: u8) -> Key_State {
	if state == .Invalid do return .Invalid
	if state == .Empty {
		if is_start(b) do return .Valid
	} else {
		if is_part(b) do return .Valid
	}
	return .Invalid
}
