package folder

import "core:mem"

import "../fault"

@(private)
Unsupported_Error :: fault.Error

unsupported_error :: proc() -> fault.Error {
	return fault.fixed(fault.EXIT_IO, "folder vault backend is unsupported on this platform")
}

unsupported_backend :: proc() -> Backend {
	return {
		ensure = unsupported_image,
		mount = unsupported_image,
		unmount = proc(_: rawptr, _: ^Target, _: mem.Allocator) -> fault.Error { return unsupported_error() },
		status = proc(_: rawptr, _: ^Target, _: mem.Allocator) -> (Mount_Status, fault.Error) { return {}, unsupported_error() },
	}
}

@(private)
unsupported_image :: proc(_: rawptr, _: ^Target, _: string, _: mem.Allocator) -> fault.Error { return unsupported_error() }

when ODIN_OS != .Darwin {
	BACKEND_NAME :: "linux" when ODIN_OS == .Linux else "windows" when ODIN_OS == .Windows else ODIN_OS_STRING
	@(private)
	platform_backend :: proc() -> Backend { return unsupported_backend() }
}
