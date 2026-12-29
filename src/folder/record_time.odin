#+vet explicit-allocators
package folder

import "core:mem"

import "../fault"
import "../gostd"

// The strings borrow from the input or are literals.
@(private)
Time_Fault :: struct { element, at, range, extra: string }

@(private)
time_digit :: proc(b: byte) -> bool {
	return '0' <= b && b <= '9'
}

@(private)
read_time_number :: proc(s: string, width: int) -> (number: int, ok: bool) {
	if len(s) < width do return 0, false
	n := 0
	for b in transmute([]byte)s[:width] {
		if !time_digit(b) do return 0, false
		n = n * 10 + int(b - '0')
	}
	return n, true
}

@(private)
find_time_fault :: proc(value: string) -> Time_Fault {
	if _, ok := read_time_number(value, 4); !ok do return {element = "2006", at = value}
	rest := value[4:]
	parts := [?]struct { separator, element, range: string, low, high: int }{
		{"-", "01", "month", 1, 12},
		{"-", "02", "day", 0, 99}, // The actual day range is checked last.
		{"T", "15", "hour", 0, 23},
		{":", "04", "minute", 0, 59},
		{":", "05", "second", 0, 59},
	}
	for part in parts {
		if len(rest) == 0 || rest[:1] != part.separator do return {element = part.separator, at = rest}
		rest = rest[1:]
		width := 2
		if part.element == "15" && (len(rest) < 2 || !time_digit(rest[1])) do width = 1
		number, ok := read_time_number(rest, width)
		if !ok do return {element = part.element, at = rest}
		if number < part.low || number > part.high do return {range = part.range}
		rest = rest[width:]
	}
	if len(rest) >= 2 && (rest[0] == '.' || rest[0] == ',') && time_digit(rest[1]) {
		i := 2
		for i < len(rest) && time_digit(rest[i]) do i += 1
		rest = rest[i:]
	}
	if len(rest) > 0 && rest[0] == 'Z' {
		rest = rest[1:]
	} else {
		bad_zone := Time_Fault{element = "Z07:00", at = rest}
		if len(rest) < 6 || rest[3] != ':' do return bad_zone
		hour, hour_ok := read_time_number(rest[1:], 2)
		if !hour_ok do return bad_zone
		minute, minute_ok := read_time_number(rest[4:], 2)
		if minute_ok && minute > 60 do return {range = "time zone offset minute"}
		if hour > 24 do return {range = "time zone offset hour"}
		if !minute_ok || (rest[0] != '+' && rest[0] != '-') do return bad_zone
		rest = rest[6:]
	}
	if rest != "" do return {extra = rest}
	// The caller already rejected the timestamp. Only the calendar day remains.
	return {range = "day"}
}

@(private)
time_error :: proc(value: string, a: mem.Allocator) -> fault.Error {
	problem := find_time_fault(value)
	quoted, ae := gostd.quote_time(value, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(quoted, a)
	if problem.range != "" do return message(a, "parsing time ", quoted, ": ", problem.range, " out of range")
	if problem.extra != "" {
		extra, e := gostd.quote_time(problem.extra, a)
		if e != nil do return fault.out_of_memory()
		defer delete(extra, a)
		return message(a, "parsing time ", quoted, ": extra text: ", extra)
	}
	at, e := gostd.quote_time(problem.at, a)
	if e != nil do return fault.out_of_memory()
	defer delete(at, a)
	return message(a, "parsing time ", quoted, " as \"2006-01-02T15:04:05Z07:00\": cannot parse ", at, " as \"", problem.element, "\"")
}
