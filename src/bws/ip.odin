package bws

import "core:strings"

IP :: struct {
	bytes: [16]byte,
	v4, zoned: bool,
}
IP_Error :: struct { message, at: string }

parse_ipv4 :: proc(s: string, out: []byte) -> IP_Error {
	n, field, digits := 0, 0, 0
	for b, i in transmute([]byte)s {
		if decimal(b) {
			if digits == 1 && n == 0 do return {"IPv4 field has octet with leading zero", ""}
			n = n * 10 + int(b - '0')
			digits += 1
			if n > 255 do return {"IPv4 field has value >255", ""}
		} else if b == '.' {
			if digits == 0 || i == len(s) - 1 do return {"IPv4 field must have at least one digit", s[i:]}
			if field == 3 do return {"IPv4 address too long", ""}
			out[field] = byte(n)
			field += 1
			n, digits = 0, 0
		} else {
			return {"unexpected character", s[i:]}
		}
	}
	if field < 3 do return {"IPv4 address too short", ""}
	out[field] = byte(n)
	return {}
}

parse_ip :: proc(s: string) -> (IP, IP_Error) {
	for b in transmute([]byte)s {
		switch b {
		case '.':
			ip := IP{v4 = true}
			e := parse_ipv4(s, ip.bytes[:4])
			return ip, e
		case ':': return parse_ipv6(s)
		case '%': return {}, {"missing IPv6 address", ""}
		}
	}
	return {}, {"unable to parse IP", ""}
}

parse_ipv6 :: proc(input: string) -> (IP, IP_Error) {
	s, zone, zoned := cut(input, '%')
	if zoned && zone == "" do return {}, {"zone must be a non-empty string", ""}
	ip := IP{zoned = zoned}
	gap := -1
	if strings.has_prefix(s, "::") {
		gap = 0
		s = s[2:]
		if s == "" do return ip, {}
	}
	i := 0
	for i < 16 {
		n, width := 0, 0
		for b in transmute([]byte)s {
			h := hex_digit(b)
			if h < 0 do break
			width += 1
			if width > 4 do return {}, {"each group must have 4 or less digits", s}
			n = 16 * n + h
		}
		if width == 0 do return {}, {"each colon-separated field must have at least one digit", s}
		if width < len(s) && s[width] == '.' {
			if gap < 0 && i != 12 do return {}, {"embedded IPv4 address must replace the final 2 fields of the address", s}
			if i > 12 do return {}, {"too many hex fields to fit an embedded IPv4 at the end of the address", s}
			e := parse_ipv4(s, ip.bytes[i:i + 4])
			if e.message != "" do return {}, e
			s = ""
			i += 4
			break
		}
		ip.bytes[i], ip.bytes[i + 1] = byte(n >> 8), byte(n)
		i += 2
		s = s[width:]
		if s == "" do break
		if s[0] != ':' do return {}, {"unexpected character, want colon", s}
		if len(s) == 1 do return {}, {"colon must be followed by more characters", s}
		s = s[1:]
		if s[0] == ':' {
			if gap >= 0 do return {}, {"multiple :: in address", s}
			gap = i
			s = s[1:]
			if s == "" do break
		}
	}
	if s != "" do return {}, {"trailing garbage after address", s}
	if i < 16 {
		if gap < 0 do return {}, {"address string too short", ""}
		missing := 16 - i
		for j := i - 1; j >= gap; j -= 1 do ip.bytes[j + missing] = ip.bytes[j]
		for j in gap..<gap + missing do ip.bytes[j] = 0
	} else if gap >= 0 {
		return {}, {"the :: must expand to at least one field of zeros", ""}
	}
	return ip, {}
}

is_loopback :: proc(host: string) -> bool {
	if host == "localhost" do return true
	ip, e := parse_ip(host)
	if e.message != "" || ip.zoned do return false
	if ip.v4 do return ip.bytes[0] == 127
	for b in ip.bytes[:10] {
		if b != 0 do return false
	}
	if ip.bytes[10] == 255 && ip.bytes[11] == 255 do return ip.bytes[12] == 127
	for b in ip.bytes[10:15] {
		if b != 0 do return false
	}
	return ip.bytes[15] == 1
}
