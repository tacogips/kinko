package pty

import "core:os"

Pair :: struct {
	master, slave: ^os.File,
}
