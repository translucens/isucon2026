"""Verify that provisioning/gcp/supervisor/image.sh builds, verifies assets, and resolves Artifact Registry digests."""

import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


class SupervisorImageTest(unittest.TestCase):
    def test_platform_selection_and_asset_verification(self):
        source = Path(__file__).resolve().parents[1] / "image.sh"
        for platform in (None, "linux/arm64"):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as d:
                root = Path(d)
                script = root / "provisioning/gcp/supervisor/image.sh"
                script.parent.mkdir(parents=True)
                shutil.copyfile(source, script)

                photos = root / "var/photos/merged.zip"
                digests = root / "var/photos/image-digests-large.bin"
                photos.parent.mkdir(parents=True)
                photos.write_bytes(b"archive-bytes")
                digests.write_bytes(b"digest-bytes")

                binaries = root / "bin"
                binaries.mkdir()
                docker = binaries / "docker"
                docker.write_text(
                    "#!/usr/bin/env python3\n"
                    "import hashlib, json, os, pathlib, sys\n"
                    "args = sys.argv[1:]\n"
                    "with open(os.environ['CALLS'], 'a') as f:\n"
                    "    f.write(json.dumps(args) + '\\n')\n"
                    "if args[0] == 'build':\n"
                    "    pathlib.Path(args[args.index('--iidfile') + 1]).write_text('sha256:abc')\n"
                    "elif args[0] == 'image':\n"
                    "    print('sha256:resolved')\n"
                    "elif args[0] == 'run':\n"
                    "    cmd = args[-1]\n"
                    "    if 'merged.zip' in cmd:\n"
                    "        print(hashlib.sha256(b'archive-bytes').hexdigest(), '/opt/isucon/photos/merged.zip')\n"
                    "    elif 'image-digests-large.bin' in cmd:\n"
                    "        print(hashlib.sha256(b'digest-bytes').hexdigest(), '/opt/isucon/photos/image-digests-large.bin')\n"
                )
                docker.chmod(0o755)

                gcloud = binaries / "gcloud"
                gcloud.write_text("#!/bin/sh\necho sha256:existing0123456789abcdef\n")
                gcloud.chmod(0o755)

                calls = root / "calls.jsonl"
                repo = "asia-northeast1-docker.pkg.dev/isucon2026-dev/isucon2026-supervisor-portal-dev"
                env = {
                    **os.environ,
                    "PATH": f"{binaries}:{os.environ['PATH']}",
                    "CALLS": str(calls),
                    "REPOSITORY": repo,
                }
                env.pop("SUPERVISOR_PLATFORM", None)
                if platform:
                    env["SUPERVISOR_PLATFORM"] = platform

                proc = subprocess.run(
                    ["bash", str(script)],
                    env=env,
                    check=True,
                    capture_output=True,
                    text=True,
                )
                self.assertEqual(
                    proc.stdout.strip(),
                    f"{repo}@sha256:existing0123456789abcdef",
                )
                commands = [json.loads(line) for line in calls.read_text().splitlines()]
                self.assertEqual(
                    [command[0] for command in commands],
                    ["build", "image", "run", "run"],
                )
                self.assertIn("sha256:resolved", commands[2])
                self.assertIn("sha256:resolved", commands[3])
                for command in (commands[0], commands[2], commands[3]):
                    self.assertEqual(
                        command[command.index("--platform") + 1],
                        platform or "linux/amd64",
                    )

    def test_cloud_init_template_handles_cos_noexec_and_readonly_root(self):
        template = (
            Path(__file__).resolve().parents[1]
            / "modules/supervisor-pool/templates/cloud-init.yaml.tftpl"
        ).read_text(encoding="utf-8")
        self.assertIn(
            "ExecStart=/bin/bash /var/lib/supervisor/run-supervisor.sh",
            template,
        )
        self.assertIn("umask 077", template)
        self.assertIn("export DOCKER_CONFIG=/run/supervisor-docker", template)
        self.assertIn('mkdir -p "$DOCKER_CONFIG"', template)
        self.assertIn("trap 'rm -rf \"$DOCKER_CONFIG\"' EXIT", template)
        self.assertLess(
            template.index("export DOCKER_CONFIG=/run/supervisor-docker"),
            template.index("docker login"),
        )
        self.assertLess(
            template.index('rm -rf "$DOCKER_CONFIG"\n\n      %{ if use_bench_proxy ~}'),
            template.index("exec docker run"),
        )


if __name__ == "__main__":
    unittest.main()
