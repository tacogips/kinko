package main

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:time"

import archive "../../../src/archive"

MIB :: 1024 * 1024
SIZE :: 64 * MIB

main :: proc() {
	a := context.allocator
	data, d_err := make([]byte, SIZE, a)
	if d_err != nil do os.exit(1)
	defer delete(data, a)
	buffer, b_err := make([]byte, SIZE, a)
	if b_err != nil do os.exit(1)
	defer {
		crypto.zero_explicit(raw_data(buffer), len(buffer))
		delete(buffer, a)
	}
	for &value, i in data do value = byte(i)
	password := "archive-benchmark-fixture"
	start := time.tick_now()
	archive.encrypt(password, data, buffer)
	encrypt_ns := time.tick_since(start)
	start = time.tick_now()
	archive.decrypt(password, buffer, buffer)
	decrypt_ns := time.tick_since(start)
	if !slice.equal(buffer, data) do os.exit(1)
	fmt.printf("zipcrypto-encrypt-mib\t%d\nzipcrypto-decrypt-mib\t%d\n", i64(encrypt_ns) / 64, i64(decrypt_ns) / 64)
}
