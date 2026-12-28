package input

import "core:os"

import "../fault"
import "../secret"

@(private)
read_terminal_line :: proc(file: ^os.File, out: ^secret.Secret) -> fault.Error {
	truncate(out, 0)
	b: [1]byte
	defer wipe(b[:])
	when ODIN_OS == .Windows {
		newline :: '\r'
		ignored :: '\n'
	} else {
		newline :: '\n'
		ignored :: '\r'
	}
	for {
		n, err := terminal_read_byte(file, &b[0])
		if err.kind != .None {
			truncate(out, 0)
			return err
		}
		if n == 0 {
			if out.used == 0 do return end_of_input()
			return {}
		}
		switch b[0] {
		case newline:
			return {}
		case ignored:
		case 0x08:
			if out.used > 0 do truncate(out, out.used - 1)
		case:
			if secret.add(out, b[:]) != nil {
				truncate(out, 0)
				return fault.out_of_memory()
			}
		}
	}
}
