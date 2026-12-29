package iroh_peers

import "core:crypto"
import "core:crypto/ed25519"
import "core:mem"
import "core:strings"

import "../../fault"

CONFIG_KEY :: "sync.iroh.v1"
BAD_NAME :: "Peer name must be 1 to 64 letters, digits, \".\", \"_\" or \"-\" and start with a letter or digit."
BAD_ID :: "Peer id must be the 64 hex digits printed by 'kinko peer id'."
INVALID_STATE :: "Encrypted peer settings are invalid."
MAX_PEERS :: 256

Id :: distinct [32]byte
Peer :: struct { name: string, id: Id }
State :: struct {
	present: bool,
	key: [32]byte,
	peers: [dynamic]Peer,
	allocator: mem.Allocator,
}

@(private)
hex_digit :: proc(c: byte) -> (byte, bool) {
	switch {
	case c >= '0' && c <= '9': return c - '0', true
	case c >= 'a' && c <= 'f': return c - 'a' + 10, true
	case c >= 'A' && c <= 'F': return c - 'A' + 10, true
	}
	return 0, false
}

parse_id :: proc(s: string) -> (Id, bool) {
	if len(s) != 64 do return {}, false
	id: Id
	for _, i in id {
		hi, hi_ok := hex_digit(s[2*i])
		lo, lo_ok := hex_digit(s[2*i+1])
		if !hi_ok || !lo_ok do return {}, false
		id[i] = hi * 16 + lo
	}
	if !valid_id(&id) do return {}, false
	return id, true
}

valid_id :: proc(id: ^Id) -> bool {
	key: ed25519.Public_Key
	return ed25519.public_key_set_bytes(&key, id[:]) && key._is_valid
}

id_text :: proc(id: Id) -> [64]byte {
	hex := "0123456789abcdef"
	out: [64]byte
	for b, i in id {
		out[2*i] = hex[b >> 4]
		out[2*i+1] = hex[b & 15]
	}
	return out
}

@(private)
alphanumeric :: proc(b: byte) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9')
}

check_name :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 64 || !alphanumeric(s[0]) do return false
	for i in 1..<len(s) {
		b := s[i]
		if !alphanumeric(b) && b != '.' && b != '_' && b != '-' do return false
	}
	return true
}

key_present :: proc(key: ^[32]byte) -> bool {
	zero: [32]byte
	return crypto.compare_constant_time(key[:], zero[:]) == 0
}

public_id :: proc(key: ^[32]byte) -> Id {
	assert(key_present(key))
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	ok := ed25519.private_key_set_bytes(&priv, key[:])
	assert(ok)
	out: Id
	ed25519.private_key_public_bytes(&priv, out[:])
	return out
}

destroy :: proc(s: ^State) {
	crypto.zero_explicit(&s.key, size_of(s.key))
	for p in s.peers do delete(p.name, s.allocator)
	delete(s.peers)
	s^ = {}
}

@(private)
position :: proc(s: ^State, name: string) -> int {
	for p, i in s.peers {
		if p.name >= name do return i
	}
	return len(s.peers)
}

// The returned name borrows the state's storage until removal or destruction.
find :: proc(s: ^State, name: string) -> (Peer, bool) {
	i := position(s, name)
	if i < len(s.peers) && s.peers[i].name == name do return s.peers[i], true
	return {}, false
}

allow :: proc(s: ^State, name: string, id: Id) -> (bool, fault.Error) {
	if !check_name(name) do return false, fault.fixed(11, BAD_NAME)
	candidate := id
	if !valid_id(&candidate) do return false, fault.fixed(11, BAD_ID)
	if s.present && public_id(&s.key) == id do return false, fault.fixed(11, "That is the id of this device.")
	i := position(s, name)
	if i < len(s.peers) && s.peers[i].name == name {
		if s.peers[i].id == id do return false, {}
		return false, name_error({"Peer \"", name, "\" already has another id. Revoke it first."}, s.allocator)
	}
	for p in s.peers {
		if p.id == id do return false, name_error({"This id is already allowed as \"", p.name, "\"."}, s.allocator)
	}
	if len(s.peers) == MAX_PEERS do return false, fault.fixed(11, "Too many allowed peers.")
	owned, clone_err := strings.clone(name, s.allocator)
	if clone_err != nil do return false, fault.out_of_memory()
	if _, err := append(&s.peers, Peer{owned, id}); err != nil {
		delete(owned, s.allocator)
		return false, fault.out_of_memory()
	}
	for j := len(s.peers) - 1; j > i; j -= 1 {
		s.peers[j] = s.peers[j-1]
	}
	s.peers[i] = {owned, id}
	return true, {}
}

revoke :: proc(s: ^State, name: string) -> fault.Error {
	if !check_name(name) do return fault.fixed(11, BAD_NAME)
	i := position(s, name)
	if i == len(s.peers) || s.peers[i].name != name {
		return name_error({"No allowed peer named \"", name, "\"."}, s.allocator)
	}
	delete(s.peers[i].name, s.allocator)
	ordered_remove(&s.peers, i)
	return {}
}

@(private)
name_error :: proc(parts: []string, a: mem.Allocator) -> fault.Error {
	text, err := strings.concatenate(parts, a)
	if err != nil do return fault.out_of_memory()
	return {kind = .Invalid, code = 11, text = text, allocator = a}
}
