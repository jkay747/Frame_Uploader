"""Finding Frame TVs on the home network, and waking them."""

import concurrent.futures
import html
import ipaddress
import json
import re
import socket
import subprocess
import time
import urllib.request

# A TV is on the local network, so never through a proxy.
_direct = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def tv_info(host, timeout=4):
    """What the TV at `host` says about itself, or None if no Samsung TV answers there."""
    try:
        with _direct.open(f"http://{host}:8001/api/v2/", timeout=timeout) as reply:
            info = json.loads(reply.read(1_000_000))
        device = info.get("device") or {}
        return {
            "host": host,
            "name": html.unescape(device.get("name") or info.get("name") or "Samsung TV"),
            "device_id": device.get("id") or info.get("id"),
            "mac": device.get("wifiMac"),
            "is_frame": str(device.get("FrameTVSupport")).lower() == "true",
        }
    except Exception:  # Anything on the network can answer on this port, with anything.
        return None


def _mac(value):
    digits = re.sub(r"[^0-9a-f]", "", (value or "").lower())
    return digits if len(digits) == 12 and digits != "0" * 12 else None


def same_tv(a, b):
    ids = (a.get("device_id") or "").lower(), (b.get("device_id") or "").lower()
    if ids[0] and ids[0] == ids[1]:
        return True
    return _mac(a.get("mac")) is not None and _mac(a.get("mac")) == _mac(b.get("mac"))


def networks():
    """The Pi's own private IPv4 networks: Wi-Fi and wired, not Docker's or a VPN's."""
    try:
        reply = subprocess.run(["ip", "-j", "-4", "addr"], capture_output=True, timeout=10, check=True).stdout
        found = []
        for link in json.loads(reply):
            if not link.get("ifname", "").startswith(("wl", "en", "eth", "usb")):
                continue
            for address in link.get("addr_info", []):
                interface = ipaddress.ip_interface(f"{address['local']}/{address['prefixlen']}")
                if interface.ip.is_private:
                    found.append(interface)
        return found
    except (OSError, subprocess.SubprocessError, ValueError, KeyError):
        return []


def _sweep_addresses(interfaces, last_host):
    """Each network up to a /22 (which covers mesh routers), nearest addresses first."""
    addresses, own = {}, {i.ip for i in interfaces}
    if last_host:
        addresses[last_host] = None
    for interface in interfaces:
        near = ipaddress.ip_network(f"{interface.ip}/{max(interface.network.prefixlen, 24)}", strict=False)
        wide = ipaddress.ip_network(f"{interface.ip}/{max(interface.network.prefixlen, 22)}", strict=False)
        for network in (near, wide):
            for ip in network.hosts():
                if ip not in own:
                    addresses[str(ip)] = None
    return list(addresses)


def _announced(interfaces, seconds=3):
    """Addresses that answer an SSDP search. These may be slow to answer the sweep."""
    message = ("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\n"
               "MX: 2\r\nST: ssdp:all\r\n\r\n").encode()
    heard = set()
    for interface in interfaces:
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
                sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(str(interface.ip)))
                sock.sendto(message, ("239.255.255.250", 1900))
                end = time.monotonic() + seconds
                while (left := end - time.monotonic()) > 0:
                    sock.settimeout(left)
                    heard.add(sock.recvfrom(4096)[1][0])
        except OSError:
            continue
    return heard


def _probe(host, timeout):
    try:
        socket.create_connection((host, 8001), timeout=timeout).close()
    except OSError:
        return None
    info = tv_info(host, timeout=6)
    return info if info and info["is_frame"] else None


def find_frames(wanted=None, last_host=None):
    """Frame TVs on the network. Stops early once the `wanted` one turns up."""
    interfaces = networks()
    found = {}
    # Announced ones first, with more patience. 64 at a time suits a Pi Zero's memory and radio.
    for hosts, timeout in ((_announced(interfaces), 4), (_sweep_addresses(interfaces, last_host), 1.5)):
        with concurrent.futures.ThreadPoolExecutor(64) as pool:
            jobs = [pool.submit(_probe, host, timeout) for host in hosts if host not in found]
            for job in concurrent.futures.as_completed(jobs):
                info = job.result()
                if info and not any(same_tv(info, other) for other in found.values()):
                    found[info["host"]] = info
                    if wanted and same_tv(wanted, info):
                        pool.shutdown(wait=False, cancel_futures=True)
                        return [info]
    return sorted(found.values(), key=lambda info: ipaddress.ip_address(info["host"]))


def wake(mac, last_host=None):
    """Wake-on-LAN. A Samsung TV only listens with "Power On with Mobile" turned on."""
    digits = _mac(mac)
    if not digits:
        return
    packet = b"\xff" * 6 + bytes.fromhex(digits) * 16
    targets = [str(i.network.broadcast_address) for i in networks()] + ["255.255.255.255"] + ([last_host] if last_host else [])
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        for _ in range(3):
            for target in targets:
                for port in (9, 7):
                    try:
                        sock.sendto(packet, (target, port))
                    except OSError:
                        pass
