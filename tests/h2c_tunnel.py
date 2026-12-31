"""Can a caller on the network ask the shared address to switch protocol, and so talk past Caddy to the daemon's own
pages? (goal 108's security audit.) Sends `Upgrade: h2c` and, when a 101 comes back, asks for an admin page over HTTP/2.
  python tests/h2c_tunnel.py <host> <port> <ca file, or - for plain HTTP> <admin value>     prints SAFE or OPEN; exit 0 or 1"""
import socket
import ssl
import sys

host, port, ca, admin = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]


def connect():
    s = socket.create_connection((host, port), 10)
    s.settimeout(5)
    if ca != "-":
        ctx = ssl.create_default_context(cafile=ca)
        ctx.set_alpn_protocols(["http/1.1"])
        s = ctx.wrap_socket(s, server_hostname=host)
    return s


def head(s):
    got = b""
    while b"\r\n\r\n" not in got:
        d = s.recv(4096)
        if not d:
            break
        got += d
    return got


worst = None
for path in ("/v1/models", "/v1/chat/completions"):
    for conn in ("Upgrade", "Upgrade, HTTP2-Settings"):
        s = connect()
        s.sendall((f"GET {path} HTTP/1.1\r\nHost: {host}:{port}\r\nConnection: {conn}\r\nUpgrade: h2c\r\n"
                   "HTTP2-Settings: AAMAAABkAAQAAP__\r\n\r\n").encode())
        got = head(s)
        status = got.split(b"\r\n", 1)[0].decode(errors="replace")
        print(path, "|", conn, "->", status)
        if b" 101 " not in got.split(b"\r\n", 1)[0] + b" ":
            s.close()
            continue
        worst = "a 101 came back"
        import h2.config
        import h2.connection
        c = h2.connection.H2Connection(h2.config.H2Configuration(client_side=True))
        c.initiate_upgrade_connection(b"AAMAAABkAAQAAP__")
        c.send_headers(3, [(":method", "GET"), (":path", "/admin/keys"), (":scheme", "http"), (":authority", "localhost"),
                           ("x-mst-admin", admin)], end_stream=True)
        s.sendall(c.data_to_send())
        body = b""
        try:
            c.receive_data(got.split(b"\r\n\r\n", 1)[1])
            while True:
                d = s.recv(65536)
                if not d:
                    break
                for e in c.receive_data(d):
                    if getattr(e, "stream_id", 0) == 3:
                        if hasattr(e, "headers"):
                            print("   /admin/keys ->", dict(e.headers).get(b":status", dict(e.headers).get(":status")))
                        body += getattr(e, "data", b"") or b""
                s.sendall(c.data_to_send())
        except (socket.timeout, OSError):
            pass
        if body:
            worst = "the admin pages answered: " + body[:120].decode(errors="replace")
        s.close()
print("OPEN: " + worst if worst else "SAFE: no switch of protocol")
sys.exit(1 if worst else 0)
