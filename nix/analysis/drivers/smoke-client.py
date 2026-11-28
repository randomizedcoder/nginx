"""Send well-formed and malformed traffic at the smoke.conf nginx.

usage: smoke-client.py OUTPUT_FILE

Each case is raw bytes on a fresh connection; the first response line (or
the connection outcome) is logged. The goal is to drive parsing and module
code under ASan/UBSan, not to assert responses, so this never fails on a
status code. It fails only if nginx stops accepting connections.
"""

import socket
import struct
import sys
import time

HTTP = 39080
PROXY_PROTOCOL = 39083
STREAM = 39084


def req(line, *headers, body=b""):
    head = [line] + list(headers) + [b"Host: localhost"]
    if body:
        head.append(b"Content-Length: %d" % len(body))
    return b"\r\n".join(head) + b"\r\n\r\n" + body


def chunked(path, chunks, trailer=b""):
    body = b"".join(b"%x\r\n%s\r\n" % (len(c), c) for c in chunks)
    return (b"PUT " + path + b" HTTP/1.1\r\nHost: localhost\r\n"
            b"Transfer-Encoding: chunked\r\n\r\n" + body + b"0\r\n"
            + trailer + b"\r\n")


H2_PREFACE = b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"


def h2_frame(ftype, flags, stream, payload):
    return (struct.pack(">I", len(payload))[1:]
            + bytes([ftype, flags]) + struct.pack(">I", stream) + payload)


PP2_SIG = b"\r\n\r\n\x00\r\nQUIT\n"


def pp2(addr_block, tlvs=b"", family=0x11):
    body = addr_block + tlvs
    return PP2_SIG + bytes([0x21, family]) + struct.pack(">H", len(body)) + body


IPV4_BLOCK = (socket.inet_aton("192.0.2.1") + socket.inet_aton("192.0.2.2")
              + struct.pack(">HH", 1234, 80))

CASES = [
    # (name, port, bytes)
    ("get-index", HTTP, req(b"GET / HTTP/1.1")),
    ("get-static", HTTP, req(b"GET /index.html HTTP/1.1",
                             b"Accept-Encoding: gzip")),
    ("http10", HTTP, b"GET / HTTP/1.0\r\n\r\n"),
    ("http09", HTTP, b"GET /\r\n"),
    ("head", HTTP, req(b"HEAD / HTTP/1.1")),
    ("range", HTTP, req(b"GET /index.html HTTP/1.1",
                        b"Range: bytes=0-3,5-7,-2")),
    ("range-bad", HTTP, req(b"GET /index.html HTTP/1.1",
                            b"Range: bytes=9999999999999999999-")),
    ("if-modified", HTTP, req(b"GET /index.html HTTP/1.1",
                              b"If-Modified-Since: Thu, 01 Jan 1970 00:00:00 GMT")),
    ("return-args", HTTP, req(b"GET /return?a=1&a=2&b=%zz HTTP/1.1",
                              b"Cookie: c=1; c=2; d")),
    ("complex-uri", HTTP, req(b"GET /a/./b/../../return/%2e%2e/%2F?x HTTP/1.1")),
    ("dot-escape", HTTP, req(b"GET /%2e%2e/%2e%2e/etc/passwd HTTP/1.1")),
    ("rewrite", HTTP, req(b"GET /rewrite/x%20y HTTP/1.1")),
    ("secure-link", HTTP, req(b"GET /secure?md5=AAAA&expires=1 HTTP/1.1")),
    ("auth-request", HTTP, req(b"GET /auth HTTP/1.1")),
    ("status", HTTP, req(b"GET /status HTTP/1.1")),
    ("proxy", HTTP, req(b"GET /proxy/x HTTP/1.1")),
    ("proxy-cached", HTTP, req(b"GET /proxy/x HTTP/1.1")),
    ("slice", HTTP, req(b"GET /slice/y HTTP/1.1", b"Range: bytes=2-9")),
    ("dav-put", HTTP, req(b"PUT /dav/a/b.txt HTTP/1.1", body=b"hello dav")),
    ("dav-put-chunked", HTTP, chunked(b"/dav/c.txt", [b"he", b"llo"],
                                      b"X-Trailer: 1\r\n")),
    ("dav-copy", HTTP, req(b"COPY /dav/a/b.txt HTTP/1.1",
                           b"Destination: http://localhost/dav/d.txt")),
    ("dav-move", HTTP, req(b"MOVE /dav/d.txt HTTP/1.1",
                           b"Destination: /dav/e.txt", b"Overwrite: F")),
    ("dav-mkcol", HTTP, req(b"MKCOL /dav/dir/ HTTP/1.1")),
    ("dav-delete", HTTP, req(b"DELETE /dav/a/ HTTP/1.1", b"Depth: infinity")),
    ("chunk-overflow", HTTP, b"PUT /dav/o HTTP/1.1\r\nHost: x\r\n"
                             b"Transfer-Encoding: chunked\r\n\r\n"
                             b"ffffffffffffffffff\r\n"),
    ("cl-and-te", HTTP, b"POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\n"
                        b"Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n"),
    ("dup-host", HTTP, b"GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n"),
    ("bad-method", HTTP, b"G\x00T / HTTP/1.1\r\n\r\n"),
    ("bad-version", HTTP, b"GET / HTTP/9.9\r\nHost: x\r\n\r\n"),
    ("long-version", HTTP, b"GET / HTTP/1.1111111111111111\r\n\r\n"),
    ("bad-header", HTTP, b"GET / HTTP/1.1\r\nHo st: x\r\n\x7f: y\r\n\r\n"),
    ("lf-only", HTTP, b"GET / HTTP/1.1\nHost: x\n\n"),
    ("huge-header", HTTP, req(b"GET / HTTP/1.1", b"X: " + b"a" * 20000)),
    ("many-headers", HTTP, req(b"GET / HTTP/1.1",
                               *[b"X-%d: %d" % (i, i) for i in range(500)])),
    ("pipelined", HTTP, req(b"GET / HTTP/1.1") * 3
                        + req(b"GET /return HTTP/1.1", b"Connection: close")),
    ("absolute-uri", HTTP, b"GET http://u:p@localhost:39080/return?q HTTP/1.1"
                           b"\r\nHost: other\r\n\r\n"),
    ("connect", HTTP, b"CONNECT localhost:443 HTTP/1.1\r\nHost: x\r\n\r\n"),
    ("options-star", HTTP, b"OPTIONS * HTTP/1.1\r\nHost: x\r\n\r\n"),
    ("h2-garbage", HTTP, H2_PREFACE + h2_frame(4, 0, 0, b"")
                         + h2_frame(1, 5, 1, b"\xff" * 32)
                         + h2_frame(0, 1, 3, b"data")),
    ("h2-settings-flood", HTTP, H2_PREFACE
                                + h2_frame(4, 0, 0, b"\x00\x04\xff\xff\xff\xff") * 50),
    ("pp1", PROXY_PROTOCOL, b"PROXY TCP4 192.0.2.1 192.0.2.2 1234 80\r\n"
                            + req(b"GET / HTTP/1.1")),
    ("pp1-v6", PROXY_PROTOCOL, b"PROXY TCP6 2001:db8::1 ::1 1 2\r\n"
                               + req(b"GET / HTTP/1.1")),
    ("pp1-bad", PROXY_PROTOCOL, b"PROXY TCP4 999.0.2.1 x 99999 80\r\n"),
    ("pp2", PROXY_PROTOCOL, pp2(IPV4_BLOCK, b"\x02\x00\x04host")
                            + req(b"GET / HTTP/1.1")),
    ("pp2-bad-tlv", PROXY_PROTOCOL, pp2(IPV4_BLOCK, b"\x20\xff\xff")),
    ("pp2-short", PROXY_PROTOCOL, pp2(b"\x01\x02", family=0x21)),
    ("stream", STREAM, b""),
]


def run(name, port, data):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=5) as s:
            if data:
                s.sendall(data)
            s.shutdown(socket.SHUT_WR)
            buf = b""
            while True:
                chunk = s.recv(65536)
                if not chunk:
                    break
                buf += chunk
        first = buf.split(b"\n", 1)[0].strip()[:80]
        return f"{name}: {len(buf)} bytes: {first!r}"
    except OSError as e:
        return f"{name}: {type(e).__name__}: {e}"


def main():
    out = sys.argv[1]
    for _ in range(50):
        try:
            socket.create_connection(("127.0.0.1", HTTP), timeout=1).close()
            break
        except OSError:
            time.sleep(0.2)
    else:
        sys.exit("nginx did not start listening")

    with open(out, "w") as fh:
        for name, port, data in CASES:
            fh.write(run(name, port, data) + "\n")

    # Still alive after all of that?
    socket.create_connection(("127.0.0.1", HTTP), timeout=5).close()
    print(f"smoke: {len(CASES)} cases sent")


if __name__ == "__main__":
    main()
