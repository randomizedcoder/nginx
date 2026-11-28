/*
 * Chunked transfer coding, as ngx_http_request_body.c and the upstream
 * modules drive ngx_http_parse_chunked: repeated calls over successive
 * reads, consuming chunk data between calls.
 *
 * Input: byte 0 bit 0 keep_trailers; byte 1 the read size (0 means 1),
 * so the corpus explores every split of the stream across buffers. Each
 * read is a separate exact-size allocation.
 */

#include "fuzz_common.h"


int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    off_t                size_left;
    size_t               step, n;
    u_char              *p;
    ngx_int_t            rc;
    ngx_buf_t            b;
    fz_ctx_t             ctx;
    ngx_uint_t           keep_trailers;
    ngx_http_chunked_t   chunked;

    if (size < 2) {
        return 0;
    }

    keep_trailers = data[0] & 1;
    step = data[1] ? data[1] : 1;
    data += 2;
    size -= 2;

    if (fz_ctx_open(&ctx) != 0) {
        return 0;
    }

    ngx_memzero(&chunked, sizeof(ngx_http_chunked_t));
    rc = NGX_AGAIN;

    while (size && rc == NGX_AGAIN) {
        n = ngx_min(step, size);
        p = fz_dup(data, n);
        fz_buf(&b, p, n);
        data += n;
        size -= n;

        for ( ;; ) {
            rc = ngx_http_parse_chunked(ctx.r, &b, &chunked, keep_trailers);

            fz_assert(fz_within(b.pos, p, p + n));
            fz_assert(chunked.size >= 0);
            fz_assert(chunked.length >= 0);

            if (rc == NGX_OK) {
                /* chunk data: consume what this buffer holds */
                size_left = ngx_min(chunked.size, (off_t) (b.last - b.pos));
                b.pos += size_left;
                chunked.size -= size_left;
                continue;
            }

            break;
        }

        free(p);
    }

    fz_ctx_close(&ctx);

    return 0;
}
