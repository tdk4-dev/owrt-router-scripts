#!/bin/sh
set -eu
root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
cd "$root"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/bin/sh
printf '%s\n' contacted > "$GATE_TRACE"
exit 1
STUB
chmod 700 "$work/bin/gh"
export PATH="$work/bin:$PATH" GATE_TRACE="$work/trace"
export SOURCE_SHA="$(git rev-parse HEAD)" GITHUB_SHA="$(git rev-parse HEAD)"
export GITHUB_REPOSITORY=fixture/router ARTIFACT_ID=1 RUNNER_TEMP="$work"
export ARTIFACT_ZIP_SHA256="$(printf '%064d' 1)"
export APP_VERSION=0.7.12 PACKAGE_VERSION=0.7.12-1 RELEASE_CHANNEL=stable
gate="$root/scripts/verify-production-signing-input.sh"
reject_before_api() {
  if env "$@" sh "$gate" >/dev/null 2>&1; then
    exit 1
  fi
  [ ! -e "$GATE_TRACE" ]
}
reject_before_api GITHUB_REF=refs/heads/codex/candidate GITHUB_REF_PROTECTED=true
reject_before_api GITHUB_REF=refs/heads/main GITHUB_REF_PROTECTED=false
reject_before_api GITHUB_REF=refs/heads/main GITHUB_REF_PROTECTED=true GITHUB_SHA="$(printf '%040d' 1)"
reject_before_api GITHUB_REF=refs/heads/main GITHUB_REF_PROTECTED=true ARTIFACT_ID=not-an-id
if env GITHUB_REF=refs/heads/main GITHUB_REF_PROTECTED=true sh "$gate" >/dev/null 2>&1; then
  exit 1
fi
[ -s "$GATE_TRACE" ] && [ ! -d "$work/canonical" ]
printf '%s\n' 'Signing gate rejected non-main, unprotected main and mismatched SHA before artifact access'
