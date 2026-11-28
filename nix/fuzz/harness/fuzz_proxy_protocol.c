/*
 * PROXY protocol v1 (text) and v2 (binary, with TLVs) headers, as read
 * from an untrusted load balancer connection, then every TLV lookup the
 * $proxy_protocol_tlv_* variables can make.
 */

#include "fuzz_common.h"


static ngx_str_t  fz_tlv_names[] = {
    ngx_string("alpn"),
    ngx_string("authority"),
    ngx_string("unique_id"),
    ngx_string("netns"),
    ngx_string("ssl"),
    ngx_string("ssl_verify"),
    ngx_string("ssl_version"),
    ngx_string("ssl_cn"),
    ngx_string("ssl_cipher"),
    ngx_string("ssl_sig_alg"),
    ngx_string("ssl_key_alg"),
    ngx_string("0x01"),
    ngx_string("0xe0"),
    ngx_string("0x"),
    ngx_string("0xzz"),
};


int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    u_char      *p, *end;
    fz_ctx_t     ctx;
    ngx_str_t    value;
    ngx_uint_t   i;

    if (fz_ctx_open(&ctx) != 0) {
        return 0;
    }

    p = fz_dup(data, size);

    end = ngx_proxy_protocol_read(ctx.c, p, p + size);

    if (end) {
        fz_assert(fz_within(end, p, p + size));
    }

    if (ctx.c->proxy_protocol) {
        for (i = 0; i < sizeof(fz_tlv_names) / sizeof(ngx_str_t); i++) {
            (void) ngx_proxy_protocol_get_tlv(ctx.c, &fz_tlv_names[i],
                                              &value);
        }
    }

    fz_ctx_close(&ctx);
    free(p);

    return 0;
}
