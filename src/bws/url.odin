package bws

import "core:mem"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "../fault"
import "../gostd"
import "../provider"

URL :: struct { scheme, host, port, path, raw_path, query, fragment: string, userinfo: bool }
URL_Mode :: enum { Path, Host, Zone, User }
URL_Error :: struct { message, subject: string, quote_subject, oom: bool }

cut :: proc(s: string, b: byte) -> (string, string, bool) {
	i := strings.index_byte(s, b)
	if i < 0 do return s, "", false
	return s[:i], s[i + 1:], true
}
letter :: proc(b: byte) -> bool { return ('a' <= b && b <= 'z') || ('A' <= b && b <= 'Z') }
decimal :: proc(b: byte) -> bool { return '0' <= b && b <= '9' }
hex_digit :: proc(b: byte) -> int {
	if decimal(b) do return int(b - '0')
	if 'a' <= b | 32 && b | 32 <= 'f' do return int((b | 32) - 'a') + 10
	return -1
}
unreserved :: proc(b: byte) -> bool {
	return letter(b) || decimal(b) || strings.index_byte("-._~", b) >= 0
}
url_safe :: proc(b: byte, mode: URL_Mode) -> bool {
	if unreserved(b) do return true
	if mode == .Host || mode == .Zone do return strings.index_byte("!\"$&'()*+,:;<=>[]", b) >= 0
	return strings.index_byte("$&+,/:;=@", b) >= 0
}

url_unescape :: proc(s: string, mode: URL_Mode, a: mem.Allocator) -> (string, URL_Error) {
	count := 0
	for i := 0; i < len(s); i += 1 {
		b := s[i]
		if b == '%' {
			chunk := s[i:min(i + 3, len(s))]
			valid := len(chunk) == 3 && hex_digit(chunk[1]) >= 0 && hex_digit(chunk[2]) >= 0
			if valid {
				v := byte(hex_digit(chunk[1]) * 16 + hex_digit(chunk[2]))
				if mode == .Host do valid = v >= 128 || chunk == "%25"
				if mode == .Zone do valid = chunk == "%25" || v == ' ' || url_safe(v, .Host)
			}
			if !valid do return "", {"invalid URL escape ", "[REDACTED]" if mode == .User else chunk, true, false}
			count += 1
			i += 2
		} else if (mode == .Host || mode == .Zone) && b < 128 && !url_safe(b, mode) {
			return "", {"invalid character ", s[i:i + 1], true, false}
		}
	}
	if count == 0 do return s, {}
	buf, ae := make([]byte, len(s) - 2 * count, a)
	if ae != nil do return "", {oom = true}
	j := 0
	for i := 0; i < len(s); i += 1 {
		b := s[i]
		if b == '%' {
			b = byte(hex_digit(s[i + 1]) * 16 + hex_digit(s[i + 2]))
			i += 2
		}
		buf[j] = b
		j += 1
	}
	return string(buf), {}
}

url_escape :: proc(s: string, mode: URL_Mode, a: mem.Allocator) -> (string, mem.Allocator_Error) {
	count := 0
	for b in transmute([]byte)s {
		if !url_safe(b, mode) do count += 1
	}
	if count == 0 do return s, nil
	buf, ae := make([]byte, len(s) + 2 * count, a)
	if ae != nil do return "", ae
	j := 0
	hex := "0123456789ABCDEF"
	for b in transmute([]byte)s {
		if url_safe(b, mode) {
			buf[j] = b
			j += 1
		} else {
			buf[j], buf[j + 1], buf[j + 2] = '%', hex[b >> 4], hex[b & 15]
			j += 3
		}
	}
	return string(buf), nil
}

// The output can borrow s when it is already lowercase ASCII.
lower_url :: proc(s: string, a: mem.Allocator) -> (string, mem.Allocator_Error) {
	needs_lower := false
	for b in transmute([]byte)s {
		if b >= utf8.RUNE_SELF do return lower_url_unicode(s, a)
		needs_lower = needs_lower || ('A' <= b && b <= 'Z')
	}
	if !needs_lower do return s, nil
	buf, err := make([]byte, len(s), a)
	if err != nil do return "", err
	for b, i in transmute([]byte)s {
		buf[i] = b | 32 if 'A' <= b && b <= 'Z' else b
	}
	return string(buf), nil
}

@(private)
lower_url_unicode :: proc(s: string, a: mem.Allocator) -> (string, mem.Allocator_Error) {
	n := 0
	for r in s do n += utf8.rune_size(unicode.to_lower(r))
	buf, ae := make([]byte, n, a)
	if ae != nil do return "", ae
	at := 0
	for r in s {
		bytes, count := utf8.encode_rune(unicode.to_lower(r))
		copy(buf[at:], bytes[:count])
		at += count
	}
	return string(buf), nil
}

valid_port :: proc(s: string) -> bool {
	if s == "" do return true
	if s[0] != ':' do return false
	for b in transmute([]byte)s[1:] {
		if !decimal(b) do return false
	}
	return true
}

port_error :: proc(s: string, a: mem.Allocator) -> URL_Error {
	q, ae := gostd.quote(s, a)
	if ae != nil do return {oom = true}
	msg, me := strings.concatenate({"invalid port ", q, " after host"}, a)
	return {message = msg, oom = me != nil}
}

hostname :: proc(s, scheme: string, a: mem.Allocator) -> (host, port: string, e: URL_Error) {
	i := strings.last_index_byte(s, '[')
	if i > 0 do return "", "", {message = "invalid IP-literal"}
	if i == 0 {
		end := strings.last_index_byte(s, ']')
		if end < 0 do return "", "", {message = "missing ']' in host"}
		tail := s[end + 1:]
		if !valid_port(tail) do return "", "", port_error(tail, a)
		if len(tail) > 0 do port = tail[1:]
		raw := s[1:end]
		z := strings.index(raw, "%25")
		if z < 0 {
			host, e = url_unescape(raw, .Host, a)
		} else {
			base, be := url_unescape(raw[:z], .Host, a)
			if be.message != "" || be.oom do return "", "", be
			zone, ze := url_unescape(raw[z:], .Zone, a)
			if ze.message != "" || ze.oom do return "", "", ze
			joined, ae := strings.concatenate({base, zone}, a)
			host, e = joined, {oom = ae != nil}
		}
		if e.message != "" || e.oom do return "", "", e
		ip, ie := parse_ip(host)
		if ie.message != "" {
			q, ae := gostd.quote(host, a)
			at, at_err := gostd.quote(ie.at, a)
			if ae != nil || at_err != nil do return "", "", {oom = true}
			parts := [?]string{"invalid host: ParseAddr(", q, "): ", ie.message, " (at ", at, ")"}
			msg, me := strings.concatenate(parts[:4] if ie.at == "" else parts[:], a)
			return "", "", {message = msg, oom = me != nil}
		}
		if ip.v4 do return "", "", {message = "invalid IP-literal"}
		return host, port, {}
	}
	div := strings.index_byte(s, ':') if scheme == "http" || scheme == "https" else strings.last_index_byte(s, ':')
	if div >= 0 {
		if !valid_port(s[div:]) do return "", "", port_error(s[div:], a)
		port = s[div + 1:]
	}
	decoded, de := url_unescape(s, .Host, a)
	if de.message != "" || de.oom do return "", "", de
	// URL.Hostname splits after unescaping.
	if div >= 0 do decoded = decoded[:len(decoded) - len(port) - 1]
	return decoded, port, {}
}

parse_url_base :: proc(s: string, a: mem.Allocator) -> (URL, URL_Error) {
	url: URL
	for b in transmute([]byte)s {
		if b < 32 || b == 127 do return {}, {message = "net/url: invalid control character in URL"}
	}
	rest := s
	for b, i in transmute([]byte)s {
		if b == ':' {
			if i == 0 do return {}, {message = "missing protocol scheme"}
			scheme, ae := lower_url(s[:i], a)
			if ae != nil do return {}, {oom = true}
			url.scheme = scheme
			rest = s[i + 1:]
			break
		}
		if !letter(b) && (i == 0 || (!decimal(b) && strings.index_byte("+.-", b) < 0)) do break
	}
	rest, url.query, _ = cut(rest, '?')
	if !strings.has_prefix(rest, "/") {
		if url.scheme != "" do return url, {}
		segment, _, _ := cut(rest, '/')
		if strings.index_byte(segment, ':') >= 0 do return {}, {message = "first path segment in URL cannot contain colon"}
	}
	if strings.has_prefix(rest, "//") && (url.scheme != "" || !strings.has_prefix(rest, "///")) {
		raw, _, _ := cut(rest[2:], '/')
		rest = rest[2 + len(raw):]
		at := strings.last_index_byte(raw, '@')
		host, port, e := hostname(raw[at + 1:], url.scheme, a)
		if e.message != "" || e.oom do return {}, e
		url.host, url.port = host, port
		if at >= 0 {
			url.userinfo = true
			user := raw[:at]
			for b in transmute([]byte)user {
				if !unreserved(b) && strings.index_byte(":!$&'()*+,;=%@", b) < 0 do return {}, {message = "net/url: invalid userinfo"}
			}
			name, password, _ := cut(user, ':')
			_, ne := url_unescape(name, .User, a)
			if ne.message != "" || ne.oom do return {}, ne
			_, pe := url_unescape(password, .User, a)
			if pe.message != "" || pe.oom do return {}, pe
		}
	}
	path, pe := url_unescape(rest, .Path, a)
	if pe.message != "" || pe.oom do return {}, pe
	url.path, url.raw_path = path, rest
	return url, {}
}

redact_userinfo :: proc(s: string, a: mem.Allocator) -> (string, mem.Allocator_Error) {
	start := 0
	scheme_end := strings.index(s, "://")
	if scheme_end >= 0 && strings.index_any(s[:scheme_end], "/?#") < 0 {
		start = scheme_end + 3
	} else if strings.has_prefix(s, "//") {
		start = 2
	}
	end := strings.index_any(s[start:], "/?#")
	if end < 0 do end = len(s) - start
	at := strings.last_index_byte(s[start:start + end], '@')
	if at < 0 do return s, nil
	return strings.concatenate({s[:start], "[REDACTED]", s[start + at:]}, a)
}

parse_url :: proc(s: string, a: mem.Allocator) -> (URL, fault.Error) {
	part, fragment, _ := cut(s, '#')
	url, e := parse_url_base(part, a)
	if e.message == "" && !e.oom {
		url.fragment, e = url_unescape(fragment, .Path, a)
		part = s
	}
	if e.oom do return {}, fault.out_of_memory()
	if e.message == "" do return url, {}
	redacted, ae := redact_userinfo(part, a)
	if ae != nil do return {}, fault.out_of_memory()
	q, qe := gostd.quote(redacted, a)
	if qe != nil do return {}, fault.out_of_memory()
	subject := ""
	if e.quote_subject {
		quoted, se := gostd.quote(e.subject, a)
		if se != nil do return {}, fault.out_of_memory()
		subject = quoted
	}
	suffix := " in host name" if e.message == "invalid character " else ""
	return {}, provider.message(1, {"parse ", q, ": ", e.message, subject, suffix}, a)
}

canonical_endpoint :: proc(name: string, url: URL, allow_loopback: bool, a: mem.Allocator) -> (string, fault.Error) {
	if url.scheme == "" || url.host == "" do return "", provider.message(1, {"BWS ", name, " endpoint must be an absolute URL"}, a)
	host, ae := lower_url(url.host, a)
	if ae != nil do return "", fault.out_of_memory()
	if url.scheme != "https" && !(allow_loopback && url.scheme == "http" && is_loopback(host)) {
		return "", provider.message(1, {"BWS ", name, " endpoint must use HTTPS"}, a)
	}
	if url.userinfo || url.query != "" || url.fragment != "" {
		return "", provider.message(1, {"BWS ", name, " endpoint must not contain userinfo, query, or fragment"}, a)
	}
	port := url.port
	if (url.scheme == "https" && port == "443") || (url.scheme == "http" && port == "80") do port = ""
	raw := url.raw_path
	for b in transmute([]byte)raw {
		if !url_safe(b, .Path) && strings.index_byte("!'()*[]%", b) < 0 {
			raw = ""
			break
		}
	}
	if raw == "" && url.path != "*" {
		escaped, pe := url_escape(url.path, .Path, a)
		if pe != nil do return "", fault.out_of_memory()
		raw = escaped
	} else if url.path == "*" && raw == "" {
		raw = "*"
	}
	safe_path, pe := url_escape(strings.trim_right(raw, "/"), .Path, a)
	if pe != nil do return "", fault.out_of_memory()
	safe_host, he := url_escape(host, .Host, a)
	if he != nil do return "", fault.out_of_memory()
	brackets := strings.index_byte(host, ':') >= 0
	text, te := strings.concatenate({url.scheme, "://", "[" if brackets else "", safe_host, "]" if brackets else "", ":" if port != "" else "", port, safe_path}, a)
	if te != nil do return "", fault.out_of_memory()
	return text, {}
}
