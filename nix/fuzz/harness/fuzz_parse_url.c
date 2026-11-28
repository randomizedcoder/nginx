/*
 * URL and address parsing used for proxy_pass, upstream server, listen,
 * resolver and set_real_ip_from: ngx_parse_url, ngx_parse_addr_port,
 * ngx_ptocidr, then ngx_sock_ntop on whatever came out.
 *
 * Input: byte 0 bit 0 listen, bit 1 uri_part, bit 2 no_port; the rest is
 * the text. Resolution is always off (no DNS in the fuzzer).
 */

#include "fuzz_common.h"


int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    u_char       *p, text[NGX_SOCKADDR_STRLEN];
    size_t        len;
    ngx_url_t     u;
    ngx_str_t     s;
    fz_ctx_t      ctx;
    ngx_cidr_t    cidr;
    ngx_addr_t    addr;
    ngx_uint_t    opts, i;

    if (size < 1) {
        return 0;
    }

    opts = data[0];
    data++;
    size--;

    if (fz_ctx_open(&ctx) != 0) {
        return 0;
    }

    p = fz_dup(data, size);

    ngx_memzero(&u, sizeof(ngx_url_t));
    u.url.data = p;
    u.url.len = size;
    u.default_port = 80;
    u.no_resolve = 1;
    u.listen = opts & 1;
    u.uri_part = (opts >> 1) & 1;
    u.no_port = (opts >> 2) & 1;

    if (ngx_parse_url(ctx.pool, &u) == NGX_OK) {
        fz_assert(u.host.len == 0 || fz_within(u.host.data, p, p + size));
        fz_assert(u.uri.len == 0 || fz_within(u.uri.data + u.uri.len,
                                              p, p + size));

        for (i = 0; i < u.naddrs; i++) {
            len = ngx_sock_ntop(u.addrs[i].sockaddr, u.addrs[i].socklen,
                                text, NGX_SOCKADDR_STRLEN, 1);
            fz_assert(len <= NGX_SOCKADDR_STRLEN);
        }
    }

    if (ngx_parse_addr_port(ctx.pool, &addr, p, size) == NGX_OK) {
        len = ngx_sock_ntop(addr.sockaddr, addr.socklen, text,
                            NGX_SOCKADDR_STRLEN, 1);
        fz_assert(len <= NGX_SOCKADDR_STRLEN);
    }

    s.data = p;
    s.len = size;
    (void) ngx_ptocidr(&s, &cidr);

    fz_ctx_close(&ctx);
    free(p);

    return 0;
}
