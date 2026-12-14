"""Exercise bench.sh outputs using a disposable loopback VLESS hop."""

import json
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Origin(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")


class V6(ThreadingHTTPServer):
    address_family = socket.AF_INET6


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def run(path, up):
    data = json.loads(path.read_text())
    # Keep the actual generated routing object. Replace all peers with a closed lab.
    proxy_port = port()
    ingress = port()
    config = dict(
        routing=data["routing"],
        dns={"hosts": {"probe.example.test": "127.0.0.1"}, "servers": ["localhost"]},
        inbounds=[
            dict(
                tag="transparent-in", protocol="socks", listen="127.0.0.1", port=ingress
            )
        ],
        outbounds=[
            dict(
                protocol="vless",
                tag="proxy",
                settings=dict(
                    vnext=[
                        dict(
                            address="127.0.0.1",
                            port=proxy_port,
                            users=[dict(id="synthetic", encryption="none")],
                        )
                    ]
                ),
            ),
            dict(
                protocol="freedom", tag="direct", settings=dict(domainStrategy="UseIP")
            ),
        ],
    )
    if up:
        config["inbounds"].append(
            dict(
                tag="exit",
                protocol="vless",
                listen="127.0.0.1",
                port=proxy_port,
                settings=dict(decryption="none", clients=[dict(id="synthetic")]),
            )
        )
        config["routing"]["rules"].insert(
            0, dict(type="field", inboundTag=["exit"], outboundTag="direct")
        )
    with tempfile.TemporaryDirectory() as tmp:
        log = Path(tmp, "access")
        config["log"] = {"access": str(log)}
        file = Path(tmp, "config.json")
        file.write_text(json.dumps(config))
        proc = subprocess.Popen(
            ["xray", "run", "-c", file],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            time.sleep(0.45)
            assert proc.poll() is None
            results = []
            for host, server in (("probe.example.test", origin), ("[::1]", v6)):
                r = subprocess.run(
                    [
                        "curl",
                        "--max-time",
                        "3",
                        "--silent",
                        "--noproxy",
                        "",
                        "--socks5-hostname",
                        f"127.0.0.1:{ingress}",
                        f"http://{host}:{server.server_port}/",
                    ],
                    capture_output=True,
                )
                results.append(r.stdout == b"ok")
            time.sleep(0.15)
            logs = log.read_text()
            hop = sum(
                "exit -> direct" in line or "exit >> direct" in line
                for line in logs.splitlines()
            )
            bypass = path.name == "config.2.json"
            print(path.name, up, results, hop)
            assert results == [up or bypass, up]
            assert hop == ((1 if bypass else 2) if up else 0)
        finally:
            proc.terminate()
            proc.wait()


if __name__ == "__main__":
    origin = ThreadingHTTPServer(("127.0.0.1", 0), Origin)
    v6 = V6(("::1", 0), Origin)
    for server in (origin, v6):
        threading.Thread(target=server.serve_forever, daemon=True).start()
    for i in range(1, 4):
        for up in (True, False):
            run(Path(sys.argv[1], f"config.{i}.json"), up)
