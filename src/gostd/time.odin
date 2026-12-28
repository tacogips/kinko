package gostd

import "core:fmt"
import "core:mem"
import "core:strings"

Duration_Error :: enum u8 { None, Invalid, Missing_Unit, Unknown_Unit }

@(private)
digit :: proc(b: byte) -> bool {
	return b >= '0' && b <= '9'
}

@(private)
SECOND :: u64(1_000_000_000)

parse_duration :: proc(s: string) -> (ns: i64, unit: string, err: Duration_Error) {
	limit :: u64(1) << 63
	i := 0
	negative := false
	if len(s) > 0 && (s[0] == '+' || s[0] == '-') {
		negative = s[0] == '-'
		i += 1
	}
	if s[i:] == "0" do return 0, "", .None
	if i == len(s) do return 0, "", .Invalid
	total: u64
	for i < len(s) {
		start := i
		whole, fraction: u64
		scale := f64(1)
		for i < len(s) && digit(s[i]) {
			next := u64(s[i] - '0')
			if whole > (limit - next) / 10 do return 0, "", .Invalid
			whole = whole * 10 + next
			i += 1
		}
		has_digits := i > start
		if i < len(s) && s[i] == '.' {
			i += 1
			start = i
			overflow := false
			for i < len(s) && digit(s[i]) {
				next := u64(s[i] - '0')
				if fraction > (limit - 1) / 10 || fraction * 10 + next > limit {
					overflow = true
				}
				if !overflow {
					fraction = fraction * 10 + next
					scale *= 10
				}
				i += 1
			}
			has_digits = has_digits || i > start
		}
		if !has_digits do return 0, "", .Invalid
		start = i
		for i < len(s) && s[i] != '.' && !digit(s[i]) do i += 1
		if start == i do return 0, "", .Missing_Unit
		name := s[start:i]
		multiplier: u64
		switch name {
		case "ns": multiplier = 1
		case "us", "µs", "μs": multiplier = 1_000
		case "ms": multiplier = 1_000_000
		case "s": multiplier = SECOND
		case "m": multiplier = 60 * SECOND
		case "h": multiplier = 3600 * SECOND
		case: return 0, name, .Unknown_Unit
		}
		fraction_ns := u64(f64(fraction) * (f64(multiplier) / scale))
		remaining := limit - total
		if fraction_ns > remaining || whole > (remaining - fraction_ns) / multiplier {
			return 0, "", .Invalid
		}
		total += whole * multiplier + fraction_ns
	}
	if negative {
		if total == limit do return min(i64), "", .None
		return -i64(total), "", .None
	}
	if total == limit do return 0, "", .Invalid
	return i64(total), "", .None
}

duration_error_text :: proc(s, unit: string, e: Duration_Error, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	if e == .None do return "", nil
	original, err := quote_time(s, allocator)
	if err != nil do return "", err
	defer delete(original, allocator)
	switch e {
	case .None: return "", nil
	case .Invalid: return strings.concatenate({"time: invalid duration ", original}, allocator)
	case .Missing_Unit: return strings.concatenate({"time: missing unit in duration ", original}, allocator)
	case .Unknown_Unit:
		name, name_err := quote_time(unit, allocator)
		if name_err != nil do return "", name_err
		defer delete(name, allocator)
		return strings.concatenate({"time: unknown unit ", name, " in duration ", original}, allocator)
	}
	return "", nil
}

@(private)
append_fraction :: proc(out: ^Json_Out, remainder: u64, width: int) {
	if remainder == 0 do return
	digits: [9]byte
	at := width
	value := remainder
	for at > 0 {
		at -= 1
		digits[at] = byte(value % 10) + '0'
		value /= 10
	}
	end := width
	for digits[end - 1] == '0' do end -= 1
	json_append_raw(out, ".")
	json_append_raw(out, string(digits[:end]))
}

format_duration :: proc(ns: i64, buffer: []byte) -> string {
	value := u64(ns)
	prefix := ""
	if ns < 0 {
		value = u64(-(ns + 1)) + 1
		prefix = "-"
	}
	out := Json_Out{buffer = buffer}
	json_append_raw(&out, prefix)
	if value == 0 {
		json_append_raw(&out, "0s")
	} else if value < SECOND {
		unit, capacity, width := "ns", u64(1), 0
		if value >= 1_000_000 {
			unit, capacity, width = "ms", 1_000_000, 6
		} else if value >= 1_000 {
			unit, capacity, width = "µs", 1_000, 3
		}
		tmp: [24]byte
		json_append_raw(&out, fmt.bprintf(tmp[:], "%d", value / capacity))
		append_fraction(&out, value % capacity, width)
		json_append_raw(&out, unit)
	} else {
		seconds := value / SECOND
		tmp: [24]byte
		if seconds >= 3600 do json_append_raw(&out, fmt.bprintf(tmp[:], "%dh", seconds / 3600))
		if seconds >= 60 do json_append_raw(&out, fmt.bprintf(tmp[:], "%dm", (seconds / 60) % 60))
		json_append_raw(&out, fmt.bprintf(tmp[:], "%d", seconds % 60))
		append_fraction(&out, value % SECOND, 9)
		json_append_raw(&out, "s")
	}
	return string(buffer[:out.used])
}

@(private)
civil_date :: proc(unix_day: i64) -> (year, month, day: i64) {
	// Gregorian eras each contain 146097 days. Count from March so leap days end the year.
	z := unix_day + 719468
	era := (z if z >= 0 else z - 146096) / 146097
	in_era := z - era * 146097
	in_years := (in_era - in_era / 1460 + in_era / 36524 - in_era / 146096) / 365
	year = in_years + era * 400
	in_year := in_era - (365 * in_years + in_years / 4 - in_years / 100)
	m := (5 * in_year + 2) / 153
	day = in_year - (153 * m + 2) / 5 + 1
	month = m + (3 if m < 10 else -9)
	if month <= 2 do year += 1
	return
}

format_rfc3339 :: proc(unix_ns: i64, nanos: bool, buffer: []byte) -> string {
	seconds, fraction := unix_ns / i64(SECOND), unix_ns % i64(SECOND)
	if fraction < 0 {
		seconds -= 1
		fraction += i64(SECOND)
	}
	days, part := seconds / 86400, seconds % 86400
	if part < 0 {
		days -= 1
		part += 86400
	}
	year, month, day := civil_date(days)
	return render_time(year, month, day, part / 3600, part / 60 % 60, part % 60,
	                   u64(fraction) if nanos else 0, 0, buffer)
}

@(private)
render_time :: proc(year, month, day, hour, minute, second: i64, fraction: u64, offset: i64, buffer: []byte) -> string {
	out := Json_Out{buffer = buffer}
	tmp: [32]byte
	json_append_raw(&out, fmt.bprintf(tmp[:], "%04d-%02d-%02dT%02d:%02d:%02d", year, month, day, hour, minute, second))
	append_fraction(&out, fraction, 9)
	if offset == 0 {
		json_append_raw(&out, "Z")
	} else {
		json_append_raw(&out, "-" if offset < 0 else "+")
		absolute := abs(offset)
		json_append_raw(&out, fmt.bprintf(tmp[:], "%02d:%02d", absolute / 60, absolute % 60))
	}
	return string(buffer[:out.used])
}

@(private)
time_number :: proc(s: string, start, width: int) -> i64 {
	if start + width > len(s) do return -1
	result: i64
	for i in start..<start + width {
		if !digit(s[i]) do return -1
		result = result * 10 + i64(s[i] - '0')
	}
	return result
}

normalize_rfc3339 :: proc(s: string, buffer: []byte) -> (string, bool) {
	if len(s) < 19 || s[4] != '-' || s[7] != '-' || s[10] != 'T' do return "", false
	year, month, day := time_number(s, 0, 4), time_number(s, 5, 2), time_number(s, 8, 2)
	hour_digits := 1 if s[12] == ':' else 2
	hour := time_number(s, 11, hour_digits)
	i := 11 + hour_digits
	if s[i] != ':' || s[i + 3] != ':' do return "", false
	minute, second := time_number(s, i + 1, 2), time_number(s, i + 4, 2)
	i += 6
	if year < 0 || month < 1 || month > 12 || day < 1 ||
	   hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59 {
		return "", false
	}
	month_days := [12]i64{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	max_day := month_days[month - 1]
	if month == 2 && year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) do max_day += 1
	if day > max_day do return "", false
	fraction: u64
	if i < len(s) && (s[i] == '.' || s[i] == ',') {
		i += 1
		start := i
		for i < len(s) && digit(s[i]) {
			if i - start < 9 do fraction = fraction * 10 + u64(s[i] - '0')
			i += 1
		}
		if i == start do return "", false
		for _ in i - start..<9 do fraction *= 10
	}
	offset: i64
	if s[i:] != "Z" {
		if len(s) - i != 6 || (s[i] != '+' && s[i] != '-') || s[i + 3] != ':' do return "", false
		h, m := time_number(s, i + 1, 2), time_number(s, i + 4, 2)
		if h < 0 || h > 24 || m < 0 || m > 60 do return "", false
		offset = (60 * h + m) * (-1 if s[i] == '-' else 1)
	}
	return render_time(year, month, day, hour, minute, second, fraction, offset, buffer), true
}
