"""Check all three archives. opkg can return success with missing PAX members."""
import sys
import tarfile
from pathlib import Path


def check(archive):
    members = archive.getmembers()
    if any(member.pax_headers or not (member.isfile() or member.isdir()) for member in members):
        raise ValueError("Unsupported tar metadata")
    if any(member.uid != 0 or member.gid != 0 for member in members):
        raise ValueError("Package members must be owned by root")
    return {member.name for member in members if member.isfile()}


with tarfile.open(sys.argv[1], "r:gz") as package:
    assert check(package) == {"./control.tar.gz", "./data.tar.gz", "./debian-binary"}
    with tarfile.open(fileobj=package.extractfile("./control.tar.gz"), mode="r:gz") as control:
        assert check(control) == {"./control"}
    with tarfile.open(fileobj=package.extractfile("./data.tar.gz"), mode="r:gz") as data:
        # opkg can apply modes to existing shared directories. Never restrict
        # traversal through /, /etc or /usr when installing into a live root.
        for member in data.getmembers():
            if member.isdir() and member.mode & 0o7777 != 0o755:
                raise ValueError(f"Unsafe payload directory mode: {member.name}")
        prefix = "./usr/lib/premier-split/"
        names = ("sync", "transaction.sh", "merge.uc", "guard.nft", "watchdog", "guard-sync")
        assert check(data) == {prefix + name for name in names} | {"./etc/init.d/premier-split-recovery", "./etc/hotplug.d/iface/91-premier-split-bypass"}
        assert data.getmember(prefix + "sync").mode & 0o111
        assert data.getmember("./etc/init.d/premier-split-recovery").mode & 0o111
        assert data.extractfile("./etc/init.d/premier-split-recovery").read() == Path("recovery.init").read_bytes()
        assert data.extractfile("./etc/hotplug.d/iface/91-premier-split-bypass").read() == Path("wan.hotplug").read_bytes()
        for name in names:
            assert data.extractfile(prefix + name).read() == Path(name).read_bytes()
print("PASS archive format, payload and executable mode")
