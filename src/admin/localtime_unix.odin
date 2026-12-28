#+build darwin, linux
package admin

import "core:os"
import "core:strings"

import "../app"

local_zone :: proc(env: ^app.Environment, sec: i64) -> Zone {
	name, found := app.env_lookup(env, "TZ")
	utc := Zone{name = "UTC"}
	if !found do return file_zone("/etc/localtime", sec) or_else utc
	if strings.has_prefix(name, ":") do name = name[1:]
	if name == "" || name == "UTC" do return utc
	if name[0] == '/' do return file_zone(name, sec) or_else utc
	a := context.temp_allocator
	for base in ([4]string{"/usr/share/zoneinfo/", "/usr/share/lib/zoneinfo/", "/usr/lib/locale/TZ/", "/etc/zoneinfo/"}) {
		path, ae := strings.concatenate({base, name}, a)
		if ae != nil do break
		if zone, ok := file_zone(path, sec); ok do return zone
	}
	return utc
}

@(private)
file_zone :: proc(path: string, sec: i64) -> (Zone, bool) {
	a := context.allocator
	info, err := os.stat(path, a)
	if err != nil do return {}, false
	defer os.file_info_delete(info, a)
	if info.type != .Regular || info.size < 44 || info.size > 10 * 1024 * 1024 do return {}, false
	file, open_err := os.open(path, {.Read, .Non_Blocking})
	if open_err != nil do return {}, false
	defer os.close(file)
	// The extra byte detects files that changed size after stat.
	data, ae := make([]byte, int(info.size) + 1, a)
	if ae != nil do return {}, false
	defer delete(data, a)
	n, _ := os.read_full(file, data)
	if n != int(info.size) do return {}, false
	zone_file, ok := parse_tzif(data[:n])
	if !ok do return {}, false
	zone := lookup(&zone_file, sec)
	zone.name, ae = strings.clone(zone.name, context.temp_allocator)
	return zone, ae == nil
}
