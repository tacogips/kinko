package cli

import "core:strings"

import "../admin"
import "../fault"
import "../provider"
import sync_run "../sync/run"

@(private)
doctor_descriptor :: proc(table: []provider.Descriptor, name: string) -> ^provider.Descriptor {
	for &row in table {
		if row.name == name && row.doctor != nil do return &row
	}
	return nil
}

@(private)
doctor_requires :: proc(table: []provider.Descriptor, prefix: string) -> fault.Error {
	a := context.allocator
	out: strings.Builder
	out.buf.allocator = a
	defer strings.builder_destroy(&out)
	_, ae := strings.write_string(&out, prefix)
	if ae != nil do return fault.out_of_memory(11)
	first := true
	for row in table {
		if row.doctor == nil do continue
		_, ae = strings.write_string(&out, "--provider=" if first else " or --provider=")
		if ae != nil do return fault.out_of_memory(11)
		_, ae = strings.write_string(&out, row.name)
		if ae != nil do return fault.out_of_memory(11)
		first = false
	}
	_, ae = strings.write_string(&out, ".")
	if ae != nil do return fault.out_of_memory(11)
	return fault.fail(11, strings.to_string(out))
}

@(private)
dispatch_doctor :: proc(s: ^Services, h: ^admin.Host, o: Doctor) -> fault.Error {
	if o.provider == "" do return admin.doctor(h)
	row := doctor_descriptor(s.providers, o.provider)
	if row == nil do return doctor_requires(s.providers, "Doctor provider mode requires ")
	host := sync_host(s, h.rt)
	doctor := sync_run.doctor_host(&host, row, context.allocator)
	return row.doctor(&doctor, {o.provider, o.online, o.check_write, o.yes, o.json}, context.allocator)
}
