/*
 * Upstream response: status line and headers, as ngx_http_proxy_module
 * parses what a backend sends (underscores allowed, as upstreams do).
 */

#include "fuzz_common.h"


int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    u_char             *p;
    ngx_int_t           rc;
    ngx_buf_t           b;
    fz_ctx_t            ctx;
    ngx_http_status_t   status;

    if (fz_ctx_open(&ctx) != 0) {
        return 0;
    }

    p = fz_dup(data, size);
    fz_buf(&b, p, size);

    ngx_memzero(&status, sizeof(ngx_http_status_t));

    rc = ngx_http_parse_status_line(ctx.r, &b, &status);

    if (rc == NGX_OK) {
        /* three digits; "000" parses, upstreams reject it later */
        fz_assert(status.code <= 999);
        fz_assert(status.start <= status.end);
        fz_assert(fz_within(status.end, p, p + size));

        (void) fz_parse_headers(&ctx, &b, 1);
    }

    fz_ctx_close(&ctx);
    free(p);

    return 0;
}
