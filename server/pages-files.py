import errno
import filecmp
import sys
import tarfile
from pathlib import Path, PurePosixPath


class Refused(Exception):
    pass


def hidden(name):
    return any(part.startswith(".") for part in PurePosixPath(name).parts if part != ".")


def extract(dest, max_mib, mode="private"):
    limit = int(max_mib) * 1024 * 1024
    dest = Path(dest)
    dest.mkdir()
    inherited = dest.stat().st_mode & 0o2000
    dir_mode, file_mode = (0o775 | inherited, 0o664) if mode == "shared" else (0o755, 0o644)
    dest.chmod(dir_mode)
    try:
        with tarfile.open(fileobj=sys.stdin.buffer, mode="r|*") as archive:
            for member in archive:
                if ".." in PurePosixPath(member.name).parts:
                    raise Refused(f"Refused path in the upload: {member.name}")
                if hidden(member.name):
                    continue
                if not (member.isfile() or member.isdir()):
                    raise Refused(f"Only files and folders are accepted: {member.name}")
                if member.size > limit:
                    raise Refused(f"Files larger than {max_mib} MiB are not accepted: {member.name}")
                member = tarfile.data_filter(member, str(dest))
                member = member.replace(mode=dir_mode if member.isdir() else file_mode, deep=False)
                archive.extract(member, dest, filter="fully_trusted")
    except tarfile.FilterError as error:
        raise Refused(f"Refused path in the upload: {error}")
    except tarfile.ReadError:
        raise Refused("The upload is not a tar archive.")
    except OSError as error:
        if error.errno in (errno.EDQUOT, errno.ENOSPC):
            raise Refused("Your space is used up; remove a site or ask for more.")
        raise


def files(root):
    root = Path(root)
    if not root.is_dir():
        return {}
    return {
        path.relative_to(root).as_posix(): path
        for path in root.rglob("*")
        if path.is_file() and not path.is_symlink()
    }


def changes(old, new):
    before, after = files(old), files(new)
    for name in sorted(before.keys() | after.keys()):
        if name not in before:
            print("+", name)
        elif name not in after:
            print("-", name)
        elif not filecmp.cmp(before[name], after[name], shallow=False):
            print("*", name)


def main():
    commands = {"extract": extract, "changes": changes}
    if len(sys.argv) < 2 or sys.argv[1] not in commands:
        sys.exit("Usage: pages-files extract <dest> <max MiB> [shared] | changes <old> <new>")
    try:
        commands[sys.argv[1]](*sys.argv[2:])
    except Refused as error:
        sys.exit(str(error))


main()
