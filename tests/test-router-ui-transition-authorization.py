#!/usr/bin/env python3
"""Exercise release transition authorization without building historical packages."""
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent
SUPPORTED_RCS = (5, 6, 14, 15, 16, 22)


def block(path, expression):
    match = re.search(expression, path.read_text(), re.MULTILINE | re.DOTALL)
    if not match:
        raise AssertionError("cannot locate release contract in " + path.name)
    return match.group(0)


class TransitionAuthorization(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.producer = block(
            ROOT / "scripts/stage-router-release.sh",
            r'^SUPPORTED_OPENWRT=.*?^fi$',
        )
        cls.validator = block(
            ROOT / "scripts/validate-staged-release.sh",
            r'^if \[ "\$APP_VERSION" = 0\.7\.13 \]; then\n  jq -e .*?^fi$',
        )

    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory(prefix="router-ui-transition-contract-")
        self.addCleanup(self.scratch.cleanup)
        self.manifest = Path(self.scratch.name) / "contract.json"

    def run_shell(self, script, env, expected=0):
        result = subprocess.run(
            ["sh", "-eu", "-c", script], env=dict(os.environ, **env),
            text=True, capture_output=True,
        )
        self.assertEqual(result.returncode, expected, result.stderr)
        return result.stdout

    def identity(self, channel):
        # Exercise both supported target tuples even after a metadata-only
        # stable promotion; these are JSON contracts, never package fixtures.
        app, package = "0.7.11-rc.24", "0.7.11~rc24-1"
        if channel == "stable":
            app, package = "0.7.11", "0.7.11-1"
        return {"ROOT_DIR": str(ROOT), "APP_VERSION": app, "PKG_VERSION": package,
                "PREMIER_ROUTER_HOST_TEST": "1",
                "EXPECTED_CANDIDATE_APP_VERSION": app,
                "EXPECTED_CANDIDATE_PACKAGE_VERSION": package,
                "RELEASE_CHANNEL": channel, "MANIFEST": str(self.manifest)}

    def make_manifest(self, channel):
        env = self.identity(channel)
        transitions = json.loads(self.run_shell(
            self.producer + '\nprintf "%s\\n" "$TRANSITIONS_JSON"', env))
        document = {"app_version": env["APP_VERSION"],
                    "package_version": env["PKG_VERSION"], "transitions": transitions}
        self.manifest.write_text(json.dumps(document))
        return document, env

    def validate(self, env, expected=0):
        self.run_shell('fail() { echo "$*" >&2; exit 1; }\n' + self.validator,
                       env, expected)

    def test_rc7_is_explicitly_unsupported_without_rewriting_history(self):
        matrix = json.loads((ROOT / "release/transition-matrix.json").read_text())
        rc7 = [item for item in matrix["baselines"] if item["version"] == "0.7.11-rc.7"]
        self.assertEqual(len(rc7), 1)
        self.assertEqual(rc7[0]["support"], "unsupported")
        self.assertEqual(rc7[0]["tag_commit"], "97da893062ebed1e27e9b35dbf0b68f248c12dd7")
        self.assertEqual(rc7[0]["tree"], "db5e610c25eeda74f0ec0c931145249669eced69")

    def test_generated_contract_and_actual_runtime_authorization(self):
        for channel in ("candidate", "stable"):
            with self.subTest(channel=channel):
                document, env = self.make_manifest(channel)
                self.validate(env)
                expected = {("0.7.11-rc." + str(rc), 2) for rc in SUPPORTED_RCS}
                matrix = json.loads((ROOT / "release/transition-matrix.json").read_text())
                expected.update((row["version"], 1) for row in matrix["baselines"]
                                if row["published_release"])
                self.assertEqual({(row["source_version"], row["source_protocol"])
                                  for row in document["transitions"]}, expected)
                runtime = '. "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"\n'
                for version, protocol in sorted(expected):
                    self.run_shell(runtime + 'pr_transition_supported "$MANIFEST" "$SOURCE" "$PROTOCOL"',
                                   dict(env, SOURCE=version, PROTOCOL=str(protocol)))
                for version in ("0.7.11-rc.7", "0.7.11-rc.18"):
                    self.run_shell(runtime + 'pr_transition_supported "$MANIFEST" "$SOURCE" 2',
                                   dict(env, SOURCE=version), expected=1)

    def test_validator_rejects_rc7_authorization_injection(self):
        for channel in ("candidate", "stable"):
            with self.subTest(channel=channel):
                document, env = self.make_manifest(channel)
                document["transitions"].append({"source_version": "0.7.11-rc.7",
                                                "source_protocol": 2, "mode": "package-v2-rc"})
                self.manifest.write_text(json.dumps(document))
                self.validate(env, expected=1)

    def test_patch_authorizes_only_published_0_7_11_with_protocol_2(self):
        env = dict(self.identity("stable"), APP_VERSION="0.7.12", PKG_VERSION="0.7.12-1",
                   IMAGES_JSON="[]")
        document = json.loads(self.run_shell(
            self.producer + '\n' +
            'jq -n --argjson supported_openwrt "$SUPPORTED_OPENWRT" '
            '--argjson supported_targets "$SUPPORTED_TARGETS" '
            '--argjson transitions "$TRANSITIONS_JSON" '
            '\'{channel:"stable",images:[], $supported_openwrt,$supported_targets,$transitions}\'', env))
        self.manifest.write_text(json.dumps(document))
        self.validate(env)
        transition = '. "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"\n'
        transition += 'pr_transition_supported "$MANIFEST" "$SOURCE" "$PROTOCOL"'
        self.run_shell(transition, dict(env, SOURCE="0.7.11", PROTOCOL="2"))
        for source, protocol in (("0.7.11", "1"), ("0.7.10", "1"), ("0.7.11-rc.24", "2")):
            self.run_shell(transition, dict(env, SOURCE=source, PROTOCOL=protocol), expected=1)
        document["transitions"][0]["source_protocol"] = 1
        self.manifest.write_text(json.dumps(document))
        self.validate(env, expected=1)

    def test_managed_migration_does_not_authorize_automatic_offers(self):
        env = dict(self.identity("stable"), APP_VERSION="0.7.13", PKG_VERSION="0.7.13-4",
                   IMAGES_JSON="[]")
        document = json.loads(self.run_shell(self.producer + "\n" + """
            jq -n --arg package_version "$PKG_VERSION" --argjson supported_openwrt "$SUPPORTED_OPENWRT" \
                --argjson supported_targets "$SUPPORTED_TARGETS" \
                --argjson transitions "$TRANSITIONS_JSON" \
                --argjson managed_transitions "$MANAGED_TRANSITIONS_JSON" \
                --argjson managed_revision "$MANAGED_REVISION_JSON" \
                '{channel:"stable",images:[], $package_version,$supported_openwrt,$supported_targets,$transitions,$managed_transitions,$managed_revision}'
            """, env))
        self.manifest.write_text(json.dumps(document))
        self.validate(env)
        transition = """
            . "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"
            pr_transition_supported "$MANIFEST" "$SOURCE" "$PROTOCOL" "$MODE"
            """
        for source, protocol in (("0.7.9", "1"), ("0.7.10", "1"), ("0.7.11", "2"), ("0.7.12", "2")):
            case = dict(env, SOURCE=source, PROTOCOL=protocol)
            self.run_shell(transition, dict(case, MODE=""), expected=1)
            self.run_shell(transition, dict(case, MODE="managed"))
        document["transitions"] = document["managed_transitions"]
        self.manifest.write_text(json.dumps(document))
        self.validate(env, expected=1)

        document["transitions"] = []
        document["package_version"] = "0.7.13-5"
        self.manifest.write_text(json.dumps(document))
        self.validate(dict(env, PKG_VERSION="0.7.13-5"), expected=1)
        document["managed_revision"] = None
        self.manifest.write_text(json.dumps(document))
        self.validate(dict(env, PKG_VERSION="0.7.13-5"))

    def test_managed_revision_requires_exact_installed_manifest_and_newer_package(self):
        installed = self.manifest.with_name("installed.json")
        installed.write_text(json.dumps({"app_version": "0.7.13", "package_version": "0.7.13-3"}))
        revision = {"source_package_version": "0.7.13-3",
                    "source_manifest_sha256": sha256(installed.read_bytes()).hexdigest()}
        manifest = {"app_version": "0.7.13", "package_version": "0.7.13-4", "managed_revision": revision}
        self.manifest.write_text(json.dumps(manifest))
        env = dict(self.identity("stable"), PR_INSTALLED_MANIFEST_FILE=str(installed))
        call = """
            . "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"
            pr_managed_revision_allowed "$MANIFEST"
            """
        self.run_shell(call, env)
        for changes in ({"package_version": "0.7.13-1"},
                        {"app_version": "0.7.14"},
                        {"managed_revision": dict(revision, source_package_version="0.7.13-1")},
                        {"managed_revision": dict(revision, source_manifest_sha256="0" * 64)},
                        {"managed_revision": {}}):
            self.manifest.write_text(json.dumps(dict(manifest, **changes)))
            self.run_shell(call, env, expected=1)
        self.manifest.write_text(json.dumps(manifest))
        installed.write_text(installed.read_text() + "\n")
        self.run_shell(call, env, expected=1)

    def test_stable_repair_limits_legacy_and_same_version_transitions(self):
        env = dict(self.identity("stable"), APP_VERSION="0.7.13", PKG_VERSION="0.7.13-8",
                   IMAGES_JSON="[]")
        document = json.loads(self.run_shell(self.producer + "\n" + """
            jq -n --arg package_version "$PKG_VERSION" --argjson supported_openwrt "$SUPPORTED_OPENWRT" \
                --argjson supported_targets "$SUPPORTED_TARGETS" --argjson transitions "$TRANSITIONS_JSON" \
                --argjson managed_transitions "$MANAGED_TRANSITIONS_JSON" \
                --argjson managed_revisions "$MANAGED_REVISIONS_JSON" \
                '{channel:"stable",images:[], $package_version,$supported_openwrt,$supported_targets,$transitions,$managed_transitions,$managed_revisions}'
            """, env))
        self.manifest.write_text(json.dumps(document))
        self.validate(env)
        library = '. "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"\n'
        self.run_shell(library + 'pr_transition_supported "$MANIFEST" 0.7.9.1 1 managed', env)
        for source, protocol, mode in (("0.7.9.1", 1, "auto"), ("0.7.9.1", 2, "managed"),
                                       ("0.7.9.2", 1, "managed")):
            self.run_shell(library + 'pr_transition_supported "$MANIFEST" "$source" "$protocol" "$mode"',
                           dict(env, source=source, protocol=str(protocol), mode=mode), expected=1)

        capabilities = []
        installed = self.manifest.with_name("installed.json")
        for package in ("0.7.13-4", "0.7.13-7"):
            installed.write_text(json.dumps({"app_version": "0.7.13", "package_version": package}))
            capabilities.append({"source_package_version": package,
                                 "source_manifest_sha256": sha256(installed.read_bytes()).hexdigest()})
        document["app_version"] = "0.7.13"
        document["managed_revisions"] = capabilities
        self.manifest.write_text(json.dumps(document))
        auth_env = dict(env, PR_INSTALLED_MANIFEST_FILE=str(installed))
        for package in ("0.7.13-4", "0.7.13-7"):
            installed.write_text(json.dumps({"app_version": "0.7.13", "package_version": package}))
            self.run_shell(library + 'pr_managed_revision_allowed "$MANIFEST" "$PACKAGE"',
                           dict(auth_env, PACKAGE=package))
            self.run_shell(library + 'pr_managed_revision_allowed "$MANIFEST" 0.7.13-5',
                           auth_env, expected=1)
            installed.write_text(installed.read_text() + "\n")
            self.run_shell(library + 'pr_managed_revision_allowed "$MANIFEST"', auth_env, expected=1)

    def test_rc22_hardware_source_requires_protocol2(self):
        runtime = '. "$ROOT_DIR/luci-vpn-ui/files/usr/libexec/premier-router/update-lib.sh"\n'
        for channel in ("candidate", "stable"):
            with self.subTest(channel=channel):
                _, env = self.make_manifest(channel)
                for protocol in (1, 3):
                    self.run_shell(
                        runtime + 'pr_transition_supported "$MANIFEST" 0.7.11-rc.22 "$PROTOCOL"',
                        dict(env, PROTOCOL=str(protocol)), expected=1)
                self.run_shell(
                    runtime + 'pr_transition_supported "$MANIFEST" 0.7.11-rc.22 2', env)

    def test_validator_rejects_missing_rc22_transition(self):
        for channel in ("candidate", "stable"):
            with self.subTest(channel=channel):
                document, env = self.make_manifest(channel)
                document["transitions"] = [row for row in document["transitions"]
                                           if row["source_version"] != "0.7.11-rc.22"]
                self.manifest.write_text(json.dumps(document))
                self.validate(env, expected=1)

    def test_validator_rejects_wrong_rc22_protocol(self):
        for channel in ("candidate", "stable"):
            for protocol in (1, 3):
                with self.subTest(channel=channel, protocol=protocol):
                    document, env = self.make_manifest(channel)
                    for row in document["transitions"]:
                        if row["source_version"] == "0.7.11-rc.22":
                            row["source_protocol"] = protocol
                    self.manifest.write_text(json.dumps(document))
                    self.validate(env, expected=1)

    def test_validator_preserves_every_real_protocol2_baseline(self):
        for channel in ("candidate", "stable"):
            for rc in SUPPORTED_RCS:
                with self.subTest(channel=channel, removed_rc=rc):
                    document, env = self.make_manifest(channel)
                    document["transitions"] = [row for row in document["transitions"]
                                               if row["source_version"] != "0.7.11-rc." + str(rc)]
                    self.manifest.write_text(json.dumps(document))
                    self.validate(env, expected=1)


if __name__ == "__main__":
    unittest.main()
