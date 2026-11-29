# Seed corpora, as printf(1) format strings (so binary seeds stay text in
# the repo). The first byte(s) of each seed are the harness option bytes;
# see the comment at the top of each harness.
{
  http_request = [
    ''\x01GET / HTTP/1.1\r\nHost: example.com\r\n\r\n''
    ''\x03GET /a/./b/../c//d%%2e%%2E/%%2F?x=1&a=2&a=3#f HTTP/1.1\r\nHost: h\r\nCookie: a=1; c=2; c=3\r\nX: 1\r\nX: 2\r\nUser_Agent: u\r\n\r\n''
    ''\x01POST http://user@host:8080/p?q HTTP/1.0\r\nContent-Length: 0\r\n\r\n''
    ''\x00OPTIONS * HTTP/1.1\r\nHost: [::1]:80\r\n\r\n''
    ''\x01CONNECT host:443 HTTP/1.1\r\n\r\n''
    ''\x01GET /\xd0\xbf%%d0%%BF/index.php/x.html HTTP/1.1\nHost: h\n\n''
    ''\x01PROPFIND /dav/ HTTP/1.1\r\nDepth: 1\r\n  folded\r\n\r\n''
  ];

  http_chunked = [
    ''\x00\x405\r\nhello\r\n0\r\n\r\n''
    ''\x01\x014;ext=1;e2="q"\r\nwiki\r\n5\r\npedia\r\n0\r\nTrailer: x\r\nT2: y\r\n\r\n''
    ''\x00\x07FFFFFFFFFFFFFFFF\r\n''
    ''\x00\xff0000000000000000001\r\na\r\n0\r\n\r\n''
  ];

  http_response = [
    ''HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nCache-Control: max-age=60, s-maxage=30\r\n\r\n''
    ''HTTP/1.0 304 Not Modified\r\nX_Accel_Redirect: /x\r\n\r\n''
    ''HTTP/2 100\r\n\r\n''
    ''ICY 200 OK\r\n\r\n''
  ];

  parse_url = [
    ''\x00http://user:pass@example.com:8080/path?q''
    ''\x00127.0.0.1:80''
    ''\x01[::1]:8443''
    ''\x01*:80''
    ''\x02unix:/tmp/sock.sock:/uri''
    ''\x00[2001:db8::1]''
    ''\x04192.168.0.0/16''
    ''\x00localhost''
  ];

  proxy_protocol = [
    ''PROXY TCP4 192.0.2.1 198.51.100.1 56324 443\r\n''
    ''PROXY TCP6 2001:db8::1 2001:db8::2 1 65535\r\n''
    ''PROXY UNKNOWN\r\n''
    # v2, PROXY, TCP over IPv4, ALPN "h2", authority "host", SSL TLV with
    # client=1, verify=0 and a version sub-TLV.
    ''\r\n\r\n\x00\r\nQUIT\n\x21\x11\x00\x2a\xc0\x00\x02\x01\xc6\x33\x64\x01\xdc\x04\x01\xbb\x01\x00\x02h2\x02\x00\x04host\x20\x00\x0b\x01\x00\x00\x00\x00\x21\x00\x03TLS''
    # v2, LOCAL
    ''\r\n\r\n\x00\r\nQUIT\n\x20\x00\x00\x00''
    # v2, TCP over IPv6, no TLVs
    ''\r\n\r\n\x00\r\nQUIT\n\x21\x21\x00\x24\x20\x01\x0d\xb8\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x20\x01\x0d\xb8\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x04\xd2\x00\x50''
  ];

  core_string = [
    ''\x02hello world/?&=%%41%%zz''
    ''\x00aGVsbG8gd29ybGQ=''
    ''\x01_-dGVzdA''
    ''\x00Sun, 06 Nov 1994 08:49:37 GMT''
    ''\x00Sunday, 06-Nov-94 08:49:37 GMT''
    ''\x00Sun Nov  6 08:49:37 1994''
    ''\x0010m''
    ''\x001h30m15s''
    ''\x00123.456''
    ''\x01<a href="x">&amp;</a>"\\\x01''
    ''\x03\xd0\xbf\xe2\x82\xac\xf0\x9f\x98\x80\xc0\xaf\xed\xa0\x80''
    ''\x029223372036854775807''
  ];

  # Byte 0: mode (bits 0-1) and read size (bits 2-7); see the harness.
  http3_parse = [
    # HEADERS: static refs, literal with static name, Huffman value,
    # literal name
    ''\x00\x01\x27\x00\x00\xd1\xd7\xc1\x51\x0b/index.html\x50\x8c\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff\x23x-a\x03abc''
    # the same, one byte per read
    ''\x04\x01\x27\x00\x00\xd1\xd7\xc1\x51\x0b/index.html\x50\x8c\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff\x23x-a\x03abc''
    # body: DATA, reserved frame, empty DATA, trailers; 2 bytes per read
    ''\x09\x00\x05hello\x21\x02ab\x00\x00\x01\x03\x00\x00\xd1''
    ''\x01\x00\x05hello\x00\x00''
    # control stream: SETTINGS (table capacity, blocked streams, reserved),
    # GOAWAY, MAX_PUSH_ID
    ''\x02\x00\x04\x07\x01\x40\x64\x07\x10\x21\x00\x07\x01\x00\x0d\x01\x00''
    # decoder stream: section ack, insert count increment, stream cancel
    ''\x02\x03\x80\x01\x40''
    # encoder stream: set capacity 4096, insert with static name ref,
    # insert with literal name, duplicate
    ''\x02\x02\x3f\xe1\x1f\xc1\x04/foo\x43x-a\x03abc\x00''
    # encoder stream, then HEADERS with dynamic table refs
    ''\x03\x13\x02\x3f\xe1\x1f\xc1\x04/foo\x43x-a\x03abc\x00\x01\x07\x04\x00\x80\x81\x82\xd1\xd7''
    # HEADERS needs insert count 1 but the table is empty: blocked
    ''\x03\x04\x02\x3f\xe1\x1f\x01\x03\x02\x00\x80''
  ];
}
