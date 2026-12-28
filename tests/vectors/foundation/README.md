# Foundation reference vectors

The expected outputs in go1.27.3.json came from the local Go 1.27.3
distribution. The probe used strconv.Quote, encoding/base64.StdEncoding,
encoding/csv.Reader.Read, time.ParseDuration, time.Parse, path.Clean,
and encoding/json.Unmarshal and Marshal. The json_bytes keys encode the
input in hex so that invalid UTF-8 can be represented. The Windows cleaning
table includes wincleantests from src/path/filepath/path_test.go and edge
cases evaluated with the Windows implementation of internal/filepathlite.
The Darwin and Linux error tables are from src/syscall/zerrors_*.

The go1.27.3-spans.json vectors record strings.TrimSpace as hex pairs,
encoding/base64.StdEncoding for decoded lengths 0 through 20, and
CorruptInputError offsets for a bad byte at each position of a
48-character input.

The printable table lists the maximal contiguous ranges of code points for
which Go's strconv.IsPrint returns true. One byte per code point, from
U+0000 through U+10FFFF, hashes to
0557adde1a9973a2936eb4f729e5dfdc215ee3edd6b4069a6fef886f4eca826a
when printable code points are written as 1 and all others as 0.

The fixture data requires no Go toolchain to run.
