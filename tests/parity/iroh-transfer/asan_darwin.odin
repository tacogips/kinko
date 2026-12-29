#+test
package parity_iroh_transfer

// The Apple ASan runtime lacks the version symbol emitted by this Odin build.
when .Address in ODIN_SANITIZER_FLAGS {
	@(export, link_name = "__asan_version_mismatch_check_v8")
	asan_version_mismatch_check :: proc "c" () {}
}
