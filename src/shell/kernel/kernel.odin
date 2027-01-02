// Pure quoting rules for exported values. Raven extracts this package to Lean.
package shell_kernel

LF :: u8(10)
CR :: u8(13)
TAB :: u8(9)
DOUBLE :: u8(34) // "
SINGLE :: u8(39) // '
BACKSLASH :: u8(92)

Shell :: enum u8 { Posix, Fish, Nu }

// width is the number of bytes that stand for c between the outer quotes.
width :: proc(shell: Shell, c: u8) -> u8 {
	switch shell {
	case .Posix:
		if c == SINGLE { return 5 }
	case .Fish:
		if c == BACKSLASH || c == SINGLE { return 2 }
	case .Nu:
		if c == BACKSLASH || c == DOUBLE || c == LF || c == CR || c == TAB { return 2 }
	}
	return 1
}

// byte_at is byte i of the text for c, with i below width.
byte_at :: proc(shell: Shell, c, i: u8) -> u8 {
	if width(shell, c) == 1 { return c }
	if shell == .Posix { // '"'"' closes the quotes, adds a quoted ' and opens them again.
		if i == 1 || i == 3 { return DOUBLE }
		return SINGLE
	}
	if i == 0 { return BACKSLASH }
	if c == LF { return 110 } // n
	if c == CR { return 114 } // r
	if c == TAB { return 116 } // t
	return c
}
