import io
import json
import re
import unittest
from pathlib import Path
from unittest import mock

from provisioning.scripts.router_network import (
    CLOUD_INIT_CONFIG,
    DATA_LINK_SERVICE_PATH,
    DATA_LINK_SERVICE_UNIT,
    DATA_RECONFIGURE_PATH,
    DATA_RECONFIGURE_SCRIPT,
    DEFAULT_MTU,
    FOREVER,
    build_data_netplan,
    data_link_ready,
    default_gateway_for_address,
    fetch_gce_nic_mac,
    remove_conflicting_interface,
    resolve_mac,
)


class RouterNetworkTest(unittest.TestCase):
    def test_removes_duplicate_data_nic_without_changing_control_nic(self):
        original = {
            "network": {
                "version": 2,
                "ethernets": {
                    "ens4": {
                        "match": {"macaddress": "42:01:c0:a8:0b:0a"},
                        "dhcp4": True,
                    },
                    "ens5": {
                        "match": {"macaddress": "42:01:c0:a8:0a:0a"},
                        "dhcp4": True,
                    },
                },
            }
        }
        fixed = remove_conflicting_interface(original, "42:01:C0:A8:0A:0A")
        self.assertEqual(list(fixed["network"]["ethernets"]), ["ens4"])
        self.assertEqual(
            fixed["network"]["ethernets"]["ens4"],
            original["network"]["ethernets"]["ens4"],
        )
        self.assertIn("ens5", original["network"]["ethernets"])
        self.assertEqual(
            remove_conflicting_interface(fixed, "42:01:c0:a8:0a:0a"), fixed
        )

    def test_refuses_to_remove_the_only_interface(self):
        network = {
            "network": {
                "ethernets": {"ens4": {"match": {"macaddress": "42:01:c0:a8:0a:0a"}}}
            }
        }
        with self.assertRaises(ValueError):
            remove_conflicting_interface(network, "42:01:c0:a8:0a:0a")

    def test_rejects_invalid_mac(self):
        with self.assertRaises(ValueError):
            remove_conflicting_interface({"network": {"ethernets": {}}}, "invalid")


class BuildDataNetplanTest(unittest.TestCase):
    def test_builds_gce_jumbo_netplan_with_default_gateway(self):
        self.assertEqual(default_gateway_for_address("192.168.10.10/24"), "192.168.10.1")
        doc = build_data_netplan(
            data_mac="42:01:C0:A8:0A:0A",
            address="192.168.10.10/24",
            routes=[
                "192.168.1.0/24",
                "192.168.2.0/24",
                "192.168.3.0/24",
                "192.168.4.0/24",
            ],
        )
        self.assertEqual(DEFAULT_MTU, 8896)
        data0 = doc["network"]["ethernets"]["data0"]
        self.assertEqual(data0["match"], {"macaddress": "42:01:c0:a8:0a:0a"})
        self.assertEqual(data0["set-name"], "data0")
        self.assertIs(data0["dhcp4"], False)
        self.assertEqual(data0["mtu"], 8896)
        self.assertEqual(data0["addresses"], ["192.168.10.10/24"])
        self.assertEqual(
            data0["routes"],
            [
                {"to": "192.168.1.0/24", "via": "192.168.10.1"},
                {"to": "192.168.2.0/24", "via": "192.168.10.1"},
                {"to": "192.168.3.0/24", "via": "192.168.10.1"},
                {"to": "192.168.4.0/24", "via": "192.168.10.1"},
            ],
        )

    def test_fetches_mac_from_gce_metadata_server(self):
        fake_response = mock.MagicMock()
        fake_response.__enter__.return_value = io.BytesIO(b"42:01:C0:A8:0A:0A\n")
        with mock.patch("urllib.request.urlopen", return_value=fake_response) as urlopen:
            mac = fetch_gce_nic_mac(nic_index=1)
        self.assertEqual(mac, "42:01:c0:a8:0a:0a")
        request = urlopen.call_args.args[0]
        self.assertEqual(
            request.full_url,
            "http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/1/mac",
        )
        self.assertEqual(request.get_header("Metadata-flavor"), "Google")

    def test_resolve_mac_prefers_explicit_then_existing_then_metadata(self):
        self.assertEqual(resolve_mac("42:01:00:00:00:01"), "42:01:00:00:00:01")
        self.assertEqual(
            resolve_mac("auto", existing_mac="42:01:00:00:00:02"),
            "42:01:00:00:00:02",
        )
        with mock.patch(
            "provisioning.scripts.router_network.fetch_gce_nic_mac",
            return_value="42:01:00:00:00:03",
        ) as fetch:
            self.assertEqual(resolve_mac("auto"), "42:01:00:00:00:03")
            fetch.assert_called_once_with(nic_index=1)


class DataLinkReadyTest(unittest.TestCase):
    ADDRESS = "192.168.170.10/24"
    DESTINATIONS = ["192.168.161.0/24", "192.168.162.0/24"]

    def ready(self, lifetime=FOREVER, destinations=DESTINATIONS, state="configured"):
        addresses = [
            {
                "ifname": "data0",
                "addr_info": [
                    {
                        "local": "192.168.170.10",
                        "prefixlen": 24,
                        "valid_life_time": lifetime,
                    }
                ],
            }
        ]
        routes = [{"dst": "192.168.170.0/24", "protocol": "kernel"}] + [
            {"dst": dst, "gateway": "192.168.170.1", "protocol": "static"}
            for dst in destinations
        ]
        return data_link_ready(
            addresses, routes, state, self.ADDRESS, self.DESTINATIONS
        )

    def test_accepts_static_address_with_all_routes(self):
        self.assertTrue(self.ready())

    def test_rejects_address_left_by_dhcp(self):
        self.assertFalse(self.ready(lifetime=3553))

    def test_rejects_missing_route(self):
        self.assertFalse(self.ready(destinations=self.DESTINATIONS[:1]))

    def test_rejects_link_still_configuring(self):
        self.assertFalse(self.ready(state="configuring"))


class RouterUserDataTest(unittest.TestCase):
    def test_writes_the_same_files_as_terraform_router_user_data(self):
        locals_tf = (
            Path(__file__).resolve().parents[2] / "gcp" / "locals.tf"
        ).read_text()
        for name, expected in [
            ("router_cloud_init_config", CLOUD_INIT_CONFIG),
            ("router_data_reconfigure_path", DATA_RECONFIGURE_PATH),
            ("router_data_reconfigure_script", DATA_RECONFIGURE_SCRIPT),
            ("router_data_link_service_path", DATA_LINK_SERVICE_PATH),
            ("router_data_link_service_unit", DATA_LINK_SERVICE_UNIT),
        ]:
            match = re.search(rf"{name}\s*=\s*(\"(?:[^\"\\]|\\.)*\")", locals_tf)
            self.assertIsNotNone(match, name)
            self.assertEqual(json.loads(match.group(1)), expected, name)

    def test_data_link_service_avoids_cloud_final_cycle(self):
        self.assertIn("After=systemd-networkd.service cloud-final.service", DATA_LINK_SERVICE_UNIT)
        self.assertIn("WantedBy=cloud-init.target", DATA_LINK_SERVICE_UNIT)
        self.assertNotIn("WantedBy=multi-user.target", DATA_LINK_SERVICE_UNIT)
