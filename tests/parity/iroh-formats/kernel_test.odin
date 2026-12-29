#+test
package parity_iroh_formats

import "core:testing"

import kernel "../../../src/iroh/kernel"

@(test)
bounds_check_handles_machine_limits :: proc(t: ^testing.T) {
	testing.expect(t, kernel.fits(0, 0, 0))
	testing.expect(t, kernel.fits(max(u64), 0, max(u64)))
	testing.expect(t, kernel.fits(max(u64)-1, 1, max(u64)))
	testing.expect(t, !kernel.fits(max(u64), 1, max(u64)))
	testing.expect(t, !kernel.fits(0, 1, 0))
	testing.expect(t, !kernel.fits(1, 0, 0))
}
