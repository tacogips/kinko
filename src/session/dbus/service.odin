package dbus

import "core:strings"

import "../../fault"

@(private)
SERVICE_PATH :: "/org/freedesktop/secrets"
@(private)
SERVICE :: "org.freedesktop.Secret.Service"
@(private)
COLLECTION :: "org.freedesktop.Secret.Collection"
@(private)
ITEM :: "org.freedesktop.Secret.Item"
@(private)
SESSION :: "org.freedesktop.Secret.Session"
@(private)
LOGIN :: "/org/freedesktop/secrets/collection/login"
@(private)
DEFAULT :: "/org/freedesktop/secrets/aliases/default"

@(private)
open_session :: proc(c: ^Client) -> (Message, string, fault.Error) {
	w: Writer
	start := begin_call(&w, c, SECRETS, SERVICE_PATH, SERVICE, "OpenSession", "sv")
	defer writer_destroy(&w)
	put_text(&w, "plain")
	put_sig(&w, "s")
	put_text(&w, "")
	m, err := invoke(c, &w, start)
	if err.kind != .None do return {}, "", err
	r := body_reader(m, "vo")
	i := 0
	skip_value(&r, "v", &i, 0)
	path := get_path(&r)
	if !at_end(r) || path == "/" {
		free_message(c, &m)
		return {}, "", protocol_error(c)
	}
	return m, path, {}
}

@(private)
close_session :: proc(c: ^Client, path: string) {
	if c.broken do return
	e := call_empty(c, SECRETS, path, SESSION, "Close")
	fault.destroy(&e)
}

@(private)
collection_path :: proc(c: ^Client) -> (string, fault.Error) {
	m, err := call_text(c, SECRETS, SERVICE_PATH, "org.freedesktop.DBus.Properties", "Get", SERVICE, "Collections")
	defer free_message(c, &m)
	// Go falls back to the alias if reading the Collections property fails.
	if err.kind != .None {
		if c.broken || err.kind == .Out_Of_Memory do return "", err
		fault.destroy(&err)
		return DEFAULT, {}
	}
	r := body_reader(m, "v")
	if get_sig(&r) != "ao" do return "", protocol_error(c)
	paths := get_array(&r, 4)
	selected := DEFAULT
	for !paths.failed && paths.pos < len(paths.data) {
		if get_path(&paths) == LOGIN do selected = LOGIN
	}
	if !at_end(r) || !at_end(paths) do return "", protocol_error(c)
	return selected, {}
}

@(private)
prompt :: proc(c: ^Client, path, sender: string) -> (Message, fault.Error) {
	rule, ae := strings.concatenate({"type='signal',interface='", PROMPT, "',path='", path, "'"}, c.allocator)
	if ae != nil do return {}, fault.out_of_memory()
	defer delete(rule, c.allocator)
	if err := call_empty(c, BUS, BUS_PATH, BUS, "AddMatch", rule); err.kind != .None do return {}, err
	defer if !c.broken {
		err := call_empty(c, BUS, BUS_PATH, BUS, "RemoveMatch", rule)
		if err.kind != .None do c.broken = true
		fault.destroy(&err)
	}
	c.prompt_path, c.prompt_sender = path, sender
	defer {
		c.prompt_path, c.prompt_sender = "", ""
		free_message(c, &c.prompt_signal)
	}

	reply, err := call_text(c, SECRETS, path, PROMPT, "Prompt", "")
	defer free_message(c, &reply)
	if err.kind != .None do return {}, err
	if !at_end(body_reader(reply, "")) || reply.sender != sender do return {}, protocol_error(c)
	if c.prompt_signal.kind != 0 {
		out := c.prompt_signal
		c.prompt_signal = {}
		return out, {}
	}
	for {
		m, e := receive(c)
		if e.kind != .None do return {}, e
		if is_completion(c, m) do return m, {}
		free_message(c, &m)
	}
}

@(private)
Path_List :: struct { count: int, first: string }

@(private)
append_paths :: proc(r: ^Reader, list: ^Path_List) {
	a := get_array(r, 4)
	for !a.failed && a.pos < len(a.data) {
		path := get_path(&a)
		if list.count == 0 do list.first = path
		list.count += 1
	}
	if !at_end(a) do r.failed = true
}

@(private)
unlock_path :: proc(c: ^Client, path: string) -> fault.Error {
	w: Writer
	start := begin_call(&w, c, SECRETS, SERVICE_PATH, SERVICE, "Unlock", "ao")
	defer writer_destroy(&w)
	array := start_array(&w, 4)
	put_text(&w, path)
	end_array(&w, array)
	m, err := invoke(c, &w, start)
	defer free_message(c, &m)
	if err.kind != .None do return err
	r := body_reader(m, "aoo")
	list: Path_List
	append_paths(&r, &list)
	prompt_path := get_path(&r)
	if !at_end(r) do return protocol_error(c)
	dismissed := false
	if prompt_path != "/" {
		completed, e := prompt(c, prompt_path, m.sender)
		defer free_message(c, &completed)
		if e.kind != .None do return e
		p := body_reader(completed, "bv")
		dismissed = get_bool(&p)
		at := p.pos
		sig := get_sig(&p)
		if sig == "ao" && !dismissed {
			prompted: Path_List
			append_paths(&p, &prompted)
			if list.count == 0 && prompted.first == path do list.first = path
			list.count += prompted.count
		} else {
			p.pos = at
			i := 0
			skip_value(&p, "v", &i, 0)
		}
		if !at_end(p) do return protocol_error(c)
	}
	if dismissed || list.count != 1 || (path != DEFAULT && list.first != path) {
		msg, ae := strings.concatenate({"failed to unlock correct collection '", path, "'"}, context.allocator)
		if ae != nil do return fault.out_of_memory()
		return {code = 1, kind = .Other, text = msg, allocator = context.allocator}
	}
	return {}
}

@(private)
attributes :: proc(w: ^Writer, service, account: string) {
	a := start_array(w, 8)
	put_text(w, "username")
	put_text(w, account)
	align_write(w, 8)
	put_text(w, "service")
	put_text(w, service)
	end_array(w, a)
}

@(private)
find :: proc(c: ^Client, service, account: string) -> (Message, string, fault.Error) {
	collection, err := collection_path(c)
	if err.kind != .None do return {}, "", err
	if e := unlock_path(c, collection); e.kind != .None do return {}, "", e
	w: Writer
	start := begin_call(&w, c, SECRETS, collection, COLLECTION, "SearchItems", "a{ss}")
	defer writer_destroy(&w)
	attributes(&w, service, account)
	m, e := invoke(c, &w, start)
	if e.kind != .None do return {}, "", e
	r := body_reader(m, "ao")
	list: Path_List
	append_paths(&r, &list)
	if !at_end(r) {
		free_message(c, &m)
		return {}, "", protocol_error(c)
	}
	if list.count == 0 {
		free_message(c, &m)
		return {}, "", fault.fixed(1, "secret not found in keyring", .Not_Found)
	}
	return m, list.first, {}
}

get_secret :: proc(c: ^Client, service, account: string, out: []byte) -> (int, fault.Error) {
	found, item, err := find(c, service, account)
	defer free_message(c, &found)
	if err.kind != .None do return 0, err

	opened, session, e := open_session(c)
	defer free_message(c, &opened)
	if e.kind != .None do return 0, e
	defer close_session(c, session)
	if e = unlock_path(c, item); e.kind != .None do return 0, e

	w: Writer
	start := begin_call(&w, c, SECRETS, item, ITEM, "GetSecret", "o")
	defer writer_destroy(&w)
	put_text(&w, session)
	m, get_err := invoke(c, &w, start)
	defer free_message(c, &m)
	if get_err.kind != .None do return 0, get_err

	r := body_reader(m, "(oayays)")
	got_session := get_path(&r)
	_ = read_bytes(&r)
	value := read_bytes(&r)
	_ = get_text(&r)
	if !at_end(r) || got_session != session do return 0, protocol_error(c)
	if len(value) > len(out) do return 0, fault.fixed(1, "secret too long", .Invalid)
	return copy(out, value), {}
}

@(private)
finish_prompt :: proc(c: ^Client, path, sender: string) -> fault.Error {
	if path == "/" do return {}
	m, err := prompt(c, path, sender)
	defer free_message(c, &m)
	if err.kind != .None do return err
	r := body_reader(m, "bv")
	dismissed := get_bool(&r)
	i := 0
	skip_value(&r, "v", &i, 0)
	if !at_end(r) do return protocol_error(c)
	if dismissed do return fault.fixed(1, "prompt dismissed")
	return {}
}

set_secret :: proc(c: ^Client, service, account: string, secret: []byte) -> fault.Error {
	opened, session, err := open_session(c)
	defer free_message(c, &opened)
	if err.kind != .None do return err
	defer close_session(c, session)
	collection, e := collection_path(c)
	if e.kind != .None do return e
	if e = unlock_path(c, collection); e.kind != .None do return e

	label, ae := strings.concatenate({"Password for '", account, "' on '", service, "'"}, c.allocator)
	if ae != nil do return fault.out_of_memory()
	defer delete(label, c.allocator)
	w: Writer
	start := begin_call(&w, c, SECRETS, collection, COLLECTION, "CreateItem", "a{sv}(oayays)b")
	defer writer_destroy(&w)
	properties := start_array(&w, 8)
	put_text(&w, ITEM + ".Label")
	put_sig(&w, "s")
	put_text(&w, label)
	align_write(&w, 8)
	put_text(&w, ITEM + ".Attributes")
	put_sig(&w, "a{ss}")
	attributes(&w, service, account)
	end_array(&w, properties)
	align_write(&w, 8)
	put_text(&w, session)
	put_bytes(&w, nil)
	put_bytes(&w, secret)
	put_text(&w, "text/plain; charset=utf8")
	put_uint(&w, 1)
	m, create_err := invoke(c, &w, start)
	// The outbound message contains the wrap key. Release it before a prompt.
	writer_destroy(&w)
	defer free_message(c, &m)
	if create_err.kind != .None do return create_err
	r := body_reader(m, "oo")
	_ = get_path(&r)
	path := get_path(&r)
	if !at_end(r) do return protocol_error(c)
	return finish_prompt(c, path, m.sender)
}

delete_secret :: proc(c: ^Client, service, account: string) -> fault.Error {
	found, item, err := find(c, service, account)
	defer free_message(c, &found)
	if err.kind != .None do return err
	m, e := call_text(c, SECRETS, item, ITEM, "Delete")
	defer free_message(c, &m)
	if e.kind != .None do return e
	r := body_reader(m, "o")
	path := get_path(&r)
	if !at_end(r) do return protocol_error(c)
	return finish_prompt(c, path, m.sender)
}
