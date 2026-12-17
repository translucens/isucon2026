"""Static invariant tests for Dockerfile and Terraform deployment definitions."""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TERRAFORM_DIR = ROOT / "terraform"


class DockerfileInvariantsTest(unittest.TestCase):
    def setUp(self):
        self.dockerfile = (ROOT / "Dockerfile").read_text(encoding="utf-8")

    def test_all_base_images_use_mirror_gcr(self):
        from_lines = [
            line.strip()
            for line in self.dockerfile.splitlines()
            if line.strip().startswith("FROM ")
        ]
        self.assertGreaterEqual(len(from_lines), 3)
        for line in from_lines:
            image = line.split()[1]
            self.assertTrue(
                image.startswith("mirror.gcr.io/library/"),
                f"Expected mirror.gcr.io/library/ image, got: {image}",
            )

    def test_removes_aws_rds_certificate_download(self):
        self.assertNotIn("rds.amazonaws.com", self.dockerfile)
        self.assertNotIn("global-bundle.pem", self.dockerfile)

    def test_builds_all_portal_binaries_and_runs_as_non_root(self):
        for cmd in (
            "./cmd/portal",
            "./cmd/worker",
            "./cmd/bot",
            "./cmd/notifyloop",
            "./cmd/migrate",
            "./cmd/import-registration",
            "./cmd/router-data-proxy-block",
        ):
            self.assertIn(cmd, self.dockerfile)
        self.assertIn("USER portal", self.dockerfile)
        self.assertIn("EXPOSE 8081", self.dockerfile)


class TerraformConfigInvariantsTest(unittest.TestCase):
    def test_legacy_aws_directories_are_removed(self):
        for legacy in ("pulumi", "ecspresso", ".ecspresso-version"):
            self.assertFalse((ROOT / legacy).exists(), f"{legacy} should be deleted")

    def test_tfvars_example_keeps_secrets_out_of_environment(self):
        example = (TERRAFORM_DIR / "terraform.tfvars.example").read_text(
            encoding="utf-8"
        )
        self.assertIn('"ISUXPORTAL_DISCORD_CHANNEL_ID"', example)
        self.assertIn("ISUXPORTAL_TEST_IMAGE", example)
        self.assertIn("ISUXPORTAL_CONTEST_IMAGE", example)
        self.assertIn("ISUXPORTAL_ROUTER_IMAGE", example)
        env_block = re.search(r"environment\s*=\s*\{(.*?)\}", example, re.DOTALL)
        self.assertIsNotNone(env_block)
        env_body = env_block.group(1)
        for forbidden in (
            "SECRET",
            "PASSWORD",
            "TOKEN",
            "PRIVATE_KEY",
            "WEBHOOK_URL",
            "ISUXPORTAL_DISCORD_INVITE_URL",
        ):
            self.assertNotIn(forbidden, env_body)

    def test_only_db_password_has_terraform_managed_secret_version(self):
        secrets_tf = (TERRAFORM_DIR / "secrets.tf").read_text(encoding="utf-8")
        versions = re.findall(
            r'resource\s+"google_secret_manager_secret_version"\s+"([^"]+)"',
            secrets_tf,
        )
        self.assertEqual(versions, ["db_password"])

    def test_github_deploy_sa_never_gets_secret_accessor(self):
        iam_tf = (TERRAFORM_DIR / "iam.tf").read_text(encoding="utf-8")
        # Ensure github_deploy is never bound to secretmanager.secretAccessor
        blocks = iam_tf.split('resource "')
        for block in blocks:
            if "github_deploy" in block:
                self.assertNotIn("secretmanager.secretAccessor", block)


if __name__ == "__main__":
    unittest.main()
