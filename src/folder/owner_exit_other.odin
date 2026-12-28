package folder

when ODIN_OS != .Darwin && ODIN_OS != .Linux {
	@(private)
	platform_exit :: proc() -> Owner_Exit {
		return {
			arm = proc(_: rawptr) -> Unsupported_Error { return unsupported_error() },
			wait = proc(_: rawptr) {},
			disarm = proc(_: rawptr) {},
		}
	}
}
