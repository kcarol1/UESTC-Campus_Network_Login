#!/usr/bin/env python3
"""Command-line client for the captured UESTC SRun portal.

Verified portal parameters from the supplied HAR:
  server=http://10.253.0.235, ac_id=3, n=200, type=1, double_stack=0

The password is read with a hidden prompt by default. For unattended use it
may be supplied through the SRUN_PASSWORD environment variable.
"""

from __future__ import annotations

import argparse
import base64
import getpass
import hashlib
import hmac
import http.client
import ipaddress
import json
import os
import random
import socket
import ssl
import struct
import sys
import time
from pathlib import Path
from typing import Any, Iterable
from urllib.parse import urlencode, urlsplit


if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8")


DEFAULT_SERVER = "http://10.253.0.235"
DEFAULT_AC_ID = "3"
N = "200"
TYPE = "1"
DOUBLE_STACK = "0"
ENC_VER = "srun_bx1"
STD_B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
SRUN_B64 = "LVoJPiCN2R8G90yg+hmFHuacZ1OWMnrsSTXkYpUq/3dlbfKwv6xztjI7DeBE45QA"
MASK32 = 0xFFFFFFFF
DELTA = 0x9E3779B9


class SRunError(RuntimeError):
    pass


def load_local_env() -> None:
    """Load supported credentials and network overrides from a sibling .env."""
    env_path = Path(__file__).resolve().with_name(".env")
    try:
        lines = env_path.read_text(encoding="utf-8-sig").splitlines()
    except FileNotFoundError:
        return
    except OSError as exc:
        raise SRunError(f"无法读取配置文件 {env_path}：{exc}") from exc

    allowed = {"SRUN_USERNAME", "SRUN_PASSWORD", "SRUN_IP", "SRUN_BIND_IP"}
    for raw_line in lines:
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        if key not in allowed:
            continue
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in {'"', "'"}:
            value = value[1:-1]
        os.environ.setdefault(key, value)


def _utf16_units(value: str) -> list[int]:
    raw = value.encode("utf-16le", errors="surrogatepass")
    if not raw:
        return []
    return list(struct.unpack("<" + "H" * (len(raw) // 2), raw))


def _pack_words(value: str, append_length: bool) -> list[int]:
    """Match JavaScript charCodeAt packing used by Portal.js."""
    units = _utf16_units(value)
    words: list[int] = []
    for offset in range(0, len(units), 4):
        word = 0
        for index, unit in enumerate(units[offset : offset + 4]):
            word |= unit << (index * 8)
        words.append(word & MASK32)
    if append_length:
        words.append(len(units))
    return words


def xencode(value: str, key: str) -> bytes:
    """SRun's XXTEA-like encoder, byte-compatible with captured Portal.js."""
    if not value:
        return b""

    words = _pack_words(value, True)
    key_words = _pack_words(key, False)
    while len(key_words) < 4:
        key_words.append(0)

    last = len(words) - 1
    z = words[last]
    total = 0
    rounds = 6 + 52 // (last + 1)

    for _ in range(rounds):
        total = (total + DELTA) & MASK32
        e = (total >> 2) & 3
        for position in range(last + 1):
            y = words[0] if position == last else words[position + 1]
            mixed = (z >> 5) ^ ((y << 2) & MASK32)
            mixed = (
                mixed
                + ((y >> 3) ^ ((z << 4) & MASK32) ^ (total ^ y))
            ) & MASK32
            mixed = (mixed + (key_words[(position & 3) ^ e] ^ z)) & MASK32
            words[position] = (words[position] + mixed) & MASK32
            z = words[position]

    return b"".join(struct.pack("<I", word) for word in words)


def srun_base64(data: bytes) -> str:
    encoded = base64.b64encode(data).decode("ascii")
    return encoded.translate(str.maketrans(STD_B64, SRUN_B64))


def _info_json(username: str, password: str, ip: str, ac_id: str) -> str:
    # Key order matches the portal's JavaScript object insertion order.
    info = {
        "username": username,
        "password": password,
        "ip": ip,
        "acid": int(ac_id),
        "enc_ver": ENC_VER,
    }
    return json.dumps(info, ensure_ascii=False, separators=(",", ":"))


def make_login_params(
    username: str, password: str, ip: str, ac_id: str, token: str
) -> list[tuple[str, str]]:
    # Portal.js calls md5(password, token), which is HMAC-MD5 with token as key.
    hmd5 = hmac.new(
        token.encode("utf-8"), password.encode("utf-8"), hashlib.md5
    ).hexdigest()
    info = "{SRBX1}" + srun_base64(
        xencode(_info_json(username, password, ip, ac_id), token)
    )
    checksum_source = "".join(
        (
            token,
            username,
            token,
            hmd5,
            token,
            ac_id,
            token,
            ip,
            token,
            N,
            token,
            TYPE,
            token,
            info,
        )
    )
    chksum = hashlib.sha1(checksum_source.encode("utf-8")).hexdigest()

    return [
        ("action", "login"),
        ("username", username),
        ("password", "{MD5}" + hmd5),
        ("os", "Windows 10"),
        ("name", "Windows"),
        ("nas_ip", ""),
        ("double_stack", DOUBLE_STACK),
        ("chksum", chksum),
        ("info", info),
        ("ac_id", ac_id),
        ("ip", ip),
        ("n", N),
        ("type", TYPE),
        ("captchaVal", ""),
        ("ap_id", ""),
        ("ap_ip", ""),
        ("mac", ""),
    ]


def _candidate_local_ips(server_host: str) -> list[str]:
    found: set[str] = set()
    route_ip = None
    try:
        for item in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            found.add(item[4][0])
    except OSError:
        pass

    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect((server_host, 80))
            route_ip = probe.getsockname()[0]
            found.add(route_ip)
    except OSError:
        pass

    candidates: list[str] = []
    for value in found:
        try:
            addr = ipaddress.ip_address(value)
        except ValueError:
            continue
        # Exclude loopback/link-local and common local tunnel ranges.
        if addr.is_loopback or addr.is_link_local or addr.is_unspecified:
            continue
        if addr in ipaddress.ip_network("198.18.0.0/15"):
            continue
        if addr in ipaddress.ip_network("100.64.0.0/10"):
            continue
        candidates.append(value)

    try:
        server_addr = ipaddress.ip_address(server_host)
    except ValueError:
        server_addr = None

    def score(value: str) -> tuple[int, int, int]:
        addr = ipaddress.ip_address(value)
        same_ten = int(
            server_addr is not None
            and str(server_addr).startswith("10.")
            and value.startswith("10.")
        )
        common = 0
        if server_addr is not None:
            xor = int(addr) ^ int(server_addr)
            common = 32 if xor == 0 else 32 - xor.bit_length()
        return (int(value == route_ip), same_ten, common)

    return sorted(candidates, key=score, reverse=True)


class PortalClient:
    def __init__(self, server: str, bind_ip: str, timeout: float) -> None:
        parsed = urlsplit(server if "://" in server else "http://" + server)
        if parsed.scheme not in {"http", "https"} or not parsed.hostname:
            raise SRunError(f"无效的门户地址：{server}")
        self.scheme = parsed.scheme
        self.host = parsed.hostname
        self.port = parsed.port or (443 if parsed.scheme == "https" else 80)
        self.base_path = parsed.path.rstrip("/")
        self.bind_ip = bind_ip
        self.timeout = timeout
        self.origin = f"{self.scheme}://{self.host}"
        if parsed.port:
            self.origin += f":{parsed.port}"

    def _connection(self) -> http.client.HTTPConnection:
        source = (self.bind_ip, 0) if self.bind_ip else None
        if self.scheme == "https":
            return http.client.HTTPSConnection(
                self.host,
                self.port,
                timeout=self.timeout,
                source_address=source,
                context=ssl.create_default_context(),
            )
        return http.client.HTTPConnection(
            self.host,
            self.port,
            timeout=self.timeout,
            source_address=source,
        )

    def get_jsonp(
        self, endpoint: str, params: Iterable[tuple[str, str]]
    ) -> dict[str, Any]:
        timestamp = str(int(time.time() * 1000))
        callback = f"jQuery1124{random.randrange(10**16, 10**17)}_{timestamp}"
        query = [("callback", callback), *list(params), ("_", timestamp)]
        path = self.base_path + endpoint + "?" + urlencode(query)
        headers = {
            "Accept": "text/javascript, application/javascript, application/json, */*; q=0.01",
            "Referer": f"{self.origin}/srun_portal_pc?ac_id={DEFAULT_AC_ID}",
            "User-Agent": "Mozilla/5.0 SRun-CLI/1.0",
        }

        conn = self._connection()
        try:
            conn.request("GET", path, headers=headers)
            response = conn.getresponse()
            body = response.read().decode("utf-8", errors="replace")
        except OSError as exc:
            bind_note = f"（绑定 IP {self.bind_ip}）" if self.bind_ip else ""
            raise SRunError(f"连接校园网门户失败{bind_note}：{exc}") from exc
        finally:
            conn.close()

        if response.status != 200:
            raise SRunError(f"门户返回 HTTP {response.status}")
        return parse_jsonp(body)


def parse_jsonp(body: str) -> dict[str, Any]:
    value = body.strip().rstrip(";")
    if value.startswith("{"):
        payload = value
    else:
        left = value.find("(")
        right = value.rfind(")")
        if left < 0 or right <= left:
            raise SRunError("门户返回内容不是有效的 JSONP")
        payload = value[left + 1 : right]
    try:
        parsed = json.loads(payload)
    except json.JSONDecodeError as exc:
        raise SRunError("无法解析门户响应") from exc
    if not isinstance(parsed, dict):
        raise SRunError("门户响应格式异常")
    return parsed


def response_message(data: dict[str, Any]) -> str:
    for key in ("error_msg", "suc_msg", "res", "error", "ecode"):
        value = data.get(key)
        if value not in (None, "", 0):
            return str(value)
    return "未知响应"


def get_challenge(client: PortalClient, username: str, ip: str) -> str:
    data = client.get_jsonp(
        "/cgi-bin/get_challenge", [("username", username), ("ip", ip)]
    )
    token = data.get("challenge")
    if not token:
        raise SRunError("获取 challenge 失败：" + response_message(data))
    return str(token)


def validate_ipv4(value: str) -> str:
    try:
        addr = ipaddress.IPv4Address(value)
        if addr.is_unspecified or addr.is_loopback or addr.is_multicast or addr.is_reserved or addr.is_link_local:
            raise ValueError(value)
        return str(addr)
    except ValueError as exc:
        raise SRunError(f"无效的 IPv4 地址：{value}") from exc


def discover_campus_ip(client: PortalClient) -> str:
    # Do not send the LAN address: behind NAT only the portal knows the WAN IP.
    for endpoint, params in (
        ("/cgi-bin/rad_user_info", []),
        ("/cgi-bin/get_challenge", [("username", ""), ("ip", "")]),
    ):
        data = client.get_jsonp(endpoint, params)
        for key in ("client_ip", "online_ip"):
            if data.get(key):
                try:
                    return validate_ipv4(str(data[key]))
                except SRunError:
                    continue
    raise SRunError("门户未返回有效的认证 IPv4；请用 --ip 或 SRUN_IP 指定路由器 WAN 口的校园网地址（直连时为电脑校园网地址）")


def do_status(client: PortalClient, ip: str) -> int:
    data = client.get_jsonp("/cgi-bin/rad_user_info", [("ip", ip)])
    if data.get("error") == "ok":
        print(f"已在线（IP：{ip}）")
        return 0
    print(f"未在线（IP：{ip}，状态：{response_message(data)}）")
    return 1


def do_login(
    client: PortalClient, username: str, password: str, ip: str, ac_id: str
) -> int:
    token = get_challenge(client, username, ip)
    data = client.get_jsonp(
        "/cgi-bin/srun_portal",
        make_login_params(username, password, ip, ac_id, token),
    )
    success = data.get("error") == "ok" or data.get("suc_msg") in {
        "login_ok",
        "ip_already_online_error",
    }
    if success:
        print(f"登录成功（IP：{ip}）")
        return 0
    print("登录失败：" + response_message(data), file=sys.stderr)
    return 1


def do_logout(client: PortalClient, username: str, ip: str, ac_id: str) -> int:
    data = client.get_jsonp(
        "/cgi-bin/srun_portal",
        [
            ("action", "logout"),
            ("username", username),
            ("ip", ip),
            ("ac_id", ac_id),
        ],
    )
    if data.get("error") == "ok" or data.get("res") == "ok":
        print(f"已注销（IP：{ip}）")
        return 0
    print("注销失败：" + response_message(data), file=sys.stderr)
    return 1


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="电子科技大学深澜校园网命令行客户端（根据本次 HAR 定制）"
    )
    parser.add_argument("action", choices=("login", "status", "logout"))
    parser.add_argument(
        "--username",
        "-u",
        help="完整账号；电信产品需包含 @dx 后缀（默认读取同目录 .env）",
    )
    parser.add_argument("--server", default=DEFAULT_SERVER, help="校园网门户地址")
    parser.add_argument("--ac-id", default=DEFAULT_AC_ID, help="接入控制器 ID")
    parser.add_argument(
        "--ip",
        default=os.environ.get("SRUN_IP"),
        help="校园网认证 IPv4（路由器 WAN 地址）；默认由门户检测",
    )
    parser.add_argument("--bind-ip", default=os.environ.get("SRUN_BIND_IP"),
                        help="可选：绑定电脑本地 IPv4；默认自动选择本地出口")
    parser.add_argument("--timeout", type=float, default=8.0, help="请求超时秒数")
    return parser


def main() -> int:
    load_local_env()
    args = build_parser().parse_args()
    bind_ip = validate_ipv4(args.bind_ip) if args.bind_ip else ""
    client = PortalClient(args.server, bind_ip, args.timeout)
    if not bind_ip:
        candidates = _candidate_local_ips(client.host)
        bind_ip = candidates[0] if candidates else ""
        client.bind_ip = bind_ip
    ip = validate_ipv4(args.ip) if args.ip else discover_campus_ip(client)
    print(f"校园网认证 IP：{ip}（本地出口：{bind_ip or '系统路由'}）")

    if args.action == "status":
        return do_status(client, ip)

    username = args.username or os.environ.get("SRUN_USERNAME")
    if not username:
        raise SRunError("login/logout 需要 --username；本次电信账号应使用完整的 学号@dx")

    if args.action == "logout":
        return do_logout(client, username, ip, args.ac_id)

    password = os.environ.get("SRUN_PASSWORD")
    if not password:
        password = getpass.getpass("校园网密码（输入时不显示）：")
    if not password:
        raise SRunError("密码不能为空")
    return do_login(client, username, password, ip, args.ac_id)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        print("\n已取消", file=sys.stderr)
        raise SystemExit(130)
    except SRunError as exc:
        print(f"错误：{exc}", file=sys.stderr)
        raise SystemExit(2)
