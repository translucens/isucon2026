#!/usr/bin/env python3
"""Register this GCE instance on boot."""

import json
from pathlib import Path
from urllib.request import Request, urlopen

METADATA_BASE = "http://metadata.google.internal/computeMetadata/v1/"


def metadata():
    def get(path):
        with urlopen(
            Request(
                METADATA_BASE + path.lstrip("/"),
                headers={"Metadata-Flavor": "Google"},
            ),
            timeout=5,
        ) as response:
            return response.read().decode().strip()

    return get


def register(config, get):
    private_path = (
        "instance/network-interfaces/1/ip"
        if config["number"] == 5
        else "instance/network-interfaces/0/ip"
    )
    body = {
        "token": config["token"],
        "number": config["number"],
        "instance_id": get("instance/id"),
        "private_ipv4_address": get(private_path),
        "public_ipv4_address": get(
            "instance/network-interfaces/0/access-configs/0/external-ip"
        ),
    }
    request = Request(
        "https://" + config["host"] + "/api/instance_registrations",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urlopen(request, timeout=15) as response:
        if response.status != 204:
            raise RuntimeError("instance registration failed")


if __name__ == "__main__":
    config = json.loads(Path("/etc/isucon/registration.json").read_text())
    register(config, metadata())
