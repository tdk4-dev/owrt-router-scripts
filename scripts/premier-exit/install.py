#!/usr/bin/env python3
"""Install one isolated Premier staging exit on a clean Ubuntu 24.04 host."""
import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import http.cookiejar
import ipaddress
import json
import os
from pathlib import Path
import platform
import re
import secrets
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.parse
import urllib.request
import uuid


PANEL_VERSION = "3.10.2"
XRAY_VERSION = "26.10.10"
BUNDLES = {
    "x86_64": ("amd64", "bfda7921984e7a72555c38d4e861c7a8b67b3686b658608937de99682f1452d0"),
    "aarch64": ("arm64", "a867c65ce52ad49f6504dd4c9c395337dc92ba57ae478da4f1b7ddb624014ed5"),
}
STATE = Path("/var/lib/premier-exit")
MARKER = STATE / "config.json"
READY = STATE / "ready"
APP = STATE / "x-ui"
BIN = APP / "bin"
UNIT = Path("/etc/systemd/system/premier-exit.service")
BOOTSTRAP = "premier-exit-bootstrap.service"
PANEL = "127.0.0.1"
INTERNAL_PORTS = {11111, 62789}
SLUG = r"[a-z][a-z0-9-]{1,31}"
HOSTNAME = r"(?=.{1,253}$)(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}"
UNIT_PROPERTIES = {
    "WorkingDirectory": str(APP),
    "UMask": "0077",
    "ProtectSystem": "strict",
    "ReadWritePaths": str(STATE),
    "ProtectHome": "yes",
    "ProtectKernelTunables": "yes",
    "ProtectKernelModules": "yes",
    "ProtectControlGroups": "yes",
    "PrivateTmp": "yes",
    "NoNewPrivileges": "yes",
    "CapabilityBoundingSet": "CAP_NET_BIND_SERVICE",
    "StandardOutput": "null",
    "StandardError": "null",
}
ENVIRONMENT = {"XUI_DB_TYPE": "sqlite", "XUI_DB_FOLDER": str(STATE / "db"), "XUI_BIN_FOLDER": str(BIN)}
UNIT_TEXT = (
    "[Unit]\nDescription=Premier isolated exit (staging)\n"
    "After=network-online.target\nWants=network-online.target\n\n"
    "[Service]\n"
    + "".join(f"{key}={value}\n" for key, value in UNIT_PROPERTIES.items())
    + "".join(f"Environment={key}={value}\n" for key, value in ENVIRONMENT.items())
    + f"ExecStart={APP / 'x-ui'}\nRestart=on-failure\nRestartSec=3\n"
    + "\n[Install]\nWantedBy=multi-user.target\n"
)


class SetupError(Exception):
    pass


def command(args, description, *, timeout=45, required=True, env=None, cwd=None):
    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=timeout,
                                env=env, cwd=cwd, check=False)
    except (OSError, subprocess.TimeoutExpired):
        raise SetupError(f"{description}: command could not finish") from None
    if required and result.returncode:
        raise SetupError(f"{description}: exit status {result.returncode}")
    return result


def systemctl(*args, required=True):
    return command(["systemctl", *args], f"systemd {args[0]}", required=required)


def write_private(path, value):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as file:
        temporary = Path(file.name)
    try:
        temporary.write_text(json.dumps(value, indent=2) + "\n")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def read_config(path):
    try:
        cfg = json.loads(path.read_text())
        keys = {"name", "public_address", "listen_address", "vpn_port", "panel_port",
                "panel_path", "panel_user", "reality_server_name",
                "client_names", "client_ttl_hours"}
        if not isinstance(cfg, dict) or cfg.keys() != keys:
            raise ValueError
        for field in ("public_address", "listen_address"):
            address = ipaddress.IPv4Address(cfg[field])
            if address.is_multicast or address.is_loopback or address.is_unspecified:
                raise ValueError
            cfg[field] = str(address)
        for field in ("name", "panel_user"):
            if not re.fullmatch(SLUG, cfg[field]):
                raise ValueError
        if cfg["panel_user"] == "admin" or not re.fullmatch(r"/[a-z0-9-]{3,40}/", cfg["panel_path"]):
            raise ValueError
        if not re.fullmatch(HOSTNAME, cfg["reality_server_name"]):
            raise ValueError
        clients = cfg["client_names"]
        if (not isinstance(clients, list) or not 1 <= len(clients) <= 8
                or not all(re.fullmatch(SLUG, name) for name in clients)
                or len(set(clients)) != len(clients)):
            raise ValueError
        ports = [cfg["vpn_port"], cfg["panel_port"]]
        if (any(type(port) is not int or not 1 <= port <= 65535 for port in ports)
                or len(set(ports)) != 2 or set(ports) & (INTERNAL_PORTS | {22})):
            raise ValueError
        ttl = cfg["client_ttl_hours"]
        if type(ttl) is not int or not 1 <= ttl <= 168:
            raise ValueError
        return cfg
    except (OSError, ValueError, TypeError, KeyError):
        raise SetupError("invalid configuration; see config.example.json") from None


def sockets():
    output = command(["ss", "-H", "-ltnp"], "inspect TCP listeners").stdout
    return [line.split(maxsplit=5)[3:] for line in output.splitlines()]


def preflight(cfg):
    release = platform.freedesktop_os_release()
    if release.get("ID") != "ubuntu" or release.get("VERSION_ID") != "24.04" or platform.machine() not in BUNDLES:
        raise SetupError("requires Ubuntu 24.04 (amd64 or arm64)")
    for binary in ("curl", "ip", "nsenter", "ss", "systemctl", "systemd-run"):
        if not shutil.which(binary):
            raise SetupError(f"missing executable: {binary}")
    interfaces = json.loads(command(["ip", "-j", "-4", "addr", "show", "up"], "inspect IPv4 interfaces").stdout)
    if not any(info["local"] == cfg["listen_address"] and info["scope"] == "global"
               for interface in interfaces for info in interface["addr_info"]):
        raise SetupError("listen_address is not assigned to an active interface")
    if not STATE.exists() and not STATE.is_symlink():
        if (UNIT.exists() or UNIT.is_symlink()
                or systemctl("show", "-p", "LoadState", "--value", UNIT.name, required=False).stdout.strip() != "not-found"
                or systemctl("show", "-p", "LoadState", "--value", BOOTSTRAP, required=False).stdout.strip() != "not-found"):
            raise SetupError("an existing service occupies the installer namespace")
        ports = INTERNAL_PORTS | {cfg["vpn_port"], cfg["panel_port"]}
        for address, *_ in sockets():
            if int(address.rsplit(":", 1)[1]) in ports:
                raise SetupError(f"required TCP listener already in use: {address}")
    else:
        require_owned(cfg)


def require_owned(cfg):
    if (STATE.is_symlink() or not STATE.is_dir()
            or STATE.stat().st_uid != 0 or STATE.stat().st_mode & 0o077
            or MARKER.is_symlink() or not MARKER.is_file() or read_config(MARKER) != cfg):
        raise SetupError("existing installer state differs from the supplied configuration")
    if UNIT.is_symlink() or (UNIT.exists() and UNIT.read_text() != UNIT_TEXT):
        raise SetupError("existing service definition differs from the installer")


def rollback(cfg):
    if not STATE.exists() and not STATE.is_symlink():
        if UNIT.exists() or UNIT.is_symlink():
            raise SetupError("service exists without installer state")
        return
    require_owned(cfg)
    if systemctl("show", "-p", "LoadState", "--value", BOOTSTRAP, required=False).stdout.strip() == "loaded":
        systemctl("stop", BOOTSTRAP)
    if UNIT.exists():
        if systemctl("show", "-p", "LoadState", "--value", UNIT.name, required=False).stdout.strip() == "not-found":
            systemctl("daemon-reload")
        systemctl("disable", "--now", UNIT.name)
        UNIT.unlink()
        systemctl("daemon-reload")
    shutil.rmtree(STATE)


def xray(*args):
    arch, _ = BUNDLES[platform.machine()]
    return command([str(BIN / f"xray-linux-{arch}"), *args], f"Xray {args[0]}",
                   env={**os.environ, "XRAY_LOCATION_ASSET": str(BIN)}, cwd=APP).stdout


def verify_versions():
    if command([str(APP / "x-ui"), "-v"], "3x-ui version").stdout.strip() != PANEL_VERSION:
        raise SetupError("3x-ui version does not match the pin")
    if xray("version").split()[1] != XRAY_VERSION:
        raise SetupError("Xray version does not match the pin")


def download_bundle(archive, local_bundle):
    arch, digest = BUNDLES[platform.machine()]
    if local_bundle:
        shutil.copyfile(local_bundle, archive)
    else:
        asset = f"x-ui-linux-{arch}.tar.gz"
        url = f"https://github.com/MHSanaei/3x-ui/releases/download/v{PANEL_VERSION}/{asset}"
        command(["curl", "--proto", "=https", "--proto-redir", "=https", "--fail", "--silent",
                 "--location", "--retry", "2", "--max-time", "180", "-o", str(archive), url],
                "download pinned 3x-ui bundle", timeout=200)
    with archive.open("rb") as file:
        if hashlib.file_digest(file, "sha256").hexdigest() != digest:
            raise SetupError("3x-ui bundle SHA-256 mismatch")
    with tarfile.open(archive) as bundle:
        bundle.extractall(STATE, filter="data")
    archive.unlink()
    verify_versions()


class PanelSession:
    def __init__(self, cfg):
        self.base = f"http://{PANEL}:{cfg['panel_port']}{cfg['panel_path']}"
        self.opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({}),
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
        )
        self.token = ""

    def request(self, route, data=None, *, form=False):
        headers = {"X-Requested-With": "XMLHttpRequest", "Accept": "application/json",
                   "X-CSRF-Token": self.token, "Origin": self.base.rstrip("/").rsplit("/", 1)[0]}
        body = None
        if data is not None:
            if form:
                body = urllib.parse.urlencode(data).encode()
                headers["Content-Type"] = "application/x-www-form-urlencoded"
            else:
                body = json.dumps(data).encode()
                headers["Content-Type"] = "application/json"
        try:
            with self.opener.open(urllib.request.Request(self.base + route, body, headers), timeout=6) as reply:
                result = json.load(reply)
        except (ValueError, OSError):
            raise SetupError(f"panel request failed: {route}") from None
        if not isinstance(result, dict) or result.get("success") is not True:
            raise SetupError(f"panel rejected request: {route}")
        return result.get("obj")

    def login(self, username, password):
        self.token = self.request("csrf-token")
        self.request("login", {"username": username, "password": password})
        self.token = self.request("csrf-token")


def await_ready(check, description, seconds=35):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        try:
            if check():
                return
        except SetupError:
            pass
        time.sleep(0.5)
    raise SetupError(description)


def bootstrap(cfg):
    if MARKER.is_symlink() or os.readlink("/proc/self/ns/net") == os.readlink("/proc/1/ns/net"):
        raise SetupError("bootstrap requires a private network namespace")
    require_owned(cfg)
    panel = PanelSession(cfg)
    await_ready(lambda: panel.request("csrf-token"), "bootstrap panel did not answer")
    panel.login("admin", "admin")
    password = secrets.token_urlsafe(32)
    panel.request("panel/api/setting/updateUser", {
        "oldUsername": "admin", "oldPassword": "admin",
        "newUsername": cfg["panel_user"], "newPassword": password,
    })
    panel = PanelSession(cfg)
    panel.login(cfg["panel_user"], password)
    settings = panel.request("panel/api/setting/all", {})
    settings.update(webListen=PANEL, subEnable=False, subJsonEnable=False, subClashEnable=False)
    panel.request("panel/api/setting/update", settings)
    saved = panel.request("panel/api/setting/all", {})
    if saved["webListen"] != PANEL or any(saved[k] for k in ("subEnable", "subJsonEnable", "subClashEnable")):
        raise SetupError("private panel or subscription settings did not persist")
    write_private(STATE / "panel-login.json", {"username": cfg["panel_user"], "password": password})

    template = panel.request("panel/api/xray/getDefaultJsonConfig")
    if isinstance(template, str):
        template = json.loads(template)
    template["routing"]["domainStrategy"] = "IPOnDemand"
    template["outbounds"][0]["streamSettings"] = {"sockopt": {"domainStrategy": "UseIPv4"}}
    panel.request("panel/api/xray/update", {"xraySetting": json.dumps(template)}, form=True)

    keys = {}
    for line in xray("x25519").splitlines():
        label, separator, value = line.partition(":")
        if separator:
            keys[label.strip().lower()] = value.strip()
    private = keys.get("privatekey")
    public = keys.get("password") or keys.get("publickey") or keys.get("password (publickey)")
    if not private or not public:
        raise SetupError("unexpected Xray x25519 output")
    short_id = secrets.token_hex(8)
    expires = int((time.time() + cfg["client_ttl_hours"] * 3600) * 1000)
    clients = [{"id": str(uuid.uuid4()), "email": name, "enable": True,
                "flow": "xtls-rprx-vision", "expiryTime": expires} for name in cfg["client_names"]]
    server_name = cfg["reality_server_name"]
    panel.request("panel/api/inbounds/add", {
        "enable": True, "remark": cfg["name"] + "-staging",
        "tag": cfg["name"] + "-staging", "excludeFromSub": True,
        "listen": cfg["listen_address"], "port": cfg["vpn_port"], "protocol": "vless",
        "settings": json.dumps({"clients": clients, "decryption": "none"}),
        "streamSettings": json.dumps({
            "network": "tcp", "security": "reality", "realitySettings": {
                "target": f"{server_name}:443", "serverNames": [server_name], "xver": 0,
                "privateKey": private, "shortIds": [short_id],
            },
        }),
        "sniffing": json.dumps({"enabled": True, "destOverride": ["http", "tls", "quic"], "routeOnly": True}),
    })

    panel.request("panel/api/server/restartXrayService", {})

    (STATE / "clients").mkdir(mode=0o700)
    for client in clients:
        write_private(STATE / "clients" / (client["email"] + ".json"), {
            "log": {"loglevel": "warning"},
            "inbounds": [{"listen": PANEL, "port": 10880, "protocol": "socks", "settings": {"udp": False}}],
            "outbounds": [{
                "protocol": "vless",
                "settings": {"vnext": [{"address": cfg["public_address"], "port": cfg["vpn_port"],
                                        "users": [{"id": client["id"], "flow": client["flow"],
                                                   "encryption": "none"}]}]},
                "streamSettings": {"network": "tcp", "security": "reality", "realitySettings": {
                    "serverName": server_name, "fingerprint": "chrome", "publicKey": public, "shortId": short_id,
                }},
            }],
        })
    await_ready(lambda: verify_runtime(cfg, private_bootstrap=True), "bootstrap data plane did not become ready")


def verify_runtime(cfg, *, private_bootstrap=False):
    panel_addr = f"{PANEL}:{cfg['panel_port']}"
    vpn_addr = f"{cfg['listen_address']}:{cfg['vpn_port']}"
    listeners = {address: fields[-1] if len(fields) == 2 else "" for address, *fields in sockets()}
    if '"x-ui"' not in listeners.get(panel_addr, "") or '"xray-' not in listeners.get(vpn_addr, ""):
        return False
    for address, process in listeners.items():
        host = address.rsplit(":", 1)[0].strip("[]")
        # The default subscription listener is closed when the private bootstrap exits.
        if private_bootstrap and address == "*:2096" and '"x-ui"' in process:
            continue
        if ('"x-ui"' in process or '"xray-' in process) and host not in (PANEL, "::1") and address != vpn_addr:
            raise SetupError("unexpected public listener from the staging stack")
    with (BIN / "config.json").open() as file:
        generated = json.load(file)
    vpn = [row for row in generated["inbounds"] if row["protocol"] == "vless"]
    if (len(vpn) != 1 or vpn[0]["listen"] != cfg["listen_address"] or vpn[0]["port"] != cfg["vpn_port"]
            or vpn[0]["streamSettings"]["security"] != "reality" or vpn[0]["tag"] != cfg["name"] + "-staging"):
        raise SetupError("generated inbound does not match the staging configuration")
    xray("run", "-test", "-config", str(BIN / "config.json"))
    return True


def install(cfg, local_bundle):
    if READY.is_file():
        verify_versions()
        if not verify_runtime(cfg) or systemctl("is-active", UNIT.name, required=False).returncode:
            raise SetupError("installed service is unhealthy; inspect or roll back")
        print("Already installed; versions and listeners verified")
        return
    if STATE.exists():
        rollback(cfg)
        preflight(cfg)
    STATE.mkdir(mode=0o700)
    write_private(MARKER, cfg)
    try:
        (STATE / "db").mkdir(mode=0o700)
        download_bundle(STATE / "bundle.tgz", local_bundle)
        env = {key: val for key, val in os.environ.items() if not key.startswith("XUI_")}
        env.update(ENVIRONMENT)
        command([str(APP / "x-ui"), "setting", "-listenIP", PANEL, "-port", str(cfg["panel_port"]),
                 "-webBasePath", cfg["panel_path"]], "initialize panel settings", env=env, cwd=APP)
        properties = [f"--property={key}={value}" for key, value in UNIT_PROPERTIES.items()]
        environment = [f"--setenv={key}={value}" for key, value in ENVIRONMENT.items()]
        command(["systemd-run", "--quiet", "--unit", BOOTSTRAP, "--property=PrivateNetwork=yes",
                 *properties, *environment, str(APP / "x-ui")], "start private bootstrap panel")
        pid = systemctl("show", "-p", "MainPID", "--value", BOOTSTRAP).stdout.strip()
        if not pid.isdecimal() or int(pid) <= 1:
            raise SetupError("cannot identify the private bootstrap process")
        namespace = ["nsenter", "--target", pid, "--net", "--"]
        command([*namespace, "ip", "addr", "add", cfg["listen_address"] + "/32", "dev", "lo"],
                "assign staging address inside bootstrap namespace")
        # The private bootstrap prints only fixed diagnostics, never upstream response bodies.
        result = command([*namespace, sys.executable, str(Path(__file__).resolve()), "_bootstrap", str(MARKER)],
                         "configure private bootstrap panel", timeout=100, required=False)
        if result.returncode:
            raise SetupError(result.stderr.strip() or "private bootstrap failed")
        systemctl("stop", BOOTSTRAP)
        with UNIT.open("x") as file:
            file.write(UNIT_TEXT)
            os.fchmod(file.fileno(), 0o644)
        systemctl("daemon-reload")
        systemctl("enable", "--now", UNIT.name)
        await_ready(lambda: verify_runtime(cfg), "staging service did not become ready")
        READY.touch()
    except (Exception, KeyboardInterrupt):
        rollback(cfg)
        raise
    print(f"Installed {cfg['name']} with 3x-ui {PANEL_VERSION} and Xray {XRAY_VERSION}")


@contextmanager
def lock():
    fd = os.open(STATE.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SetupError("another installer operation is in progress") from None
        yield
    finally:
        os.close(fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "install", "rollback", "_bootstrap"))
    parser.add_argument("config", type=Path)
    parser.add_argument("--bundle", type=Path, help="use a local copy of the pinned release asset")
    args = parser.parse_args()
    if args.bundle and args.action != "install":
        parser.error("--bundle is valid only for install")
    if os.geteuid() != 0:
        raise SetupError("run as root")
    os.umask(0o077)
    cfg = read_config(args.config)
    if args.action == "_bootstrap":
        bootstrap(cfg)
        return
    with lock():
        if args.action == "rollback":
            rollback(cfg)
            print("Staging rollback verified")
            return
        preflight(cfg)
        if args.action == "install":
            install(cfg, args.bundle)
        elif not STATE.exists():
            print("Preflight passed; host is ready for install")
        elif READY.is_file() and verify_runtime(cfg):
            verify_versions()
            print("Preflight passed; installed staging service is healthy")
        else:
            raise SetupError("staging state is incomplete or unhealthy")


def terminate(_signum, _frame):
    raise KeyboardInterrupt


if __name__ == "__main__":
    try:
        signal.signal(signal.SIGTERM, terminate)
        main()
    except SetupError as error:
        sys.exit(str(error))
    except KeyboardInterrupt:
        sys.exit("installer interrupted")
    except (OSError, ValueError, KeyError, IndexError, tarfile.TarError):
        sys.exit("installer failed while reading or writing staging state")
