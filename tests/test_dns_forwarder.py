#!/usr/bin/env python3
"""Exercise the guest DNS stub against fake HTTP and SOCKS proxies."""

import os
import socket
import struct
import subprocess
import threading
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FORWARDER = os.path.join(ROOT, "share", "anchorbox", "guest", "dns-forwarder.py")


def recvall(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise IOError("short read")
        buf += chunk
    return buf


def qname(name):
    out = b""
    for label in name.split("."):
        out += bytes([len(label)]) + label.encode("ascii")
    return out + b"\x00"


def query(name="example.com", tid=b"\x12\x34"):
    return tid + b"\x01\x00" + b"\x00\x01\x00\x00\x00\x00\x00\x00" + qname(name) + b"\x00\x01\x00\x01"


def answer(req, addr="203.0.113.10"):
    # Echo the question and append one A record.
    parts = addr.split(".")
    rdata = bytes(int(p) for p in parts)
    header = req[:2] + b"\x81\x80" + req[4:6] + b"\x00\x01" + b"\x00\x00\x00\x00"
    question = req[12:]
    rr = qname("example.com") + b"\x00\x01\x00\x01" + b"\x00\x00\x00\x3c" + b"\x00\x04" + rdata
    return header + question + rr


class ForwarderTest(unittest.TestCase):
    def start_forwarder(self, proxy_port, scheme):
        listen = self.free_port()
        env = os.environ.copy()
        env.update(
            {
                "PROXY_HOST": "127.0.0.1",
                "PROXY_PORT": str(proxy_port),
                "PROXY_SCHEME": scheme,
                "DNS_SERVER": "203.0.113.53",
                "LISTEN_HOST": "127.0.0.1",
                "LISTEN_PORT": str(listen),
                "DNS_TIMEOUT": "1",
            }
        )
        proc = subprocess.Popen(
            ["python3", FORWARDER],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        self.wait_port(listen, proc)
        return proc, listen

    def free_port(self):
        sock = socket.socket()
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
        sock.close()
        return port

    def wait_port(self, port, proc):
        for _ in range(50):
            if proc.poll() is not None:
                err = proc.stderr.read().decode("utf-8", "replace")
                self.fail("forwarder exited: %s" % err)
            try:
                sock = socket.create_connection(("127.0.0.1", port), 0.1)
                sock.close()
                return
            except OSError:
                time.sleep(0.05)
        self.fail("forwarder did not listen")

    def ask(self, port, payload):
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.settimeout(2)
        sock.sendto(payload, ("127.0.0.1", port))
        data, _ = sock.recvfrom(4096)
        sock.close()
        return data

    def test_http_connect(self):
        seen = {}

        def serve(port):
            srv = socket.socket()
            srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            srv.bind(("127.0.0.1", port))
            srv.listen(1)
            conn, _ = srv.accept()
            data = b""
            while b"\r\n\r\n" not in data:
                data += conn.recv(4096)
            seen["request"] = data
            conn.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            n = struct.unpack("!H", recvall(conn, 2))[0]
            req = recvall(conn, n)
            seen["dns"] = req
            body = answer(req)
            conn.sendall(struct.pack("!H", len(body)) + body)
            conn.close()
            srv.close()

        port = self.free_port()
        thread = threading.Thread(target=serve, args=(port,))
        thread.start()
        time.sleep(0.05)
        proc, listen = self.start_forwarder(port, "http")
        try:
            resp = self.ask(listen, query())
        finally:
            proc.kill()
            proc.communicate(timeout=3)
            thread.join(timeout=3)
        self.assertIn(b"CONNECT 203.0.113.53:53 ", seen["request"])
        self.assertEqual(resp[:2], b"\x12\x34")
        self.assertIn(socket.inet_aton("203.0.113.10"), resp)
        self.assertEqual(resp[3] & 0x0F, 0)

    def test_socks5(self):
        seen = {}

        def serve(port):
            srv = socket.socket()
            srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            srv.bind(("127.0.0.1", port))
            srv.listen(1)
            conn, _ = srv.accept()
            hello = recvall(conn, 3)
            seen["hello"] = hello
            conn.sendall(b"\x05\x00")
            req = recvall(conn, 10)
            seen["socks"] = req
            conn.sendall(b"\x05\x00\x00\x01" + socket.inet_aton("203.0.113.53") + struct.pack("!H", 53))
            n = struct.unpack("!H", recvall(conn, 2))[0]
            dns = recvall(conn, n)
            body = answer(dns)
            conn.sendall(struct.pack("!H", len(body)) + body)
            conn.close()
            srv.close()

        port = self.free_port()
        thread = threading.Thread(target=serve, args=(port,))
        thread.start()
        time.sleep(0.05)
        proc, listen = self.start_forwarder(port, "socks5")
        try:
            resp = self.ask(listen, query())
        finally:
            proc.kill()
            proc.communicate(timeout=3)
            thread.join(timeout=3)
        self.assertEqual(seen["hello"], b"\x05\x01\x00")
        self.assertEqual(seen["socks"][0:4], b"\x05\x01\x00\x01")
        self.assertEqual(seen["socks"][4:8], socket.inet_aton("203.0.113.53"))
        self.assertIn(socket.inet_aton("203.0.113.10"), resp)

    def test_proxy_down_is_servfail(self):
        closed = self.free_port()
        proc, listen = self.start_forwarder(closed, "http")
        try:
            resp = self.ask(listen, query())
        finally:
            proc.kill()
            proc.communicate(timeout=3)
        self.assertEqual(resp[:2], b"\x12\x34")
        self.assertEqual(resp[3] & 0x0F, 2)

    def test_refuses_non_loopback_and_privileged_port(self):
        env = os.environ.copy()
        env.update(
            {
                "PROXY_HOST": "127.0.0.1",
                "PROXY_PORT": "9",
                "PROXY_SCHEME": "http",
                "DNS_SERVER": "203.0.113.53",
                "LISTEN_HOST": "0.0.0.0",
                "LISTEN_PORT": "8053",
            }
        )
        proc = subprocess.run(
            ["python3", FORWARDER], env=env, capture_output=True, text=True, timeout=5
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("loopback", proc.stderr)
        env["LISTEN_HOST"] = "127.0.0.1"
        env["LISTEN_PORT"] = "53"
        env.pop("ANCHORBOX_I_AM_THE_GUEST", None)
        proc = subprocess.run(
            ["python3", FORWARDER], env=env, capture_output=True, text=True, timeout=5
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("privileged", proc.stderr)


if __name__ == "__main__":
    unittest.main()
