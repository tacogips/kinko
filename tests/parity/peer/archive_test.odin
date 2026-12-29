#+test
package parity_peer

import "core:crypto"
import "core:strings"
import "core:testing"

import archive "../../../src/archive"
import "../../../src/peer"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/stores"

@(test)
archive_restores_peer_identity_and_allow_list :: proc(t: ^testing.T) {
	source, target: Fixture
	defer stores.destroy(&source.store)
	defer stores.destroy(&target.store)
	if !setup(t, &source) || !setup(t, &target, false) || !unlock(t, &source) do return
	if !check(t, peer.allow(&source.host, "laptop", REMOTE)) do return
	reset(&source)
	if !check(t, peer.show_id(&source.host)) do return
	id: [65]byte
	if !testing.expect(t, copy(id[:], output(&source)) == len(id)) do return
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	before := sealed_value(t, &source, &dek)
	defer delete(before, context.temp_allocator)
	if !testing.expect(t, before != "") do return

	a := context.allocator
	destination, ae := storage.join_path(source.bench.root, "archives", a)
	if !testing.expect(t, ae == nil) do return
	defer delete(destination, a)
	src := archive.Host{source.host.rt, &source.sys, a}
	opts := archive.Password_Options{stdin = true, fd = -1}
	reset(&source)
	set_input(&source, PASSWORD + "\n")
	if !check(t, archive.backup(&src, {destination, opts})) do return
	line := output(&source)
	prefix :: "backup written: "
	if !testing.expect(t, strings.has_prefix(line, prefix)) do return
	path, clone_err := strings.clone(strings.trim_space(line[len(prefix):]), a)
	if !testing.expect(t, clone_err == nil) do return
	defer delete(path, a)
	check(t, peer.revoke(&source.host, "laptop"))

	dst := archive.Host{target.host.rt, &target.sys, a}
	set_input(&target, PASSWORD + "\n")
	if !check(t, archive.restore(&dst, {archive = path, password = opts})) do return
	reset(&target)
	check(t, peer.show_id(&target.host), 1, "locked")
	if !unlock(t, &target) || !check(t, peer.show_id(&target.host)) do return
	testing.expect(t, output(&target) == string(id[:]))
	reset(&target)
	check(t, peer.list(&target.host))
	testing.expect(t, output(&target) == "laptop " + REMOTE + "\n")
	after := sealed_value(t, &target, &dek)
	defer delete(after, context.temp_allocator)
	testing.expect(t, before == after)
}
