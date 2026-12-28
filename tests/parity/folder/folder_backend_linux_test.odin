#+test
package parity_folder

import "core:testing"

import "../../../src/folder"

@(test)
TestLinuxFolderBackendUnavailable :: proc(t: ^testing.T) {
	target: folder.Target
	be := folder.unsupported_backend()
	when ODIN_OS == .Linux {
		testing.expect_value(t, folder.BACKEND_NAME, "linux")
		be = folder.os_deps().backend
	}
	want :: "folder vault backend is unsupported on this platform"
	expect_error(t, be.ensure(be.ctx, &target, "", A()), want, 13)
	expect_error(t, be.mount(be.ctx, &target, "", A()), want, 13)
	expect_error(t, be.unmount(be.ctx, &target, A()), want, 13)
	status, err := be.status(be.ctx, &target, A())
	expect_error(t, err, want, 13)
	testing.expect(t, !status.mounted)
}
