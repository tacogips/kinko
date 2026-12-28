// Pure session decisions. Raven extracts this package to Lean.
package session_kernel

// Go's time.Unix wraps above this second, and Go then treats the token as expired.
MAX_EXPIRY :: i64(9223371974719179007)
NANOS :: i64(1_000_000_000)

INVALID :: u8(0)
EXPIRED :: u8(1)
ACTIVE :: u8(2)

// classify classifies signed token fields at now, in whole Unix seconds.
classify :: proc(permanent: bool, expires_at, now: i64) -> u8 {
	if permanent {
		if expires_at == 0 {
			return ACTIVE
		}
		return INVALID
	}
	if expires_at <= 0 {
		return INVALID
	}
	if expires_at > MAX_EXPIRY {
		return EXPIRED
	}
	if now < expires_at {
		return ACTIVE
	}
	return EXPIRED
}

// expiry_seconds floors now + timeout to seconds. It needs 0 <= now_nanos < 1e9
// and timeout > 0.
expiry_seconds :: proc(now_seconds, now_nanos, timeout: i64) -> i64 {
	carry := i64(0)
	if now_nanos + timeout % NANOS >= NANOS {
		carry = 1
	}
	return now_seconds + timeout / NANOS + carry
}
