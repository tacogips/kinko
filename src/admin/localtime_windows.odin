package admin

import win "core:sys/windows"
import "core:time/datetime"

import "../app"

foreign import kernel32 "system:Kernel32.lib"
foreign import advapi32 "system:Advapi32.lib"

@(default_calling_convention = "system", private)
foreign kernel32 {
	GetTimeZoneInformation :: proc(info: ^win.TIME_ZONE_INFORMATION) -> win.DWORD ---
}
@(default_calling_convention = "system", private)
foreign advapi32 {
	RegLoadMUIStringW :: proc(key: win.HKEY, field: win.LPCWSTR, buffer: win.LPWSTR, capacity: win.DWORD,
		written: win.LPDWORD, flags: win.DWORD, directory: win.LPCWSTR) -> win.LSTATUS ---
}

local_zone :: proc(_: ^app.Environment, sec: i64) -> Zone {
	info: win.TIME_ZONE_INFORMATION
	if GetTimeZoneInformation(&info) == max(win.DWORD) do return {name = "UTC"}
	std_name, dst_name := abbreviate_windows(&info)
	std := Zone{name = std_name, offset = -60 * i64(info.Bias)}
	if info.StandardDate.month == 0 do return std
	std.offset -= 60 * i64(info.StandardBias)
	dst := Zone{dst_name, -60 * (i64(info.Bias) + i64(info.DaylightBias)), true}

	date, _ := datetime.ordinal_to_date(EPOCH_ORDINAL + sec / DAY)
	latest := min(i64)
	active := std
	for year in date.year - 1 ..= date.year + 1 {
		start, start_ok := windows_transition(info.DaylightDate, year, std.offset)
		end, end_ok := windows_transition(info.StandardDate, year, dst.offset)
		if start_ok && start <= sec && start >= latest {
			latest, active = start, dst
		}
		if end_ok && end <= sec && end >= latest {
			latest, active = end, std
		}
	}
	return active
}

@(private)
windows_transition :: proc(date: win.SYSTEMTIME, year, prior_offset: i64) -> (instant: i64, ok: bool) {
	if date.month < 1 || date.month > 12 || date.day < 1 || date.day > 5 || date.day_of_week > 6 {
		return 0, false
	}
	first, err := datetime.date_to_ordinal({year, 1, 1})
	if err != nil do return 0, false
	rule := Rule{kind = .Month, month = i64(date.month), day = i64(date.day_of_week), week = i64(date.day),
		time = 3600 * i64(date.hour) + 60 * i64(date.minute) + i64(date.second)}
	return (first - EPOCH_ORDINAL) * DAY + rule_seconds(year, rule, prior_offset), true
}

@(private)
abbreviate_windows :: proc(info: ^win.TIME_ZONE_INFORMATION) -> (string, string) {
	std := utf16_name(info.StandardName[:])
	dst := utf16_name(info.DaylightName[:])
	if s, d, ok := windows_abbreviation(std); ok do return s, d
	if s, d, ok := windows_abbreviation(english_zone_name(std, dst)); ok do return s, d
	return capitals(std), capitals(dst)
}

@(private)
utf16_name :: proc(units: []u16) -> string {
	n := 0
	for n < len(units) && units[n] != 0 do n += 1
	return win.utf16_to_utf8(units[:n], context.temp_allocator) or_else ""
}

@(private)
capitals :: proc(text: string) -> string {
	buffer := make([]byte, len(text), context.temp_allocator) or_else nil
	if buffer == nil do return ""
	n := 0
	for b in transmute([]byte)text {
		if b >= 'A' && b <= 'Z' {
			buffer[n] = b
			n += 1
		}
	}
	return string(buffer[:n])
}

@(private)
wide :: proc(text: string) -> win.LPCWSTR {
	return win.utf8_to_wstring(text, context.temp_allocator)
}

@(private)
english_zone_name :: proc(std, dst: string) -> string {
	registry := wide(`SOFTWARE\Microsoft\Windows NT\CurrentVersion\Time Zones`)
	if registry == nil do return ""
	zones: win.HKEY
	if win.RegOpenKeyExW(win.HKEY_LOCAL_MACHINE, registry, 0, win.KEY_ENUMERATE_SUB_KEYS | win.KEY_QUERY_VALUE, &zones) != 0 do return ""
	defer win.RegCloseKey(zones)
	for index: win.DWORD = 0; ; index += 1 {
		name: [256]u16
		size := win.DWORD(len(name))
		if win.RegEnumKeyExW(zones, index, &name[0], &size, nil, nil, nil, nil) != 0 do return ""
		key: win.HKEY
		if win.RegOpenKeyExW(zones, win.LPCWSTR(&name[0]), 0, win.KEY_QUERY_VALUE, &key) != 0 do continue
		matches := match_zone_key(key, std, dst)
		win.RegCloseKey(key)
		if matches do return utf16_name(name[:])
	}
}

@(private)
match_zone_key :: proc(key: win.HKEY, std, dst: string) -> bool {
	s, s_ok := zone_registry_value(key, "MUI_Std", true)
	d, d_ok := zone_registry_value(key, "MUI_Dlt", true)
	if !s_ok || !d_ok {
		s, s_ok = zone_registry_value(key, "Std", false)
		d, d_ok = zone_registry_value(key, "Dlt", false)
	}
	return s_ok && d_ok && s == std && (d == dst || dst == std)
}

@(private)
zone_registry_value :: proc(key: win.HKEY, field: string, mui: bool) -> (string, bool) {
	name := wide(field)
	if name == nil do return "", false
	buffer: [1024]u16
	size := win.DWORD(size_of(buffer))
	code: win.LSTATUS
	if mui {
		code = RegLoadMUIStringW(key, name, &buffer[0], size, nil, 0, nil)
		if code == 2 { // ERROR_FILE_NOT_FOUND: tzres.dll can be named without a path.
			system: [win.MAX_PATH]u16
			n := win.GetSystemDirectoryW(&system[0], win.UINT(len(system)))
			if n > 0 && n < win.UINT(len(system)) {
				code = RegLoadMUIStringW(key, name, &buffer[0], size, nil, 0, win.LPCWSTR(&system[0]))
			}
		}
	} else {
		code = win.RegGetValueW(key, nil, name, win.RRF_RT_REG_SZ, nil, &buffer[0], &size)
	}
	if code != 0 do return "", false
	return utf16_name(buffer[:]), true
}
