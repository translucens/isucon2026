import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def default_infra(
    worker_size=1,
    notifyloop_size=1,
    bot_size=0,
    zone_count=3,
):
    return {
        "projectId": "isucon-portal-test",
        "name": "portal-test",
        "region": "asia-northeast1",
        "availabilityZones": [
            "asia-northeast1-a",
            "asia-northeast1-b",
            "asia-northeast1-c",
        ][:zone_count],
        "zoneCount": zone_count,
        "repository": "asia-northeast1-docker.pkg.dev/isucon-portal-test/portal-test/portal-test",
        "configBucket": "isucon-portal-test-portal-test-config",
        "portalService": "portal-test-portal",
        "migrateJob": "portal-test-migrate",
        "migs": {
            "worker": {
                "name": "portal-test-worker-mig",
                "targetSize": worker_size,
                "singleton": False,
                "releaseUri": "gs://isucon-portal-test-portal-test-config/releases/worker.json",
            },
            "notifyloop": {
                "name": "portal-test-notifyloop-mig",
                "targetSize": notifyloop_size,
                "singleton": True,
                "releaseUri": "gs://isucon-portal-test-portal-test-config/releases/notifyloop.json",
            },
            "bot": {
                "name": "portal-test-bot-mig",
                "targetSize": bot_size,
                "singleton": True,
                "releaseUri": "gs://isucon-portal-test-portal-test-config/releases/bot.json",
            },
        },
    }


FAKE_GCLOUD = """#!/bin/sh
set -eu
printf "%s\\n" "$*" >> "$TRACE"
if [ "$1" = "storage" ] && [ "$2" = "cp" ]; then
  src="$3"
  dst="$4"
  case "$src" in
  gs://*)
    cp "$INFRA_SOURCE" "$dst"
    ;;
  *)
    cp "$src" "$UPLOADS/$(basename "$src")"
    ;;
  esac
  exit 0
fi
if [ "$1" = "run" ] && [ "$2" = "jobs" ] && [ "$3" = "execute" ] && [ "$FAIL_MIGRATION" = "1" ]; then
  exit 1
fi
exit 0
"""


class DeployTest(unittest.TestCase):
    def run_deploy(
        self,
        infra=None,
        migration_failure=False,
        digest=None,
        config_uri="gs://isucon-portal-test-portal-test-config/infra.json",
    ):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            trace = path / "trace"
            uploads = path / "uploads"
            uploads.mkdir()
            infra_source = path / "infra-source.json"
            infra_source.write_text(json.dumps(infra or default_infra()), encoding="utf-8")

            gcloud = path / "gcloud"
            gcloud.write_text(FAKE_GCLOUD, encoding="utf-8")
            gcloud.chmod(0o755)

            result = subprocess.run(
                ["sh", str(ROOT / "deploy.sh")],
                env=dict(
                    os.environ,
                    PATH=str(path) + os.pathsep + os.environ["PATH"],
                    TRACE=str(trace),
                    UPLOADS=str(uploads),
                    INFRA_SOURCE=str(infra_source),
                    FAIL_MIGRATION="1" if migration_failure else "0",
                    PORTAL_CONFIG_URI=config_uri,
                    IMAGE_DIGEST=digest or "sha256:" + "a" * 64,
                ),
                capture_output=True,
                text=True,
                check=False,
            )
            calls = trace.read_text(encoding="utf-8").splitlines() if trace.exists() else []
            uploaded = {
                p.name: json.loads(p.read_text(encoding="utf-8"))
                for p in uploads.glob("*.json")
            }
            return result, calls, uploaded

    def test_mutable_image_is_rejected_before_gcloud(self):
        result, calls, _ = self.run_deploy(digest="latest")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])

    def test_non_gcs_config_uri_is_rejected_before_gcloud(self):
        result, calls, _ = self.run_deploy(config_uri="s3://bucket/infra.json")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])

    def test_failed_migration_never_deploys_portal_or_migs(self):
        result, calls, uploaded = self.run_deploy(migration_failure=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(calls), 3)
        self.assertTrue(calls[0].startswith("storage cp gs://"))
        self.assertIn("run jobs update portal-test-migrate", calls[1])
        self.assertIn("run jobs execute portal-test-migrate", calls[2])
        self.assertIn("--wait", calls[2])
        self.assertEqual(uploaded, {})

    def test_normal_deploy_runs_migrate_then_portal_then_active_migs(self):
        digest = "sha256:" + "b" * 64
        expected_image = (
            "asia-northeast1-docker.pkg.dev/isucon-portal-test/portal-test/portal-test@"
            + digest
        )
        result, calls, uploaded = self.run_deploy(digest=digest)
        self.assertEqual(result.returncode, 0, result.stderr)

        # Release pointers uploaded for all 3 MIG services
        self.assertEqual(
            uploaded,
            {
                "release-worker.json": {"image": expected_image},
                "release-notifyloop.json": {"image": expected_image},
                "release-bot.json": {"image": expected_image},
            },
        )

        # Verify exact rollout sequence and singleton zero-overlap policy
        self.assertIn("run jobs update portal-test-migrate", calls[1])
        self.assertIn(f"--image={expected_image}", calls[1])
        self.assertIn("run jobs execute portal-test-migrate", calls[2])
        self.assertIn("run services update portal-test-portal", calls[3])
        self.assertIn(f"--image={expected_image}", calls[3])

        worker_replace = [c for c in calls if "rolling-action replace portal-test-worker-mig" in c]
        self.assertEqual(len(worker_replace), 1)
        self.assertIn("--max-surge=3 --max-unavailable=0", worker_replace[0])

        notifyloop_replace = [
            c for c in calls if "rolling-action replace portal-test-notifyloop-mig" in c
        ]
        self.assertEqual(len(notifyloop_replace), 1)
        self.assertIn("--max-surge=0 --max-unavailable=3", notifyloop_replace[0])

        # Bot has targetSize=0 by default, so rolling-action replace must NOT run
        bot_replace = [c for c in calls if "portal-test-bot-mig" in c]
        self.assertEqual(bot_replace, [])

        wait_calls = [c for c in calls if "wait-until" in c and "--stable" in c]
        self.assertEqual(len(wait_calls), 2)

    def test_enabled_bot_rolls_with_zero_surge(self):
        result, calls, _ = self.run_deploy(
            infra=default_infra(worker_size=1, notifyloop_size=1, bot_size=1)
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        bot_replace = [c for c in calls if "rolling-action replace portal-test-bot-mig" in c]
        self.assertEqual(len(bot_replace), 1)
        self.assertIn("--max-surge=0 --max-unavailable=3", bot_replace[0])
        self.assertTrue(
            any("wait-until portal-test-bot-mig" in c and "--stable" in c for c in calls)
        )

    def test_standby_updates_portal_and_pointers_without_rolling_stopped_migs(self):
        result, calls, uploaded = self.run_deploy(
            infra=default_infra(worker_size=0, notifyloop_size=0, bot_size=0)
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(uploaded), 3)
        self.assertFalse(any("rolling-action replace" in c for c in calls))
        self.assertTrue(any("run services update portal-test-portal" in c for c in calls))


if __name__ == "__main__":
    unittest.main()
