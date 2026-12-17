#!/usr/bin/env python3
"""Keep the GCE Router's secondary NIC (data0) on its static netplan configuration.

Runs at the Router's first boot from cloud-init user-data, and repairs existing Routers.
"""

import argparse
import copy
import ipaddress
import json
import re
import shutil
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

DEFAULT_NETPLAN_PATH = "/etc/netplan/99-isucon-data.yaml"
DEFAULT_MTU = 8896
METADATA_NIC_MAC_URL_TEMPLATE = (
    "http://metadata.google.internal/computeMetadata/v1/"
    "instance/network-interfaces/{nic_index}/mac"
)

CLOUD_INIT_CONFIG = (
    "network: {config: disabled}\n"
    "updates: {network: {when: [boot-new-instance]}}\n"
)
DATA_RECONFIGURE_PATH = "/var/lib/cloud/scripts/per-boot/isucon-router-data0"
DATA_RECONFIGURE_SCRIPT = (
    "#!/bin/sh\n"
    "if [ -e /sys/class/net/data0 ]; then networkctl reconfigure data0; fi\n"
)
DATA_LINK_SERVICE_PATH = "/etc/systemd/system/isucon-router-data-link.service"
DATA_LINK_SERVICE_UNIT = (
    "[Unit]\n"
    "Description=Reconfigure ISUCON router data0 static netplan link\n"
    "After=systemd-networkd.service cloud-final.service\n"
    "Wants=systemd-networkd.service\n"
    "\n"
    "[Service]\n"
    "Type=oneshot\n"
    "ExecStart=/bin/sh -c 'if [ -e /sys/class/net/data0 ]; then networkctl reconfigure data0; fi'\n"
    "\n"
    "[Install]\n"
    "WantedBy=cloud-init.target\n"
)

# Value returned by `ip -j` for permanent (non-expiring) static addresses.
FOREVER = 0xFFFFFFFF
MAC_RE = re.compile(r"(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}")


def validate_mac(mac):
    normalized = mac.strip().lower()
    if not MAC_RE.fullmatch(normalized):
        raise ValueError(f"invalid data interface MAC: {mac!r}")
    return normalized


def fetch_gce_nic_mac(nic_index=1, timeout=5.0):
    url = METADATA_NIC_MAC_URL_TEMPLATE.format(nic_index=nic_index)
    request = urllib.request.Request(url, headers={"Metadata-Flavor": "Google"})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        mac = response.read().decode("utf-8")
    return validate_mac(mac)


def default_gateway_for_address(address):
    interface = ipaddress.IPv4Interface(address)
    return str(interface.network.network_address + 1)


def build_data_netplan(data_mac, address, routes, gateway=None, mtu=DEFAULT_MTU):
    mac = validate_mac(data_mac)
    if not routes:
        raise ValueError("Router data0 configuration requires at least one route")
    if mtu <= 0:
        raise ValueError(f"invalid MTU: {mtu}")
    # Validate address and route CIDRs
    ipaddress.IPv4Interface(address)
    resolved_gateway = gateway or default_gateway_for_address(address)
    ipaddress.IPv4Address(resolved_gateway)
    route_entries = []
    for destination in routes:
        ipaddress.IPv4Network(destination, strict=False)
        route_entries.append({"to": destination, "via": resolved_gateway})
    return {
        "network": {
            "version": 2,
            "ethernets": {
                "data0": {
                    "match": {"macaddress": mac},
                    "set-name": "data0",
                    "dhcp4": False,
                    "mtu": mtu,
                    "addresses": [address],
                    "routes": route_entries,
                }
            },
        }
    }


def remove_conflicting_interface(document, data_mac):
    normalized_mac = validate_mac(data_mac)
    fixed = copy.deepcopy(document)
    interfaces = fixed.get("network", {}).get("ethernets")
    if not isinstance(interfaces, dict):
        raise ValueError("cloud-init netplan document missing network.ethernets")
    for name, interface in list(interfaces.items()):
        if (
            isinstance(interface, dict)
            and interface.get("match", {}).get("macaddress", "").lower()
            == normalized_mac
        ):
            del interfaces[name]
    if not interfaces:
        raise ValueError("refusing to remove all cloud-init interfaces")
    return fixed


def data_link_ready(addresses, routes, setup_state, address, destinations):
    local, prefix = address.split("/")
    static_address = any(
        info.get("local") == local
        and info.get("prefixlen") == int(prefix)
        and info.get("valid_life_time") == FOREVER
        for link in addresses
        for info in link.get("addr_info", [])
    )
    installed = {route.get("dst") for route in routes}
    return (
        setup_state == "configured"
        and static_address
        and set(destinations) <= installed
    )


def read_data_link():
    def run(*command):
        return subprocess.run(
            command, check=True, capture_output=True, text=True
        ).stdout

    addresses = json.loads(run("ip", "-j", "-4", "address", "show", "dev", "data0"))
    routes = json.loads(run("ip", "-j", "-4", "route", "show", "dev", "data0"))
    status = json.loads(run("networkctl", "--json=short", "status", "data0"))
    return addresses, routes, status.get("AdministrativeState")


def parse_args(argv=None):
    parser = argparse.ArgumentParser(
        description="Configure and repair the GCE Router data0 static netplan link."
    )
    parser.add_argument(
        "--mac",
        default="auto",
        help="MAC address of nic1 (default: auto-detect from GCE metadata server)",
    )
    parser.add_argument(
        "--address",
        help="Static IPv4 CIDR for data0 (e.g. 192.168.10.10/24)",
    )
    parser.add_argument(
        "--gateway",
        help="Gateway IPv4 for static routes (default: .1 of --address subnet)",
    )
    parser.add_argument(
        "--route",
        action="append",
        dest="routes",
        default=[],
        help="Destination subnet CIDR routed via data0 (repeatable)",
    )
    parser.add_argument(
        "--mtu",
        type=int,
        default=DEFAULT_MTU,
        help=f"MTU for data0 (default: {DEFAULT_MTU})",
    )
    parser.add_argument(
        "--netplan-path",
        default=DEFAULT_NETPLAN_PATH,
        help=f"Netplan output path (default: {DEFAULT_NETPLAN_PATH})",
    )
    return parser.parse_args(argv)


def write_atomic(path, content, mode):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_text(content)
    temporary.chmod(mode)
    temporary.replace(path)


def resolve_mac(mac_arg, existing_mac=None):
    if mac_arg and mac_arg.lower() != "auto":
        return validate_mac(mac_arg)
    if existing_mac and existing_mac.lower() != "auto":
        return validate_mac(existing_mac)
    return fetch_gce_nic_mac(nic_index=1)


def main(argv=None):
    import yaml

    args = parse_args(argv)
    custom = Path(args.netplan_path)
    generated = Path("/etc/netplan/50-cloud-init.yaml")

    if args.address or args.routes:
        if not args.address or not args.routes:
            raise ValueError("--address and at least one --route must be provided together")
        data_mac = resolve_mac(args.mac)
        own = build_data_netplan(
            data_mac=data_mac,
            address=args.address,
            routes=args.routes,
            gateway=args.gateway,
            mtu=args.mtu,
        )
        write_atomic(custom, yaml.safe_dump(own, sort_keys=False), 0o600)
    else:
        own = yaml.safe_load(custom.read_text())
        data = own["network"]["ethernets"]["data0"]
        if not data.get("routes") or not data.get("addresses"):
            raise ValueError("Router data0 configuration requires addresses and routes")
        existing_mac = data.get("match", {}).get("macaddress")
        data_mac = resolve_mac(args.mac, existing_mac=existing_mac)
        if existing_mac != data_mac:
            data.setdefault("match", {})["macaddress"] = data_mac
            write_atomic(custom, yaml.safe_dump(own, sort_keys=False), 0o600)

    data = own["network"]["ethernets"]["data0"]
    data_mac = validate_mac(data["match"]["macaddress"])

    if generated.exists():
        original = yaml.safe_load(generated.read_text())
        fixed = remove_conflicting_interface(original, data_mac)
        if fixed != original:
            backup = Path("/etc/netplan/50-cloud-init.yaml.before-router-repair")
            if not backup.exists():
                shutil.copy2(generated, backup)
            write_atomic(generated, yaml.safe_dump(fixed, sort_keys=False), 0o600)

    write_atomic(
        Path("/etc/cloud/cloud.cfg.d/99-isucon-router-network.cfg"),
        CLOUD_INIT_CONFIG,
        0o644,
    )
    write_atomic(Path(DATA_RECONFIGURE_PATH), DATA_RECONFIGURE_SCRIPT, 0o755)
    write_atomic(Path(DATA_LINK_SERVICE_PATH), DATA_LINK_SERVICE_UNIT, 0o644)
    subprocess.run(["systemctl", "daemon-reload"], check=True)
    subprocess.run(["systemctl", "enable", "isucon-router-data-link.service"], check=True)
    subprocess.run(["netplan", "generate"], check=True)
    subprocess.run(["netplan", "apply"], check=True)
    if not Path("/sys/class/net/data0").exists():
        sys.exit("data0 is not attached yet")
    # Reconfigure data0 explicitly so any DHCP lease left by cloud-init is replaced
    # by the permanent static address and routes.
    subprocess.run(["networkctl", "reconfigure", "data0"], check=True)
    destinations = [route["to"] for route in data["routes"]]
    for _ in range(30):
        if data_link_ready(*read_data_link(), data["addresses"][0], destinations):
            break
        time.sleep(1)
    else:
        raise RuntimeError("data0 did not get its static address and routes")
    print(
        "Router data0 configuration restored; cloud-init hotplug and network "
        "regeneration disabled; data0 is reconfigured after every boot"
    )


if __name__ == "__main__":
    main()
