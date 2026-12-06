#!/usr/bin/env python3
"""Loopback DNS stub that forwards queries through the pinned proxy.

Listens on 127.0.0.1 (UDP and TCP) and opens a DNS-over-TCP session to
DNS_SERVER port 53 via HTTP CONNECT or SOCKS5. Direct UDP/53 is never used.

Environment:
  PROXY_HOST, PROXY_PORT, PROXY_SCHEME (http or socks5), DNS_SERVER
  LISTEN_HOST (must be 127.0.0.1), LISTEN_PORT (default 53)
  DNS_TIMEOUT (seconds, default 5)
  ANCHORBOX_I_AM_THE_GUEST=1 is required to bind a port below 1024.
"""

from __future__ import print_function

import os
import socket
import struct
import sys
import threading

PROXY_HOST = os.environ.get("PROXY_HOST", "")
PROXY_PORT = int(os.environ.get("PROXY_PORT", "0") or "0")
PROXY_SCHEME = os.environ.get("PROXY_SCHEME", "http")
DNS_SERVER = os.environ.get("DNS_SERVER", "1.1.1.1")
LISTEN_HOST = os.environ.get("LISTEN_HOST", "127.0.0.1")
LISTEN_PORT = int(os.environ.get("LISTEN_PORT", "53") or "53")
TIMEOUT = float(os.environ.get("DNS_TIMEOUT", "5") or "5")


def log(msg):
    sys.stderr.write("anchorbox-dns: %s\n" % msg)
    sys.stderr.flush()


def die(msg):
    log(msg)
    sys.exit(1)


def recvall(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise IOError("short read")
        buf += chunk
    return buf


def http_connect(ip, port):
    sock = socket.create_connection((PROXY_HOST, PROXY_PORT), TIMEOUT)
    req = "CONNECT %s:%d HTTP/1.1\r\nHost: %s:%d\r\n\r\n" % (ip, port, ip, port)
    sock.sendall(req.encode("ascii"))
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = sock.recv(4096)
        if not chunk:
            raise IOError("proxy closed")
        data += chunk
        if len(data) > 65536:
            raise IOError("proxy header too large")
    status = data.split(b"\r\n", 1)[0]
    if b" 200 " not in status:
        raise IOError("proxy refused: %s" % status.decode("ascii", "replace"))
    return sock


def socks5_connect(ip, port):
    sock = socket.create_connection((PROXY_HOST, PROXY_PORT), TIMEOUT)
    sock.sendall(b"\x05\x01\x00")
    hello = recvall(sock, 2)
    if hello[0:1] != b"\x05" or hello[1:2] != b"\x00":
        raise IOError("socks authentication rejected")
    sock.sendall(b"\x05\x01\x00\x01" + socket.inet_aton(ip) + struct.pack("!H", port))
    hdr = recvall(sock, 4)
    if hdr[1] != 0:
        raise IOError("socks connect failed (%d)" % hdr[1])
    atyp = hdr[3]
    if atyp == 1:
        recvall(sock, 6)
    elif atyp == 3:
        ln = recvall(sock, 1)[0]
        recvall(sock, ln + 2)
    elif atyp == 4:
        recvall(sock, 18)
    else:
        raise IOError("socks address type %d" % atyp)
    return sock


def proxy_connect(ip, port):
    if PROXY_SCHEME == "http":
        return http_connect(ip, port)
    if PROXY_SCHEME == "socks5":
        return socks5_connect(ip, port)
    raise IOError("unsupported PROXY_SCHEME %s" % PROXY_SCHEME)


def forward_tcp(query):
    sock = proxy_connect(DNS_SERVER, 53)
    try:
        sock.settimeout(TIMEOUT)
        sock.sendall(struct.pack("!H", len(query)) + query)
        n = struct.unpack("!H", recvall(sock, 2))[0]
        if n < 12 or n > 65535:
            raise IOError("bad dns length")
        return recvall(sock, n)
    finally:
        sock.close()


def servfail(query):
    if len(query) < 12:
        return None
    qd = query[4:6]
    # QR=1, RD copied from the query, RA=1, RCODE=SERVFAIL.
    # Bytes 2-3 of the query are flags; keep RD (bit 8 of the low byte).
    rd = query[2] & 0x01
    flags = 0x8180 | 0x0002 | (rd << 8)
    return query[:2] + struct.pack("!H", flags) + qd + b"\x00\x00\x00\x00\x00\x00" + query[12:]


def handle_query(query):
    try:
        return forward_tcp(query)
    except Exception as exc:
        log("forward failed: %s" % exc)
        return servfail(query)


def serve_udp(sock):
    while True:
        try:
            data, addr = sock.recvfrom(4096)
        except OSError:
            return
        if not data:
            continue

        def reply(payload=data, client=addr):
            resp = handle_query(payload)
            if not resp:
                return
            if len(resp) > 1200:
                flags = struct.unpack("!H", resp[2:4])[0] | 0x0200
                resp = resp[:2] + struct.pack("!H", flags) + resp[4:512]
            try:
                sock.sendto(resp, client)
            except OSError as exc:
                log("udp send failed: %s" % exc)

        threading.Thread(target=reply, daemon=True).start()


def handle_tcp_client(conn):
    try:
        conn.settimeout(TIMEOUT)
        n = struct.unpack("!H", recvall(conn, 2))[0]
        if n < 12 or n > 65535:
            return
        query = recvall(conn, n)
        resp = handle_query(query)
        if resp:
            conn.sendall(struct.pack("!H", len(resp)) + resp)
    except Exception as exc:
        log("tcp client failed: %s" % exc)
    finally:
        conn.close()


def serve_tcp(sock):
    while True:
        try:
            conn, _addr = sock.accept()
        except OSError:
            return
        threading.Thread(target=handle_tcp_client, args=(conn,), daemon=True).start()


def main():
    if LISTEN_HOST != "127.0.0.1":
        die("refusing to bind %s (loopback only)" % LISTEN_HOST)
    if LISTEN_PORT < 1 or LISTEN_PORT > 65535:
        die("bad LISTEN_PORT")
    if LISTEN_PORT < 1024 and os.environ.get("ANCHORBOX_I_AM_THE_GUEST") != "1":
        die("refusing privileged port outside the guest")
    if not PROXY_HOST or PROXY_PORT <= 0:
        die("PROXY_HOST and PROXY_PORT are required")
    if PROXY_SCHEME not in ("http", "socks5"):
        die("PROXY_SCHEME must be http or socks5")

    udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    tcp = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    tcp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        udp.bind((LISTEN_HOST, LISTEN_PORT))
        tcp.bind((LISTEN_HOST, LISTEN_PORT))
    except OSError as exc:
        die("bind %s:%d failed: %s" % (LISTEN_HOST, LISTEN_PORT, exc))
    tcp.listen(32)
    log(
        "listening on %s:%d, upstream %s:53 via %s://%s:%d"
        % (LISTEN_HOST, LISTEN_PORT, DNS_SERVER, PROXY_SCHEME, PROXY_HOST, PROXY_PORT)
    )
    threading.Thread(target=serve_tcp, args=(tcp,), daemon=True).start()
    serve_udp(udp)


if __name__ == "__main__":
    main()
