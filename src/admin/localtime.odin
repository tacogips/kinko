// TZif parsing and selection borrow the source bytes and allocate nothing.
package admin

import "core:encoding/endian"
import "core:fmt"
import "core:time/datetime"

DAY :: i64(86400)
EPOCH_ORDINAL :: datetime.Ordinal(719163) // 1970-01-01

Zone :: struct { name: string, offset: i64, dst: bool }
Tz_File :: struct {
	times, indexes, types, abbrev: []byte,
	wide:   bool,   // 64-bit times
	footer: string, // POSIX TZ rule, may be empty
}

@(private) take :: proc(rest: ^[]byte, n: int) -> (out: []byte, ok: bool) {
	if n < 0 || n > len(rest) {
		return
	}
	out, rest^ = rest[:n], rest[n:]
	return out, true
}

// parse_tzif accepts and rejects the same files as Go's LoadLocationFromTZData.
parse_tzif :: proc(data: []byte) -> (f: Tz_File, ok: bool) {
	rest := data
	n: [6]int // utc, std, leap, time, type, char
	header :: proc(rest: ^[]byte, n: ^[6]int) -> (version: byte, ok: bool) {
		h := take(rest, 44) or_return
		for &v, i in n {
			v = int(endian.get_u32(h[20 + 4 * i:], .Big) or_return)
		}
		return h[4], true
	}
	if len(data) < 4 || string(data[:4]) != "TZif" {
		return
	}
	version := header(&rest, &n) or_return
	switch version {
	case 0:
	case '2', '3':
		take(&rest, n[3] * 5 + n[4] * 6 + n[5] + n[2] * 8 + n[1] + n[0]) or_return
		header(&rest, &n) or_return // Go checks neither magic nor version here
		f.wide = true
	case:
		return
	}
	size := 8 if f.wide else 4
	f.times = take(&rest, n[3] * size) or_return
	f.indexes = take(&rest, n[3]) or_return
	f.types = take(&rest, n[4] * 6) or_return
	f.abbrev = take(&rest, n[5]) or_return
	take(&rest, n[2] * (size + 4) + n[1] + n[0]) or_return
	if len(rest) > 2 && rest[0] == '\n' && rest[len(rest) - 1] == '\n' {
		f.footer = string(rest[1:len(rest) - 1])
	}
	if n[4] == 0 {
		return
	}
	for i in 0 ..< n[4] {
		if int(f.types[6 * i + 5]) >= n[5] {
			return
		}
	}
	for index in f.indexes {
		if int(index) >= n[4] {
			return
		}
	}
	return f, true
}

@(private) zone_at :: proc(f: ^Tz_File, index: int) -> Zone {
	t := f.types[6 * index:][:6]
	name := string(f.abbrev[t[5]:])
	for c, i in transmute([]byte)name {
		if c == 0 {
			name = name[:i]
			break
		}
	}
	offset, _ := endian.get_i32(t, .Big)
	return {name, i64(offset), t[4] != 0}
}

@(private) time_at :: proc(f: ^Tz_File, i: int) -> i64 {
	if f.wide {
		v, _ := endian.get_i64(f.times[8 * i:], .Big)
		return v
	}
	v, _ := endian.get_i32(f.times[4 * i:], .Big)
	return i64(v)
}

// first_zone is Go's lookupFirstZone, for an instant before the first transition.
@(private) first_zone :: proc(f: ^Tz_File) -> int {
	used := false
	for index in f.indexes {
		used ||= index == 0
	}
	if !used {
		return 0
	}
	if first := int(f.indexes[0]); zone_at(f, first).dst {
		for i := first - 1; i >= 0; i -= 1 {
			if !zone_at(f, i).dst {
				return i
			}
		}
	}
	for i in 0 ..< len(f.types) / 6 {
		if !zone_at(f, i).dst {
			return i
		}
	}
	return 0
}

// lookup returns the zone in effect at sec > 0.
lookup :: proc(f: ^Tz_File, sec: i64) -> Zone {
	count := len(f.indexes)
	index := 0 // without transitions Go uses the first zone for all time
	if count > 0 {
		if sec < time_at(f, 0) {
			return zone_at(f, first_zone(f))
		}
		lo, hi := 0, count
		for hi - lo > 1 {
			m := (lo + hi) / 2
			if sec < time_at(f, m) {
				hi = m
			} else {
				lo = m
			}
		}
		index = int(f.indexes[lo])
		if lo < count - 1 {
			return zone_at(f, index)
		}
	}
	if zone, ok := footer_zone(f.footer, sec); ok {
		return zone
	}
	return zone_at(f, index)
}

@(private) Rule :: struct { kind: enum { Julian, Day, Month }, day, week, month, time: i64 }

// footer_zone is Go's tzset. An invalid rule is not an error; the last transition then applies.
footer_zone :: proc(rule: string, sec: i64) -> (zone: Zone, ok: bool) {
	s := rule
	std, dst: Zone
	std.name = tz_name(&s) or_return
	std.offset = -(tz_offset(&s) or_return)
	if s == "" || s[0] == ',' {
		return std, true // Go ignores the text after the comma
	}
	dst.name = tz_name(&s) or_return
	dst.dst = true
	dst.offset = std.offset + 3600
	if s != "" && s[0] != ',' {
		dst.offset = -(tz_offset(&s) or_return) // ';' directly after the name is part of the name
	}
	if s == "" {
		s = ",M3.2.0,M11.1.0"
	}
	if s[0] != ',' && s[0] != ';' {
		return
	}
	s = s[1:]
	start := tz_rule(&s) or_return
	if s == "" || s[0] != ',' {
		return
	}
	s = s[1:]
	end := tz_rule(&s) or_return
	if s != "" {
		return
	}
	date, _ := datetime.ordinal_to_date(EPOCH_ORDINAL + sec / DAY)
	first, _ := datetime.date_to_ordinal({date.year, 1, 1})
	in_year := sec - (first - EPOCH_ORDINAL) * DAY
	a := rule_seconds(date.year, start, std.offset)
	b := rule_seconds(date.year, end, dst.offset)
	if b < a { // southern hemisphere
		a, b = b, a
		std, dst = dst, std
	}
	return dst if a <= in_year && in_year < b else std, true
}

@(private) tz_name :: proc(s: ^string) -> (name: string, ok: bool) {
	if s^ != "" && s[0] == '<' {
		for i in 1 ..< len(s) {
			if s[i] == '>' {
				name, s^ = s[1:i], s[i + 1:]
				return name, true
			}
		}
		return
	}
	i := 0
	loop: for ; i < len(s); i += 1 {
		switch s[i] {
		case '0' ..= '9', ',', '-', '+':
			break loop
		}
	}
	name, s^ = s[:i], s[i:]
	return name, i >= 3
}

@(private) tz_number :: proc(s: ^string, low, high: i64) -> (n: i64, ok: bool) {
	i := 0
	for ; i < len(s) && '0' <= s[i] && s[i] <= '9'; i += 1 {
		n = n * 10 + i64(s[i] - '0')
		if n > high {
			return
		}
	}
	s^ = s[i:]
	return n, i > 0 && n >= low
}

@(private) tz_offset :: proc(s: ^string) -> (offset: i64, ok: bool) {
	if s^ == "" {
		return
	}
	negative := s[0] == '-'
	if negative || s[0] == '+' {
		s^ = s[1:]
	}
	offset = 3600 * (tz_number(s, 0, 24 * 7) or_return)
	for unit in ([2]i64{60, 1}) {
		if s^ == "" || s[0] != ':' {
			break
		}
		s^ = s[1:]
		offset += unit * (tz_number(s, 0, 59) or_return)
	}
	return -offset if negative else offset, true
}

@(private) tz_rule :: proc(s: ^string) -> (r: Rule, ok: bool) {
	if s^ == "" {
		return
	}
	dot :: proc(s: ^string) -> bool {
		if s^ == "" || s[0] != '.' {
			return false
		}
		s^ = s[1:]
		return true
	}
	switch s[0] {
	case 'J':
		s^ = s[1:]
		r.day = tz_number(s, 1, 365) or_return
	case 'M':
		s^ = s[1:]
		r.kind = .Month
		r.month = tz_number(s, 1, 12) or_return
		dot(s) or_return
		r.week = tz_number(s, 1, 5) or_return
		dot(s) or_return
		r.day = tz_number(s, 0, 6) or_return
	case:
		r.kind = .Day
		r.day = tz_number(s, 0, 365) or_return
	}
	r.time = 2 * 3600
	if s^ != "" && s[0] == '/' {
		s^ = s[1:]
		r.time = tz_offset(s) or_return
	}
	return r, true
}

// rule_seconds returns the start of the rule in seconds since the start of the year.
@(private) rule_seconds :: proc(year: i64, r: Rule, offset: i64) -> i64 {
	day: i64
	switch r.kind {
	case .Julian:
		day = r.day - 1
		if datetime.is_leap_year(year) && r.day >= 60 {
			day += 1
		}
	case .Day:
		day = r.day
	case .Month:
		first, _ := datetime.date_to_ordinal({year, i8(r.month), 1})
		january, _ := datetime.date_to_ordinal({year, 1, 1})
		length, _ := datetime.last_day_of_month(year, i8(r.month))
		day = (r.day - i64(first) % 7 + 7) %% 7 // ordinal 1 is a Monday, Sunday is 0
		for _ in 1 ..< r.week {
			if day + 7 >= i64(length) {
				break
			}
			day += 7
		}
		day += i64(first - january)
	}
	return day * DAY + r.time - offset
}

// format_local writes "2006-01-02 15:04:05 MST".
format_local :: proc(sec: i64, zone: Zone, allocator := context.temp_allocator) -> string {
	// Split first so the local offset can be added even near the ends of i64.
	seconds := sec %% DAY
	local := seconds + zone.offset
	days := sec / DAY
	if sec < 0 && seconds != 0 do days -= 1
	t := local %% DAY
	date, _ := datetime.ordinal_to_date(EPOCH_ORDINAL + days + (local - t) / DAY)
	stamp := fmt.tprintf("%04d-%02d-%02d %02d:%02d:%02d ", date.year, date.month, date.day, t / 3600, t / 60 % 60, t % 60)
	if zone.name != "" {
		return fmt.aprintf("%s%s", stamp, zone.name, allocator = allocator)
	}
	minutes := abs(zone.offset / 60)
	return fmt.aprintf("%s%s%02d%02d", stamp, "-" if zone.offset / 60 < 0 else "+", minutes / 60, minutes % 60, allocator = allocator)
}
