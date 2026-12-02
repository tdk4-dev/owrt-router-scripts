"""Targeted tests for installer diagnostics and secret file handling."""
from io import BytesIO
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import install


class InstallerTests(unittest.TestCase):
    def test_command_failure_does_not_include_captured_output(self):
        with self.assertRaisesRegex(install.SetupError, r"^test command: exit status 9$"):
            install.command(["sh", "-c", "echo fake-secret >&2; exit 9"], "test command")

    def test_panel_rejection_does_not_include_response_body(self):
        session = install.PanelSession({"panel_port": 2053, "panel_path": "/staging/"})
        response = BytesIO(b'{"success": false, "msg": "fake-secret"}')
        with patch.object(session.opener, "open", return_value=response):
            with self.assertRaisesRegex(install.SetupError, r"^panel rejected request: login$"):
                session.request("login", {"password": "fake-secret"})

    def test_creds_file_uses_private_permissions(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "panel-login.json"
            install.write_private(path, {"password": "fake-secret"})
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
