package iroh

import "core:slice"
import "core:strings"

import "../gostd"

RELAY_KEY :: "sync.iroh.relay"
BAD_RELAY :: "sync.iroh.relay must be default, none, loopback or an https URL."

Relay_Mode :: enum u8 { None, Default, Url, Loopback }
Relay :: struct { mode: Relay_Mode, url: string }
Address :: struct { ip: [16]byte, v6: bool, port: u16 }

// The URL borrows text.
parse_relay :: proc(text: string) -> (Relay, bool) {
	s := gostd.trim_space(text)
	switch s {
	case "", "default": return {.Default, ""}, true
	case "none": return {.None, ""}, true
	case "loopback": return {.Loopback, ""}, true
	}
	if len(s) > 254 || !check_relay_url(s) do return {}, false
	return {.Url, s}, true
}

@(private)
letter :: proc(b: byte) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
}

@(private)
digit :: proc(b: byte) -> bool {
	return b >= '0' && b <= '9'
}

@(private)
decimal :: proc(s: string, limit: int) -> bool {
	if len(s) == 0 || len(s) > 5 || (len(s) > 1 && s[0] == '0') do return false
	n := 0
	for i in 0..<len(s) {
		if !digit(s[i]) do return false
		n = n * 10 + int(s[i] - '0')
	}
	return n <= limit
}

@(private)
split_part :: proc(s: string, delimiter: byte) -> (string, string, bool) {
	i := strings.index_byte(s, delimiter)
	if i < 0 do return s, "", false
	return s[:i], s[i+1:], true
}

@(private)
check_host :: proc(text: string) -> bool {
	if len(text) == 0 do return false
	fqdn := text[len(text)-1] == '.'
	host := text[:len(text)-1] if fqdn else text
	if len(host) == 0 || len(host) > 253 do return false

	count := 0
	numeric := !fqdn
	rest := host
	for {
		label, tail, dot := split_part(rest, '.')
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' do return false
		if len(label) >= 4 && (label[0] | 0x20) == 'x' && (label[1] | 0x20) == 'n' &&
		   label[2] == '-' && label[3] == '-' {
			return false
		}
		for i in 0..<len(label) {
			b := label[i]
			if !letter(b) && !digit(b) && b != '-' do return false
		}
		numeric = numeric && decimal(label, 255)
		count += 1
		if !dot do return letter(label[0]) || (numeric && count == 4)
		rest = tail
	}
}

check_relay_url :: proc(s: string) -> bool {
	prefix :: "https://"
	if len(s) > 255 || !strings.has_prefix(s, prefix) do return false
	authority, path, _ := split_part(s[len(prefix):], '/')
	host, port, has_port := split_part(authority, ':')
	if !check_host(host) || (has_port && (!decimal(port, 65535) || port == "0")) do return false
	for i in 0..<len(path) {
		b := path[i]
		if !letter(b) && !digit(b) && b != '-' && b != '.' && b != '_' && b != '~' && b != '/' {
			return false
		}
	}
	return true
}

usable_address :: proc(x: ^Address, loopback: bool) -> bool {
	if x.port == 0 do return false
	ip := &x.ip
	if !x.v6 {
		return (ip[0] == 127) == loopback &&
		       !(ip[0] >= 224 && ip[0] <= 239) &&
		       !(ip[0] == 0 && ip[1] == 0 && ip[2] == 0 && ip[3] == 0) &&
		       !(ip[0] == 255 && ip[1] == 255 && ip[2] == 255 && ip[3] == 255)
	}
	if ip^ == {} || ip[0] == 0xff || (ip[0] == 0xfe && (ip[1] & 0xc0) == 0x80) do return false
	loopback_ip := [16]byte{15 = 1}
	mapped := [12]byte{10 = 255, 11 = 255}
	return (ip^ == loopback_ip) == loopback && !slice.equal(ip[:12], mapped[:])
}
