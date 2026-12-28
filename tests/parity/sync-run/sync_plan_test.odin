#+test
package parity_sync_run

import "core:testing"
import "../../../src/fault"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../../src/sync"
import "../../../src/vault"
import "core:mem"

@(test)
TestCollectSyncEntriesExcludesReservedKeyAndSorts :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	data := vault.Vault_Data{allocator = s.host.backing}
	defer vault.destroy_vault(&data)
	path := s.bench.rt.env.cwd
	for ref in ([?]vault.Scope_Ref{{profile = "z", path = path}, {profile = "a", path = path}, {shared = true}}) {
		if !testing.expect(t, vault.put_secret(&data, ref, sync.RESERVED_KEY, "fixture-reserved-token") == nil) do return
		if !testing.expect(t, vault.put_secret(&data, ref, "USER_KEY", "fixture-value") == nil) do return
	}
	format := s.desc.format^
	format.check_scopes = proc(scopes: []model.Scope, _: mem.Allocator) -> fault.Error {
		if len(scopes) != 3 || scopes[0].profile != "a" || scopes[1].profile != "z" || !scopes[2].shared {
			return fault.fixed(1, "wrong scope order or missing scope")
		}
		return {}
	}
	entries, err := run.collect_local(&data, &format, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(entries), 3) do return
	for row in entries do testing.expect_value(t, row.key, "USER_KEY")
	testing.expect_value(t, entries[0].scope.profile, "a")
	testing.expect_value(t, entries[1].scope.profile, "z")
	testing.expect(t, entries[2].scope.shared)
}
