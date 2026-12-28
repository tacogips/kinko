# Time zone vectors

The TZif files are IANA time zone data distributed with macOS. The New York
version 1 file contains just the first 32-bit transition block, with a zero
version byte. The expected names and offsets in the admin tests were recorded
from Go 1.27.3. The tests read these files directly so changes to system time
zone data do not change the transition cases.
