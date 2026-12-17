import importlib.util
import json
from pathlib import Path
import tempfile
import types
import unittest
from unittest.mock import patch

# Serialization is not the subject of these tests. JSON is also valid YAML;
# using it here lets bootstrap behavior run without host PyYAML installation.
spec = importlib.util.spec_from_file_location(
    "router_bootstrap", Path(__file__).parents[1] / "files/router-bootstrap.py"
)
bootstrap = importlib.util.module_from_spec(spec)
with patch.dict(
    "sys.modules",
    {
        "yaml": types.SimpleNamespace(safe_load=json.loads, safe_dump=json.dumps),
        "register": types.SimpleNamespace(metadata=lambda: None),
    },
):
    spec.loader.exec_module(bootstrap)


class RouterBootstrapTest(unittest.TestCase):
    def test_boot_and_reboot_preserve_public_nic_and_restore_data_routes(self):
        metadata = {
            "instance/network-interfaces/0/mac": "aa:aa:aa:aa:aa:aa",
            "instance/network-interfaces/1/mac": "bb:bb:bb:bb:bb:bb",
        }
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            path = lambda name: root / name.lstrip("/")
            generated = path("/etc/netplan/50-cloud-init.yaml")
            generated.parent.mkdir(parents=True)
            path("/etc/cloud/cloud.cfg.d").mkdir(parents=True)
            public = {"match": {"macaddress": "aa:aa:aa:aa:aa:aa"}, "dhcp4": True}
            generated.write_text(
                json.dumps(
                    {
                        "network": {
                            "version": 2,
                            "ethernets": {
                                "ens4": public,
                                "ens5": {
                                    "match": {"macaddress": "bb:bb:bb:bb:bb:bb"},
                                    "dhcp4": True,
                                },
                            },
                        }
                    }
                )
            )
            ready = json.dumps(
                [{"dst": f"192.168.{n}.0/24"} for n in range(1, 5)]
                + [{"dst": "35.191.0.0/16"}, {"dst": "130.211.0.0/22"}]
            ).encode()
            with (
                patch.object(bootstrap, "Path", path),
                patch.object(bootstrap.subprocess, "run") as run,
                patch.object(
                    bootstrap.subprocess,
                    "check_output",
                    side_effect=[b"[]", ready, ready],
                ),
                patch.object(bootstrap.time, "sleep"),
            ):
                bootstrap.configure(metadata.__getitem__)
                bootstrap.configure(metadata.__getitem__)
            actual = json.loads(generated.read_text())["network"]["ethernets"]
            self.assertEqual(actual, {"ens4": public})
            data = json.loads(path("/etc/netplan/90-isucon.yaml").read_text())[
                "network"
            ]["ethernets"]["data0"]
            self.assertEqual(data["addresses"], ["192.168.10.10/24", "192.168.10.20/32"])
            self.assertEqual(data["mtu"], 8896)
            self.assertFalse(data["dhcp4"])
            self.assertEqual(len(data["routes"]), 6)
            self.assertEqual(run.call_count, 4)
            self.assertEqual(
                path("/etc/netplan/90-isucon.yaml").stat().st_mode & 0o777, 0o600
            )

    def test_missing_data_nic_fails_for_systemd_retry(self):
        with self.assertRaises(RuntimeError):
            bootstrap.configure(lambda _: "")
