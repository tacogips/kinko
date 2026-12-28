#+test
#+build darwin
package slap

// Apple's sanitizer runtime omits this version-check symbol.
when .Address in ODIN_SANITIZER_FLAGS {
	@(export, link_name = "__asan_version_mismatch_check_v8")
	asan_version_mismatch_check :: proc "c" () {}
}
