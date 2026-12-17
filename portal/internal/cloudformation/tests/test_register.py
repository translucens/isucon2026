import importlib.util
import io
import json
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "register", Path(__file__).parents[1] / "files/register.py"
)
register = importlib.util.module_from_spec(spec)
spec.loader.exec_module(register)


class RegistrationTest(unittest.TestCase):
    def test_metadata_uses_gce_metadata_flavor_header(self):
        requests = []

        def request(req, timeout):
            requests.append(req)
            return io.BytesIO(b"203.0.113.2\n")

        with patch.object(register, "urlopen", request):
            self.assertEqual(
                register.metadata()(
                    "instance/network-interfaces/0/access-configs/0/external-ip"
                ),
                "203.0.113.2",
            )
        self.assertEqual(
            requests[0].full_url,
            "http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip",
        )
        self.assertEqual(requests[0].get_header("Metadata-flavor"), "Google")

    def test_report_is_registration_only_and_carries_real_gce_router_metadata(self):
        metadata = {
            "instance/id": "1234567890123456789",
            "instance/network-interfaces/0/ip": "192.168.11.10",
            "instance/network-interfaces/1/ip": "192.168.10.10",
            "instance/network-interfaces/0/access-configs/0/external-ip": "203.0.113.5",
        }
        requests = []

        def request(req, timeout):
            requests.append(req)
            response = io.BytesIO(b"")
            response.status = 204
            return response

        with patch.object(register, "urlopen", request):
            register.register(
                {"host": "portal.example", "token": "signed", "number": 5},
                metadata.__getitem__,
            )
        self.assertEqual(
            requests[0].full_url, "https://portal.example/api/instance_registrations"
        )
        self.assertEqual(
            json.loads(requests[0].data),
            {
                "token": "signed",
                "number": 5,
                "instance_id": "1234567890123456789",
                "private_ipv4_address": "192.168.10.10",
                "public_ipv4_address": "203.0.113.5",
            },
        )

    def test_server_uses_primary_nic_ip(self):
        metadata = {
            "instance/id": "9876543210",
            "instance/network-interfaces/0/ip": "192.168.1.10",
            "instance/network-interfaces/0/access-configs/0/external-ip": "203.0.113.1",
        }
        requests = []

        def request(req, timeout):
            requests.append(req)
            response = io.BytesIO(b"")
            response.status = 204
            return response

        with patch.object(register, "urlopen", request):
            register.register(
                {"host": "portal.example", "token": "signed", "number": 1},
                metadata.__getitem__,
            )
        self.assertEqual(
            json.loads(requests[0].data)["private_ipv4_address"], "192.168.1.10"
        )

    def test_failed_registration_is_retried_by_systemd(self):
        response = io.BytesIO(b"")
        response.status = 503
        with patch.object(register, "urlopen", return_value=response):
            with self.assertRaises(RuntimeError):
                register.register(
                    {"host": "portal.example", "token": "signed", "number": 1},
                    lambda _: "unused",
                )
