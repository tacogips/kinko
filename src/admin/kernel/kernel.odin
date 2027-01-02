// Pure rule for the folders that explosion may delete. Raven extracts this package to Lean.
package admin_kernel

// is_within reports whether the cleaned path equals the cleaned base or lies below it, as Go's filepath.Rel decides.
is_within :: proc(path, base: []u8) -> bool {
	n := len(base)
	if n == 1 && base[0] == '.' { n = 0 }
	if len(path) < n { return false }
	if (len(path) > 0 && path[0] == '/') != (n > 0 && base[0] == '/') { return false }
	for b, i in base {
		if i < n && path[i] != b { return false }
	}
	if len(path) == n { return true }
	rest := n
	if n > 0 && base[n-1] != '/' {
		if path[n] != '/' { return false }
		rest = n + 1
	}
	// Go refuses every relative path that starts with two dots.
	return len(path) < rest + 2 || path[rest] != '.' || path[rest+1] != '.'
}
