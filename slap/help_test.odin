#+test
package slap

import "core:io"
import "core:os"
import "core:strings"
import "core:testing"

help_text :: proc(t: ^testing.T, $T: typeid, program: string, command := "") -> string {
	builder, err := strings.builder_make(context.temp_allocator)
	if !testing.expect(t, err == nil) {
		return ""
	}
	testing.expect_value(t, write_help(strings.to_writer(&builder), T, program, command), io.Error.None)
	return strings.to_string(builder)
}

@(test)
help_lists_commands :: proc(t: ^testing.T) {
	want :: "Usage: todo <command> [flags]\n\n" +
		"Commands:\n" +
		"  add   Add a task.\n" +
		"  done  Mark a task as done.\n\n" +
		"Run `todo <command> --help` for the flags of a command.\n"
	testing.expect_value(t, help_text(t, Commands, "todo"), want)
	testing.expect_value(t, help_text(t, Commands, "todo", "unknown"), want)
}

@(test)
help_shows_default_and_choices :: proc(t: ^testing.T) {
	want :: "Usage: todo add <title> [flags]\n\n" +
		"Add a task.\n\n" +
		"Flags:\n" +
		"  <title>, --title <string>  Task title. (required)\n" +
		"  --priority <Priority>      Task priority. (default: Normal; one of: Low, Normal, High)\n" +
		"  --tag <string>             Tag to attach. Repeatable. (repeatable)\n" +
		"  -h, --help                 Show this help.\n"
	testing.expect_value(t, help_text(t, Commands, "todo", "add"), want)
}

@(test)
help_shows_requirements :: proc(t: ^testing.T) {
	Model :: struct {
		exact:   [dynamic]Priority `args:"required=2<3,manifold=2"`,
		after:   [dynamic]int `args:"required=3,manifold"`,
		between: [dynamic]string `args:"required=1<4"`,
		up_to:   [dynamic]string `args:"required=<4"`,
		options: bit_set[Priority],
		enabled: bool `default:"false"`,
		input:   ^os.File,
		verbose: bool,
	}
	want :: "Usage: app --exact <Priority> --after <int> --between <string> [flags]\n\n" +
		"Flags:\n" +
		"  --exact <Priority>             (required, exactly 2; takes 2 values; repeatable; one of: Low, Normal, High)\n" +
		"  --after <int>                  (required, at least 3; takes all following arguments; repeatable)\n" +
		"  --between <string>             (required, 1 to 3; repeatable)\n" +
		"  --up-to <string>               (at most 3; repeatable)\n" +
		"  --options <bit_set[Priority]>  (comma-separated list of: Low, Normal, High)\n" +
		"  --enabled=<bool>               (default: false)\n" +
		"  --input <file>\n" +
		"  --verbose\n" +
		"  -h, --help                     Show this help.\n"
	testing.expect_value(t, help_text(t, Model, "app"), want)
}

@(test)
help_describes_indistinct_array_elements :: proc(t: ^testing.T) {
	Priorities :: distinct [dynamic]Priority
	Model :: struct { choices: Priorities `args:"indistinct"` }
	want :: "Usage: app [flags]\n\nFlags:\n" +
		"  --choices <Priority>  (repeatable; one of: Low, Normal, High)\n" +
		"  -h, --help            Show this help.\n"
	testing.expect_value(t, help_text(t, Model, "app"), want)
}

@(test)
help_shows_required_flag_and_overflow :: proc(t: ^testing.T) {
	Help_Commands :: union { Copy_With_Cmd, Add }
	want :: "Usage: todo copy --to <string> [flags] [<string>...]\n\n" +
		"Copy files.\n\n" +
		"Flags:\n" +
		"  --to <string>  Destination. (required)\n" +
		"  [<string>...]  Files to copy.\n" +
		"  -h, --help     Show this help.\n"
	testing.expect_value(t, help_text(t, Help_Commands, "todo", "copy"), want)
}

@(test)
help_hides_hidden :: proc(t: ^testing.T) {
	Model :: struct {
		_:        Cmd `usage:"Help description." args:"hidden"`,
		second:   string `args:"pos=2"`,
		secret:   string `args:"pos=1,required,hidden"`,
		private:  int `args:"required,hidden"`,
		first:    string `args:"pos=0,required"`,
		overflow: [dynamic]string `args:"hidden"`,
	}
	want :: "Usage: app <first> [<second>] [flags]\n\n" +
		"Help description.\n\n" +
		"Flags:\n" +
		"  <second>, --second <string>\n" +
		"  <first>, --first <string>    (required)\n" +
		"  -h, --help                   Show this help.\n"
	testing.expect_value(t, help_text(t, Model, "app", "ignored"), want)
}

@(test)
help_aligns_multiline_usage :: proc(t: ^testing.T) {
	Model :: struct {
		a:    string `usage:"  First line.
     Second \"line\".  "`,
		long_field: int `usage:"Another field."`,
	}
	want :: "Usage: app [flags]\n\n" +
		"Flags:\n" +
		"  --a <string>        First line.\n" +
		"                      Second \\\"line\\\".\n" +
		"  --long-field <int>  Another field.\n" +
		"  -h, --help          Show this help.\n"
	testing.expect_value(t, help_text(t, Model, "app"), want)
}

@(test)
help_propagates_writer_error :: proc(t: ^testing.T) {
	Rejecting_Writer :: struct { writes: int }
	reject :: proc(data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (i64, io.Error) {
		if mode == .Write {
			(^Rejecting_Writer)(data).writes += 1
			return 0, .Permission_Denied
		}
		return 0, .Unsupported
	}
	state: Rejecting_Writer
	testing.expect_value(t, write_help(io.Writer{reject, &state}, Commands, "todo"), io.Error.Permission_Denied)
	testing.expect_value(t, state.writes, 1)
}
