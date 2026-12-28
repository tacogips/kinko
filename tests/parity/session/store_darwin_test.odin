#+build darwin
#+test
package parity_session

import "core:mem"
import "core:slice"
import "core:testing"

import "../../../src/app"
import "../../../src/fault"
import "../../../src/process"
import "../../../src/session"
import "../../fixture"

Mac_Peer :: struct {
	t: ^testing.T,
	argv: []string,
	input, stdout, stderr: string,
	code, calls: int,
	status: string,
}

mac_runner :: proc(ctx: rawptr, req: process.Request, backing, allocator: mem.Allocator) -> process.Result {
	p := (^Mac_Peer)(ctx)
	p.calls += 1
	testing.expect_value(p.t, req.path, "/usr/bin/security")
	testing.expect(t = p.t, ok = slice.equal(req.argv, p.argv))
	testing.expectf(p.t, string(req.stdin) == p.input, "unexpected security stdin")
	testing.expect(t = p.t, ok = slice.equal(req.env, []string{"HOME=/home/user", "EXAMPLE=kept"}))
	testing.expect_value(p.t, req.timeout_ns, i64(0))
	out, oe := slice.clone(bytes(p.stdout), backing)
	err, ee := slice.clone(bytes(p.stderr), backing)
	if oe != nil || ee != nil do return {failure = .Io, text = "out of memory"}
	return {stdout = out, stderr = err, code = p.code, text = p.status}
}

@(test)
mac_store_exact_protocol_and_wiping :: proc(t: ^testing.T) {
	p := Mac_Peer{t = t}
	env := app.Environment{vars = {"HOME=/home/user", "EXAMPLE=kept"}}
	s: session.OS_Store
	defer session.os_store_destroy(&s)

	needles := [?][]byte{bytes("door42"), bytes("ZG9vcjQy"), bytes("646f6f723432")}
	record: fixture.Wiping
	store := session.os_store_init_with_runner(&s, &env, {&p, mac_runner}, fixture.wiping_allocator(&record, needles[:]))
	testing.expect_value(t, p.calls, 0)
	find := [?]string{"/usr/bin/security", "find-generic-password", "-s", "demo", "-wa", "acct"}
	add := [?]string{"/usr/bin/security", "-i"}
	remove := [?]string{"/usr/bin/security", "delete-generic-password", "-s", "demo", "-a", "acct"}
	out: [session.STORE_MAX]byte
	defer wipe(out[:])
	p.argv = find[:]
	for output in ([?]string{" go-keyring-base64:ZG9vcjQy\n", "go-keyring-encoded:646f6f723432\r\n", "\tdoor42 \n"}) {
		p.stdout = output
		n, err := store.get(store.ctx, "demo", "acct", &out)
		if !ok(t, err) do return
		testing.expect(t, string(out[:n]) == "door42")
	}

	p.stdout = "go-keyring-encoded:6"
	_, e := store.get(store.ctx, "demo", "acct", &out)
	expect_kind(t, e, .Invalid)
	p.stdout = "go-keyring-base64:!"
	_, e = store.get(store.ctx, "demo", "acct", &out)
	expect_kind(t, e, .Invalid)

	p.argv, p.stdout = add[:], ""
	p.input = "add-generic-password -U -s demo -a acct -w go-keyring-base64:ZG9vcjQy\n"
	_ = ok(t, store.set(store.ctx, "demo", "acct", needles[0]))
	calls := p.calls
	oversize: [4096]byte
	expect_kind(t, store.set(store.ctx, "demo", "acct", oversize[:]), .Invalid)
	expect_kind(t, store.set(store.ctx, "demo", "unsafe\naccount", needles[0]), .Invalid)
	testing.expect_value(t, p.calls, calls)

	p.argv, p.input, p.code = remove[:], "", 44
	p.stdout, p.stderr = "could not ", "be found"
	expect_kind(t, store.delete(store.ctx, "demo", "acct"), .Not_Found)
	p.code = 0
	_ = ok(t, store.delete(store.ctx, "demo", "acct"))
	p.code = 44
	p.argv, p.stdout, p.stderr = find[:], "", "could not be found"
	_, missing := store.get(store.ctx, "demo", "acct", &out)
	expect_kind(t, missing, .Not_Found)
	p.stderr, p.status, p.code = "", "signal: terminated", 255
	_, killed := store.get(store.ctx, "demo", "acct", &out)
	defer fault.destroy(&killed)
	testing.expect_value(t, killed.text, "signal: terminated")
	testing.expect(t, record.freed > 0 && !record.failed)
	session.os_store_destroy(&s)
}
