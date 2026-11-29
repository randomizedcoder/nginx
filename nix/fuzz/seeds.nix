# Seed corpora, as printf(1) format strings (so binary seeds stay text in
# the repo). The first byte(s) of each seed are the harness option bytes;
# see the comment at the top of each harness.
{ lib }:

let
  # Huffman code of a 5-bit symbol repeated 1000 times: 625 bytes.
  huff1000 = pattern: lib.strings.replicate 125 pattern;

  # Literal with incremental indexing, name :authority (static 1),
  # Huffman value of length 625 (0x7f + 498).
  bigInsert = pattern: ''\x41\xff\xf2\x03'' + huff1000 pattern;
in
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

  # Byte 0: Huffman read size (bits 0-5); the rest is a header block.
  http2_hpack = [
    # RFC 7541 C.3: requests, raw literals, one table
    ''\x00\x82\x86\x84\x41\x0f\x77\x77\x77\x2e\x65\x78\x61\x6d\x70\x6c\x65\x2e\x63\x6f\x6d\x82\x86\x84\xbe\x58\x08\x6e\x6f\x2d\x63\x61\x63\x68\x65\x82\x87\x85\xbf\x40\x0a\x63\x75\x73\x74\x6f\x6d\x2d\x6b\x65\x79\x0c\x63\x75\x73\x74\x6f\x6d\x2d\x76\x61\x6c\x75\x65''
    # RFC 7541 C.4: the same with Huffman
    ''\x00\x82\x86\x84\x41\x8c\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff\x82\x86\x84\xbe\x58\x86\xa8\xeb\x10\x64\x9c\xbf\x82\x87\x85\xbf\x40\x88\x25\xa8\x49\xe9\x5b\xa9\x7d\x7f\x89\x25\xa8\x49\xe9\x5b\xb8\xe8\xb4\xbf''
    # C.4 again, Huffman decoded one byte per read
    ''\x01\x82\x86\x84\x41\x8c\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff\x82\x86\x84\xbe\x58\x86\xa8\xeb\x10\x64\x9c\xbf\x82\x87\x85\xbf\x40\x88\x25\xa8\x49\xe9\x5b\xa9\x7d\x7f\x89\x25\xa8\x49\xe9\x5b\xb8\xe8\xb4\xbf''
    # RFC 7541 C.6.1-2: table size 256, responses, eviction
    ''\x00\x3f\xe1\x01\x48\x82\x64\x02\x58\x85\xae\xc3\x77\x1a\x4b\x61\x96\xd0\x7a\xbe\x94\x10\x54\xd4\x44\xa8\x20\x05\x95\x04\x0b\x81\x66\xe0\x82\xa6\x2d\x1b\xff\x6e\x91\x9d\x29\xad\x17\x18\x63\xc7\x8f\x0b\x97\xc8\xe9\xae\x82\xae\x43\xd3\x48\x83\x64\x0e\xff\xc1\xc0\xbf''
    # insert two, size update 0 (evict all), back to 4096, insert, index
    ''\x00\x40\x03foo\x03bar\x40\x03baz\x03qux\x20\x3f\xe1\x1f\x40\x01a\x01b\xbe''
    # 5 inserts of 1010 bytes each wrap nginx's 4096-byte ring; then
    # index the 3 entries left (values of "2", "a" and "c")
    (
      ''\x00''
      + lib.concatMapStrings bigInsert [
        ''\x00\x00\x00\x00\x00''
        ''\x08\x42\x10\x84\x21''
        ''\x10\x84\x21\x08\x42''
        ''\x18\xc6\x31\x8c\x63''
        ''\x21\x08\x42\x10\x84''
      ]
      + ''\xbe\xbf\xc0\xc1''
    )
    # bad input: index 0; integer longer than 4 octets
    ''\x00\x82\x80''
    ''\x00\xff\xff\xff\xff\xff\x01''
  ];
}
