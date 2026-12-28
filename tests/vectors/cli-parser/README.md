# CLI oracle vectors

`go1.27.3-int.json` records `strconv.ParseInt(word, 0, 64)` on Go 1.27.3.
Successful entries contain the signed value. Failed entries contain the
underlying `strconv.NumError.Err` text. The cases include base prefixes,
underscore placement, signed and unsigned bounds, and overflow followed by
invalid syntax.

`darwin-oracle.json` records the Darwin CLI results of the immutable Go oracle
at `main@0e4fdef`, using seed 7 and 1,800 random cases in addition to the fixed
help and completion cases. The digest covers the ordered arguments, environment,
exit codes and normalized stdout, stderr and completion debug output after the
documented provider help substitution. Cases that stop at an uncalled handler
have their own count and marker in the digest.
