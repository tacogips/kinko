package archive_kernel

fits :: proc(limit, start, length: i64) -> bool {
	return start >= 0 && length >= 0 && length <= limit && start <= limit - length
}

Verdict :: enum u8 { Wrong_Password, Damaged, Intact }

verdict :: proc(count, checked, intact: u32) -> Verdict {
	if count > 0 && checked == 0 { return .Wrong_Password }
	if intact != count { return .Damaged }
	return .Intact
}
