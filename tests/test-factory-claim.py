#!/usr/bin/env python3
"""Exercise the Factory proof and extraction gates without a firmware build."""
import hashlib
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'image-overlay/www/cgi-bin/firstboot-setup'


class FactorySafety(unittest.TestCase):
    def test_device_claim_consumed_once_and_invalid_proof_keeps_it(self):
        with tempfile.TemporaryDirectory() as work:
            folder = pathlib.Path(work)
            claim = folder / 'console-claim'
            proof = 'a' * 64
            digest = hashlib.sha256(proof.encode()).hexdigest()
            claim.write_text(f'{digest} 4102444800\n')
            prefix = f'FIRSTBOOT_SETUP_LIB_ONLY=1 . "$1"; CLAIM="{claim}"; '
            shell = prefix + 'provided="$2"; json_get() { printf "%s" "$provided"; }; consume_console_claim'
            invalid = subprocess.run(['sh', '-c', shell, 'test', str(SCRIPT), 'b' * 64])
            self.assertNotEqual(invalid.returncode, 0)
            self.assertTrue(claim.is_file())
            valid = subprocess.run(['sh', '-c', shell, 'test', str(SCRIPT), proof])
            self.assertEqual(valid.returncode, 0)
            self.assertFalse(claim.exists())
            replay = subprocess.run(['sh', '-c', shell, 'test', str(SCRIPT), proof])
            self.assertNotEqual(replay.returncode, 0)
            contents = SCRIPT.read_text().split('apply_setup() {', 1)[1]
            self.assertLess(contents.index('consume_console_claim'), contents.index('configure_account'))
            self.assertIn('[ "${HTTPS:-}" = on ]', contents)

    def test_mismatched_bytes_are_rejected_before_extraction(self):
        with tempfile.TemporaryDirectory() as work:
            root = pathlib.Path(work)
            archive = root / 'input'
            archive.write_bytes(b'synthetic archive identity fixture')
            extractor = ROOT / 'scripts/extract-verified-imagebuilder.sh'
            for kind in ('cache', 'download'):
                result = subprocess.run(['sh', str(extractor), str(archive), '0' * 64, work],
                                        capture_output=True, check=False)
                with self.subTest(kind=kind):
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(list(root.iterdir()), [archive])


if __name__ == '__main__':
    unittest.main()
