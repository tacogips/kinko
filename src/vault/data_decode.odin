package vault

import "core:mem"
import "core:strings"
import "../fault"
import "../gostd"

@(private)
Decode_Status :: enum { Ok, Use_Document, Out_Of_Memory }

@(private)
Data_Decoder :: struct {
	remaining: string,
	allocator: mem.Allocator,
	counts: [dynamic]int,
	next_count: int,
}

@(private)
Data_Text :: struct { quoted: string, ascii: bool }

@(private)
trim_json_space :: proc(r: ^Data_Decoder) {
	i := 0
	for i < len(r.remaining) {
		b := r.remaining[i]
		if b != ' ' && b != '\t' && b != '\r' && b != '\n' do break
		i += 1
	}
	r.remaining = r.remaining[i:]
}

@(private)
consume_json_byte :: proc(r: ^Data_Decoder, b: byte) -> bool {
	trim_json_space(r)
	if len(r.remaining) == 0 || r.remaining[0] != b do return false
	r.remaining = r.remaining[1:]
	return true
}

@(private)
consume_null :: proc(r: ^Data_Decoder) -> bool {
	trim_json_space(r)
	if !strings.has_prefix(r.remaining, "null") do return false
	r.remaining = r.remaining[4:]
	return true
}

@(private)
take_data_text :: proc(r: ^Data_Decoder) -> (Data_Text, bool) {
	trim_json_space(r)
	s := r.remaining
	if len(s) == 0 || s[0] != '"' do return {}, false
	ascii := true
	for i := 1; i < len(s); i += 1 {
		b := s[i]
		switch {
		case b == '"':
			r.remaining = s[i+1:]
			return {s[:i+1], ascii}, true
		case b == '\\':
			ascii = false
			i += 1
		case b < 32: return {}, false
		case b >= 128: ascii = false
		}
	}
	return {}, false
}

@(private)
own_data_text :: proc(token: Data_Text, a: mem.Allocator) -> (string, Decode_Status) {
	text: string
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	if token.ascii {
		text = token.quoted[1:len(token.quoted)-1]
	} else {
		err := gostd.json_parse(&doc, transmute([]byte)token.quoted, a)
		switch err.kind {
		case .Out_Of_Memory: return "", .Out_Of_Memory
		case .Syntax, .Type:
			gostd.json_error_destroy(&err)
			return "", .Use_Document
		case .None: text = doc.root.text
		}
	}
	owned, ae := strings.clone(text, a)
	if ae != nil do return "", .Out_Of_Memory
	return owned, .Ok
}

@(private)
clear_data_map :: proc(dst: ^$M/map[string]$V, a: mem.Allocator) {
	when M == Scope { destroy_scope(dst, a) }
	else when M == Profiles { destroy_profiles(dst, a) }
	else { destroy_paths(dst, a) }
}

// A nil destination counts each object's members in input order. The second
// pass reserves those maps and owns each decoded string directly in its entry.
// Unsupported shapes and bad syntax go through the compatibility decoder.
@(private)
walk_data_map :: proc(r: ^Data_Decoder, dst: ^$M/map[string]$V) -> Decode_Status {
	if consume_null(r) {
		if dst != nil do clear_data_map(dst, r.allocator)
		return .Ok
	}
	if !consume_json_byte(r, '{') do return .Use_Document

	count_index := r.next_count
	r.next_count += 1
	if dst == nil {
		if _, ae := append(&r.counts, 0); ae != nil do return .Out_Of_Memory
	} else if reserve_entries(dst, r.counts[count_index], r.allocator) != nil {
		return .Out_Of_Memory
	}
	if consume_json_byte(r, '}') do return .Ok

	count := 0
	for {
		key, key_ok := take_data_text(r)
		if !key_ok || !consume_json_byte(r, ':') do return .Use_Document
		value: ^V
		if dst != nil {
			owned, status := own_data_text(key, r.allocator)
			if status != .Ok do return status
			_, slot, inserted, ae := map_entry(dst, owned)
			if !inserted || ae != nil do discard_text(owned, r.allocator)
			if ae != nil do return .Out_Of_Memory
			value = slot
		}

		when V == string {
			text: string
			if !consume_null(r) {
				token, value_ok := take_data_text(r)
				if !value_ok do return .Use_Document
				if dst != nil {
					status: Decode_Status
					text, status = own_data_text(token, r.allocator)
					if status != .Ok do return status
				}
			}
			if dst != nil {
				discard_text(value^, r.allocator)
				value^ = text
			}
		} else {
			if dst != nil do clear_data_map(value, r.allocator)
			if status := walk_data_map(r, value); status != .Ok do return status
		}
		count += 1
		if consume_json_byte(r, '}') do break
		if !consume_json_byte(r, ',') do return .Use_Document
	}
	if dst == nil do r.counts[count_index] = count
	return .Ok
}

@(private)
walk_vault_data :: proc(r: ^Data_Decoder, data: ^Vault_Data) -> Decode_Status {
	if consume_null(r) do return .Ok
	if !consume_json_byte(r, '{') do return .Use_Document
	if consume_json_byte(r, '}') do return .Ok
	for {
		key, ok := take_data_text(r)
		if !ok || !key.ascii || !consume_json_byte(r, ':') do return .Use_Document
		field := key.quoted[1:len(key.quoted)-1]
		status: Decode_Status
		if field_matches(field, "profiles") {
			status = walk_data_map(r, &data.profiles if data != nil else (^Profiles)(nil))
		} else if field_matches(field, "shared") {
			status = walk_data_map(r, &data.shared if data != nil else (^Scope)(nil))
		} else {
			return .Use_Document
		}
		if status != .Ok do return status
		if consume_json_byte(r, '}') do return .Ok
		if !consume_json_byte(r, ',') do return .Use_Document
	}
}

@(private)
end_data_document :: proc(r: ^Data_Decoder, status: Decode_Status) -> Decode_Status {
	if status != .Ok do return status
	trim_json_space(r)
	return .Ok if r.remaining == "" else .Use_Document
}

// Decode vault plaintext into independently owned maps and strings. The input
// is borrowed only for this call and may be wiped as soon as it returns.
decode_vault :: proc(raw: []byte, a: mem.Allocator) -> (Vault_Data, fault.Error) {
	r := Data_Decoder{remaining = string(raw), allocator = a}
	r.counts.allocator = a
	defer delete(r.counts)
	status := end_data_document(&r, walk_vault_data(&r, nil))
	if status == .Use_Document do return decode_vault_document(raw, a)
	if status == .Out_Of_Memory do return {}, fault.out_of_memory()
	r.remaining, r.next_count = string(raw), 0
	data := Vault_Data{allocator = a}
	status = end_data_document(&r, walk_vault_data(&r, &data))
	if status == .Ok {
		done := reserve_entries(&data.profiles, 0, a) == nil && reserve_entries(&data.shared, 0, a) == nil
		if done do return data, {}
		status = .Out_Of_Memory
	}
	destroy_vault(&data)
	if status == .Use_Document do return decode_vault_document(raw, a)
	return {}, fault.out_of_memory()
}

@(private)
decode_config :: proc(raw: []byte, a: mem.Allocator) -> (Config, fault.Error) {
	r := Data_Decoder{remaining = string(raw), allocator = a}
	r.counts.allocator = a
	defer delete(r.counts)
	status := end_data_document(&r, walk_data_map(&r, (^Scope)(nil)))
	if status == .Use_Document do return decode_config_document(raw, a)
	if status == .Out_Of_Memory do return {}, fault.out_of_memory()
	r.remaining, r.next_count = string(raw), 0
	config := Config{allocator = a}
	status = end_data_document(&r, walk_data_map(&r, &config.values))
	if status == .Ok && reserve_entries(&config.values, 0, a) == nil do return config, {}
	destroy_config(&config)
	if status == .Use_Document do return decode_config_document(raw, a)
	return {}, fault.out_of_memory()
}
