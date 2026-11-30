#!/usr/bin/env python3
"""Repack the locked upstream Xray ELF using the stock OpenWrt service package."""
import argparse
import gzip
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import shutil
import subprocess
import tarfile
import zipfile


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def entries(data):
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
        return {member.name.removeprefix("./"): (member.mode, archive.extractfile(member).read())
                for member in archive.getmembers() if member.isfile()}


def archive(entries):
    result = io.BytesIO()
    with tarfile.open(fileobj=result, mode="w", format=tarfile.USTAR_FORMAT) as first:
        parents = {str(parent) for filename in entries for parent in PurePosixPath(filename).parents
                   if str(parent) != "."}
        for directory in sorted(parents):
            member = tarfile.TarInfo("./" + directory)
            member.type = tarfile.DIRTYPE
            member.mode = 0o755
            first.addfile(member)
        for filename, (mode, data) in sorted(entries.items()):
            member = tarfile.TarInfo("./" + filename)
            member.mode = mode
            member.size = len(data)
            first.addfile(member, io.BytesIO(data))
    return gzip.compress(result.getvalue(), mtime=0)


def required_hash(data, expected, name):
    if sha256(data) != expected:
        raise ValueError(f"SHA-256 mismatch for {name}")


def describe(path, binary):
    return {"filename": path.name, "sha256": sha256(path.read_bytes()), "size": path.stat().st_size,
            "binary_sha256": sha256(binary), "binary_size": len(binary)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path, help="Directory containing the locked ZIP and stock IPK files")
    parser.add_argument("output", type=Path)
    parser.add_argument("candidate", type=Path, help="Directory containing the signed Router UI manifest")
    parser.add_argument("public_key", type=Path)
    parser.add_argument("signing_key", type=Path)
    parser.add_argument("--usign", default="usign")
    options = parser.parse_args()
    lock = json.loads((Path(__file__).resolve().parents[1] / "release/xray-core-lock.json").read_text())
    manifest = options.candidate / "router-release-manifest.json"
    subprocess.run([options.usign, "-q", "-V", "-p", str(options.public_key),
                    "-m", str(manifest), "-x", str(manifest.with_suffix(".json.sig"))], check=True)
    candidate = json.loads(manifest.read_text())
    if candidate["app_version"] not in {"0.7.12-rc.1", "0.7.12-rc.2"} or candidate["channel"] != "candidate":
        raise ValueError("Unexpected Router UI candidate identity")
    options.output.mkdir(mode=0o700)
    packages = {}
    for architecture, locked in lock["architectures"].items():
        name = f"xray-core_{lock['rollback_version']}_{architecture}.ipk"
        stock_path = options.inputs / name
        stock = stock_path.read_bytes()
        required_hash(stock, locked["stock_sha256"], name)
        ipk = entries(stock)
        control = entries(ipk["control.tar.gz"][1])
        data = entries(ipk["data.tar.gz"][1])
        rollback_binary = data["usr/bin/xray"][1]
        upstream_zip = options.inputs / locked["upstream_filename"]
        required_hash(upstream_zip.read_bytes(), locked["upstream_sha256"], upstream_zip.name)
        with zipfile.ZipFile(upstream_zip) as upstream:
            binary = upstream.read("xray")
            license_text = upstream.read("LICENSE")
        required_hash(binary, locked["binary_sha256"], "Xray ELF")
        if len(binary) != locked["binary_size"]:
            raise ValueError(f"Unexpected Xray ELF size for {architecture}")
        data["usr/bin/xray"] = (0o755, binary)
        data["usr/share/licenses/xray-core/LICENSE"] = (0o644, license_text)
        installed = sum((len(payload) + 4095) // 4096 * 4096 for _, payload in data.values())
        replacements = {
            "Version": lock["version"], "Installed-Size": str(installed),
            "Source": lock["upstream"], "SourceDateEpoch": str(candidate["source_date_epoch"]),
        }
        control["control"] = (0o644, ("\n".join(
            f"{line.split(':', 1)[0]}: {replacements[line.split(':', 1)[0]]}"
            if line.split(":", 1)[0] in replacements else line
            for line in control["control"][1].decode().splitlines()) + "\n").encode())
        filename = f"xray-core_{lock['version']}_{architecture}.ipk"
        output = options.output / filename
        output.write_bytes(archive({"debian-binary": ipk["debian-binary"],
                                    "control.tar.gz": (0o644, archive(control)),
                                    "data.tar.gz": (0o644, archive(data))}))
        rollback = options.output / stock_path.name
        shutil.copyfile(stock_path, rollback)
        packages[architecture] = {"target": locked["target"],
                                  "upgrade": describe(output, binary),
                                  "rollback": describe(rollback, rollback_binary)}
    companion = options.output / "xray-dependency.json"
    companion.write_text(json.dumps({
        "schema_version": 1,
        "kind": "router-ui-xray-dependency",
        "candidate_manifest_sha256": sha256(manifest.read_bytes()),
        "source_commit": candidate["source_commit"],
        "xray_version": lock["version"],
        "rollback_version": lock["rollback_version"],
        "packages": packages,
    }, indent=2, sort_keys=True) + "\n")
    subprocess.run([options.usign, "-S", "-m", str(companion), "-s", str(options.signing_key),
                    "-x", str(companion.with_suffix(".json.sig"))], check=True)
    subprocess.run([options.usign, "-q", "-V", "-p", str(options.public_key),
                    "-m", str(companion), "-x", str(companion.with_suffix(".json.sig"))], check=True)


if __name__ == "__main__":
    main()
