package parity_vault

import "core:mem"
import "core:os"
import "core:testing"
import "../../../src/fault"
import "../../../src/storage"

A :: proc() -> mem.Allocator { return context.allocator }
bytes :: proc(s: string) -> []byte { return transmute([]byte)s }

expect_ok :: proc(t: ^testing.T, err: fault.Error) -> bool {
	e := err
	defer fault.destroy(&e)
	testing.expectf(t, e.kind == .None, "%s", e.text)
	return e.kind == .None
}

expect_kind :: proc(t: ^testing.T, err: fault.Error, kind: fault.Kind) {
	e := err
	defer fault.destroy(&e)
	testing.expectf(t, e.kind == kind, "expected %v, got %v: %s", kind, e.kind, e.text)
}

expect_error :: proc(t: ^testing.T, err: fault.Error, kind: fault.Kind, message: string) {
	testing.expect_value(t, err.text, message)
	expect_kind(t, err, kind)
}

temp_root :: proc(t: ^testing.T) -> string {
	root, err := os.make_directory_temp("", "kinko-vault-test-*", A())
	testing.expect(t, err == nil)
	return root
}

drop_root :: proc(root: string) {
	if root != "" {
		err := storage.remove_tree(nil, root, A())
		fault.destroy(&err)
		delete(root, A())
	}
}

join :: proc(t: ^testing.T, root, leaf: string) -> string {
	p, err := storage.join_path(root, leaf, A())
	testing.expect(t, err == nil)
	return p
}

write :: proc(t: ^testing.T, sys: ^storage.System, path, content: string) {
	_ = expect_ok(t, storage.write_private(sys, path, bytes(content), A()))
}
