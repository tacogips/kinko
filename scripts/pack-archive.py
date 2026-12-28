"""Pack regular files with reproducible metadata in a release archive."""

import argparse
import gzip
import os
from pathlib import Path
import shutil
import stat
import tarfile
import tempfile
import zipfile


def members(values):
    if len(values) % 3:
        raise ValueError("expected NAME FILE MODE triples")
    result = {}
    for name, file, mode in zip(values[::3], values[1::3], values[2::3]):
        if (any(part in ("", ".", "..") for part in name.split("/"))
                or any(char in name for char in "\\:\0\r\n")):
            raise ValueError(f"unsafe member name: {name!r}")
        if name in result:
            raise ValueError(f"duplicate member name: {name!r}")
        path = Path(file)
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f"archive member must be a regular file: {path}")
        permissions = int(mode, 8)
        if not 0 <= permissions <= 0o777:
            raise ValueError(f"invalid member mode: {mode}")
        result[name] = (path, permissions, info.st_size)
    for name in result:
        parts = name.split("/")
        if any("/".join(parts[:index]) in result for index in range(1, len(parts))):
            raise ValueError(f"member parent is also a file: {name!r}")
    return sorted(result.items())


def write_tar(output, entries):
    with gzip.GzipFile(filename="", fileobj=output, mode="wb", mtime=0, compresslevel=9) as compressed:
        with tarfile.open(fileobj=compressed, mode="w|", format=tarfile.USTAR_FORMAT) as archive:
            for name, (path, permissions, size) in entries:
                info = tarfile.TarInfo(name)
                info.mode = permissions
                info.size = size
                with path.open("rb") as source:
                    archive.addfile(info, source)


def write_zip(output, entries):
    with zipfile.ZipFile(output, mode="w") as archive:
        for name, (path, permissions, size) in entries:
            info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = (stat.S_IFREG | permissions) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            info.compress_level = 9
            info.file_size = size
            with path.open("rb") as source, archive.open(info, "w") as entry:
                shutil.copyfileobj(source, entry)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("members", nargs="+", metavar="NAME FILE MODE")
    args = parser.parse_args()
    if args.output.name.endswith(".tar.gz"):
        writer = write_tar
    elif args.output.suffix == ".zip":
        writer = write_zip
    else:
        parser.error("output must end in .tar.gz or .zip")

    temporary = None
    try:
        entries = members(args.members)
        with tempfile.NamedTemporaryFile(dir=args.output.parent, delete=False) as stream:
            temporary = Path(stream.name)
            writer(stream, entries)
        temporary.chmod(0o644)
        temporary.replace(args.output)
    except (OSError, ValueError, OverflowError) as exc:
        parser.error(str(exc))
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
