#+test
package parity_iroh_formats

import "core:crypto"
import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import peers "../../../src/iroh/peers"
import "../../../src/secret"
import "../../fixture"

PUBLIC_ID :: "03a107bff3ce10be1d70dd18e74bc09967e4d6309ba50d5f1ddc8664125531b8"
SECOND_ID :: "fd1724385aa0c75b64fb78cd602fa1d991fdebf76b13c58ed702eac835e9f618"
KEY_B64 :: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
STATE :: #load("../../vectors/iroh-formats/state.json", string)
POINTS :: #load("../../vectors/iroh-formats/points.txt", string)
PEER :: `{"name":"laptop","id":"` + SECOND_ID + `"}`
PREFIX :: `{"format":1,"secret_key":"` + KEY_B64 + `","peers":`
EMPTY_PEERS :: PREFIX + `[]}`

fixture_key :: proc(out: ^[32]byte) {
	for i in 0..<len(out^) do out[i] = byte(i)
}

Fail_Alloc :: struct { backing: mem.Allocator, fail_at, seen: int }

fail_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, align: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Fail_Alloc)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		f.seen += 1
		if f.fail_at == f.seen do return nil, .Out_Of_Memory
	}
	return f.backing.procedure(f.backing.data, mode, size, align, old, old_size, loc)
}

@(test)
id_and_name_vectors :: proc(t: ^testing.T) {
	a := context.temp_allocator
	lines, ae := strings.split(POINTS, "\n", a)
	if !testing.expect(t, ae == nil && len(lines) == 7) do return
	defer delete(lines, a)
	key: [32]byte
	defer crypto.zero_explicit(&key, size_of(key))
	fixture_key(&key)
	text := peers.id_text(peers.public_id(&key))
	testing.expect(t, string(text[:]) == lines[0] && lines[0] == PUBLIC_ID)
	for i in 0..<len(key) do key[i] = 9
	text = peers.id_text(peers.public_id(&key))
	testing.expect(t, string(text[:]) == lines[1] && lines[1] == SECOND_ID)
	upper, upper_err := strings.to_upper(SECOND_ID, a)
	if !testing.expect(t, upper_err == nil) do return
	defer delete(upper, a)
	id, ok := peers.parse_id(upper)
	text = peers.id_text(id)
	testing.expect(t, ok && string(text[:]) == SECOND_ID)
	for bad in ([?]string{"", "abc", SECOND_ID + "0", " " + SECOND_ID, "z" + SECOND_ID[1:],
	                       lines[2][:64], lines[3][:64], lines[4][:64], lines[5][:64]}) {
		_, parsed := peers.parse_id(bad)
		testing.expect(t, !parsed)
	}
	long := [65]byte{}
	for &b in long do b = 'a'
	testing.expect(t, peers.check_name(string(long[:64])))
	testing.expect(t, !peers.check_name(string(long[:])))
	testing.expect(t, peers.check_name("9.alpha_B-2"))
	for name in ([?]string{"", "-n", "_n", ".n", "a\nb", "a\x1b", "a b", "a/b", "a\"", "é"}) {
		testing.expect(t, !peers.check_name(name))
	}
}

@(test)
strict_peer_state :: proc(t: ^testing.T) {
	a := context.allocator
	s: peers.State
	defer peers.destroy(&s)
	if err := peers.decode("", &s, a); !testing.expect(t, err.kind == .None && !s.present && len(s.peers) == 0) do return
	peers.destroy(&s)
	if err := peers.decode(STATE, &s, a); !testing.expect(t, err.kind == .None && s.present && len(s.peers) == 1) do return
	key: [32]byte
	defer crypto.zero_explicit(&key, size_of(key))
	fixture_key(&key)
	testing.expect(t, s.key == key)
	p, found := peers.find(&s, "laptop")
	id, ok := peers.parse_id(SECOND_ID)
	testing.expect(t, found && ok && p.id == id)
	peers.destroy(&s)
	testing.expect(t, s.key == {} && s.peers == nil && !s.present)

	for input in ([?]string{
		" ", "{}", "null", "[]", STATE + "0", STATE[:len(STATE)-1],
		`{"format":2,"secret_key":"` + KEY_B64 + `","peers":[]}`,
		`{"format":1.0,"secret_key":"` + KEY_B64 + `","peers":[]}`,
		`{"format":1,"format":1,"peers":[]}`,
		`{"format":1,"secret_key":"` + KEY_B64 + `","peers":[],"unknown":null}`,
		`{"format":1,"secret_key":7,"peers":[]}`,
		`{"format":1,"secret_key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","peers":[]}`,
		`{"format":1,"secret_key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9=","peers":[]}`,
		`{"format":1,"secret_key":"` + KEY_B64[:43] + `","peers":[]}`,
		PREFIX + `null}`, PREFIX + `[0]}`,
		PREFIX + `[{"name":"-bad","id":"` + SECOND_ID + `"}]}`,
		PREFIX + `[{"name":"good","id":"invalid"}]}`,
		PREFIX + `[{"name":"good","name":"other"}]}`,
		PREFIX + `[{"name":"good","extra":"` + SECOND_ID + `"}]}`,
		PREFIX + `[` + PEER + `,` + PEER + `]}`,
		PREFIX + `[` + PEER + `,{"name":"aaa","id":"` + PUBLIC_ID + `"}]}`,
		PREFIX + `[` + PEER + `,{"name":"zzz","id":"` + SECOND_ID + `"}]}`,
	}) {
		err := peers.decode(input, &s, a)
		testing.expect(t, err.code == 14 && err.text == peers.INVALID_STATE)
		fault.destroy(&err)
		testing.expect(t, !s.present && s.key == {} && s.peers == nil)
		peers.destroy(&s)
	}
	buffer, ae := make([]byte, peers.MAX_STATE+1, a)
	if !testing.expect(t, ae == nil) do return
	defer delete(buffer, a)
	copy(buffer, EMPTY_PEERS)
	for &b in buffer[len(EMPTY_PEERS):] do b = ' '
	testing.expect(t, peers.decode(string(buffer[:peers.MAX_STATE]), &s, a).kind == .None)
	peers.destroy(&s)
	testing.expect(t, peers.decode(string(buffer), &s, a).code == 14)
}

@(test)
state_wipes_at_every_allocation_failure :: proc(t: ^testing.T) {
	key: [32]byte
	defer crypto.zero_explicit(&key, size_of(key))
	fixture_key(&key)
	needles := [?][]byte{key[:], transmute([]byte)string(KEY_B64), transmute([]byte)string(STATE)}
	for encode in ([?]bool{false, true}) {
		allocations := 0
		for index := 0; index <= allocations; index += 1 {
			w: fixture.Wiping
			wiping := fixture.wiping_allocator(&w, needles[:])
			fail := Fail_Alloc{backing = wiping, fail_at = index}
			a := mem.Allocator{fail_allocation, &fail}
			state: peers.State
			defer peers.destroy(&state)
			err: fault.Error
			if encode {
				setup := peers.decode(STATE, &state, context.allocator)
				if !testing.expect(t, setup.kind == .None) do return
				out: secret.Secret
				secret.init(&out, a)
				err = peers.encode(&state, &out)
				if index == 0 {
					testing.expect(t, secret.view(&out) == STATE)
				} else {
					testing.expect(t, out.used == 0)
				}
				secret.destroy(&out)
			} else {
				err = peers.decode(STATE, &state, a)
				testing.expect(t, state.present == (index == 0))
			}
			if index == 0 do allocations = fail.seen
			testing.expect(t, err.kind == (.None if index == 0 else .Out_Of_Memory))
			fault.destroy(&err)
			peers.destroy(&state)
			testing.expect(t, state.key == {} && !w.failed && w.blocks == nil)
			testing.expect(t, allocations > 0)
		}
	}
}
