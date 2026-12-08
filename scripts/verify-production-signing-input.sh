#!/bin/sh
# Run only from the reviewed checkout. Inputs from Actions are data.
set -eu
umask 077
[ "${GITHUB_REF:-}" = refs/heads/main ]
[ "${GITHUB_REF_PROTECTED:-}" = true ]
printf '%s\n' "$SOURCE_SHA" | grep -Eq '^[0-9a-f]{40}$'
printf '%s\n' "$ARTIFACT_ID" | grep -Eq '^[1-9][0-9]*$'
printf '%s\n' "$ARTIFACT_ZIP_SHA256" | grep -Eq '^[0-9a-f]{64}$'
[ "$SOURCE_SHA" = "$GITHUB_SHA" ]
[ "$SOURCE_SHA" = "$(git rev-parse HEAD)" ]
case "$APP_VERSION:$PACKAGE_VERSION:$RELEASE_CHANNEL" in
  0.7.11-rc.24:0.7.11~rc24-1:candidate|0.7.11:0.7.11-1:stable|0.7.12:0.7.12-1:stable|0.7.13:0.7.13-4:stable|0.7.13:0.7.13-5:stable|0.7.13:0.7.13-6:stable|0.7.13:0.7.13-7:stable|0.7.13:0.7.13-8:stable|0.7.13:0.7.13-9:stable) ;;
  *) exit 1 ;;
esac
[ "$APP_VERSION" = "$(cat luci-vpn-ui/VERSION)" ]
[ "$PACKAGE_VERSION" = "$(cat luci-vpn-ui/PACKAGE_VERSION)" ]
tree="$(git rev-parse 'HEAD^{tree}')"
work="$(mktemp -d "$RUNNER_TEMP/unsigned.XXXXXX")"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
gh api "repos/$GITHUB_REPOSITORY/actions/artifacts/$ARTIFACT_ID" > "$work/artifact.json"
jq -e --arg id "$ARTIFACT_ID" --arg sha "$SOURCE_SHA" --arg digest "sha256:$ARTIFACT_ZIP_SHA256" '
  (.id|tostring) == $id and .name == ("canonical-package-inputs-" + $sha) and
  .digest == $digest and .expired == false and .workflow_run.head_sha == $sha and
  .workflow_run.head_branch == "main" and
  (.workflow_run.repository_id | type == "number" and . > 0) and
  (.workflow_run.head_repository_id == .workflow_run.repository_id)
' "$work/artifact.json" >/dev/null
run="$(jq -er '.workflow_run.id | tostring | select(test("^[1-9][0-9]*$"))' "$work/artifact.json")"
gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run" > "$work/run.json"
jq -e --arg sha "$SOURCE_SHA" --arg repo "$GITHUB_REPOSITORY" '
  .event == "workflow_dispatch" and .status == "completed" and .conclusion == "success" and
  .head_branch == "main" and .head_sha == $sha and .head_repository.full_name == $repo and
  .path == ".github/workflows/validate-router-ui-candidate.yml"
' "$work/run.json" >/dev/null
attempt="$(jq -er '.run_attempt | tostring | select(test("^[1-9][0-9]*$"))' "$work/run.json")"
gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run/attempts/$attempt/jobs?per_page=100" > "$work/jobs.json"
jq -e '.jobs as $jobs | .total_count == ($jobs | length) and
  all(["validate-inputs", "canonical-ipks-a", "canonical-ipks-b", "compare-packages"][];
    . as $name | any($jobs[]; .name == $name and .conclusion == "success"))
' "$work/jobs.json" >/dev/null
gh api "repos/$GITHUB_REPOSITORY/actions/artifacts/$ARTIFACT_ID/zip" > "$work/canonical.zip"
printf '%s  %s\n' "$ARTIFACT_ZIP_SHA256" "$work/canonical.zip" | sha256sum -c -
python3 -I - "$work/canonical.zip" "$work/data" "$PACKAGE_VERSION" <<'PY'
import io
import pathlib
import stat
import sys
import tarfile
import zipfile

archive, output, version = sys.argv[1:]
packages = {"premier-router-core", "premier-router-setup", "luci-app-premier-router"}
metadata = {"source-identity.json", "build-environment.txt", "usign-binary.sha256", "build-inputs.json"}
files = metadata | {"reproducibility.json", "ipk/router-ui-packages.txt",
                    "feed/Packages", "feed/Packages.gz", "feed/SHA256SUMS"}
files |= {f"{directory}/{name}_{version}_all.ipk" for directory in ("ipk", "feed") for name in packages}
files |= {f"build-provenance/{side}/{name}" for side in "ab" for name in metadata}
directories = {"ipk/", "feed/", "build-provenance/", "build-provenance/a/", "build-provenance/b/"}
with zipfile.ZipFile(archive) as source:
    names = {item.filename for item in source.infolist()}
    if not files <= names <= files | directories or len(names) != len(source.infolist()):
        raise SystemExit("Unexpected unsigned artifact entries")
    if sum(item.file_size for item in source.infolist()) > 16 * 1024 * 1024:
        raise SystemExit("Unsigned artifact exceeds size bound")
    for item in source.infolist():
        item_type = stat.S_IFMT(item.external_attr >> 16)
        if item_type not in (0, stat.S_IFDIR if item.is_dir() else stat.S_IFREG):
            raise SystemExit("Unexpected unsigned artifact entry type")
        if item.is_dir() != (item.filename in directories):
            raise SystemExit("Unexpected unsigned artifact entry path")
    def package_entries(package, allowed=None):
        members = package.getmembers()
        if len(members) > 1024 or sum(item.size for item in members) > 24 * 1024 * 1024:
            raise SystemExit("Package contents exceed bounds")
        files = set()
        names = set()
        for item in members:
            path = pathlib.PurePosixPath(item.name)
            if path.is_absolute() or ".." in path.parts or "\\" in item.name:
                raise SystemExit("Unexpected path in package archive")
            name = path.as_posix()
            if name in names or not (item.isfile() or item.isdir()):
                raise SystemExit("Unexpected type or duplicate path in package archive")
            names.add(name)
            if item.isfile():
                files.add(name)
        if allowed is not None and files != allowed:
            raise SystemExit("Unexpected OpenWrt package structure")

    for name in sorted(files):
        if not name.startswith("ipk/") or not name.endswith(".ipk"):
            continue
        with tarfile.open(fileobj=io.BytesIO(source.read(name)), mode="r:gz") as package:
            package_entries(package, {"debian-binary", "data.tar.gz", "control.tar.gz"})
            for nested in ("data.tar.gz", "control.tar.gz"):
                member = next(item for item in package if item.name.removeprefix("./") == nested)
                with tarfile.open(fileobj=package.extractfile(member), mode="r:gz") as contents:
                    package_entries(contents)
    source.extractall(pathlib.Path(output))
PY
data="$work/data"
for side in a b; do
  cmp "$data/source-identity.json" "$data/build-provenance/$side/source-identity.json"
  jq -e --arg side "$side" --arg sha "$SOURCE_SHA" --arg tree "$tree" \
    --arg digest "$(sha256sum "$data/build-provenance/$side/build-inputs.json" | awk '{print $1}')" '
    .source_sha == $sha and .source_tree == $tree and .independent_checkouts == 2 and
    .byte_identical == true and .build_inputs_sha256[$side] == $digest
  ' "$data/reproducibility.json" >/dev/null
done
python3 -I scripts/verify-router-ui-package-candidate.py source --source-sha "$SOURCE_SHA" \
  --source-tree "$tree" --app-version "$APP_VERSION" --package-version "$PACKAGE_VERSION" \
  --channel "$RELEASE_CHANNEL" > "$work/source-verified.json"
cmp "$work/source-verified.json" "$data/source-identity.json"
for ipk in "$data/ipk/"*.ipk; do
  cmp "$ipk" "$data/feed/${ipk##*/}"
done
(
  cd "$data/feed"
  sha256sum ./*.ipk ./Packages ./Packages.gz | sed 's@  \./@  @' > "$work/feed-verified.sha256"
)
cmp "$work/feed-verified.sha256" "$data/feed/SHA256SUMS"
[ ! -e "$RUNNER_TEMP/canonical" ]
mv "$data" "$RUNNER_TEMP/canonical"
