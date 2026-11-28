/*
 * Core string and number routines that see request data: number and
 * size/time parsers, HTTP dates, base64, URI/HTML/JSON escaping, UTF-8.
 *
 * The escape functions are called twice, as nginx does: once with
 * dst == NULL to size the buffer, then for real. The harness checks the
 * write stays inside that size, and that URI-component escaping
 * round-trips through ngx_unescape_uri.
 *
 * Input: byte 0 selects the escape/unescape type; the rest is the text.
 */

#include "fuzz_common.h"


static void
fz_numbers(u_char *p, size_t size)
{
    ngx_str_t  s;

    (void) ngx_atoi(p, size);
    (void) ngx_atofp(p, size, 3);
    (void) ngx_atosz(p, size);
    (void) ngx_atoof(p, size);
    (void) ngx_atotm(p, size);
    (void) ngx_hextoi(p, size);
    (void) ngx_parse_http_time(p, size);

    s.data = p;
    s.len = size;
    (void) ngx_parse_size(&s);
    (void) ngx_parse_offset(&s);
    (void) ngx_parse_time(&s, 0);
    (void) ngx_parse_time(&s, 1);
}


static void
fz_base64(ngx_pool_t *pool, u_char *p, size_t size)
{
    ngx_str_t  src, dst;

    src.data = p;
    src.len = size;

    dst.len = ngx_base64_decoded_length(size);
    dst.data = ngx_pnalloc(pool, dst.len + 1);
    if (dst.data == NULL) {
        return;
    }

    if (ngx_decode_base64(&dst, &src) == NGX_OK) {
        fz_assert(dst.len <= ngx_base64_decoded_length(size));
    }

    dst.len = ngx_base64_decoded_length(size);

    if (ngx_decode_base64url(&dst, &src) == NGX_OK) {
        fz_assert(dst.len <= ngx_base64_decoded_length(size));
    }
}


static void
fz_escape(ngx_pool_t *pool, u_char *p, size_t size, ngx_uint_t type)
{
    u_char     *dst, *d, *s, *back;
    size_t      len;
    uintptr_t   n;

    /* URI escapes: 3 bytes per escaped byte */

    n = ngx_escape_uri(NULL, p, size, type);
    len = size + 2 * n;

    dst = ngx_pnalloc(pool, len + 1);
    if (dst == NULL) {
        return;
    }

    d = (u_char *) ngx_escape_uri(dst, p, size, type);
    fz_assert((size_t) (d - dst) == len);

    if (type == NGX_ESCAPE_URI_COMPONENT) {
        back = ngx_pnalloc(pool, len + 1);
        if (back == NULL) {
            return;
        }

        d = back;
        s = dst;
        ngx_unescape_uri(&d, &s, len, 0);

        fz_assert((size_t) (d - back) == size);
        fz_assert(ngx_memcmp(back, p, size) == 0);
    }

    /* HTML */

    n = ngx_escape_html(NULL, p, size);
    dst = ngx_pnalloc(pool, size + n + 1);
    if (dst == NULL) {
        return;
    }

    d = (u_char *) ngx_escape_html(dst, p, size);
    fz_assert((size_t) (d - dst) == size + n);

    /* JSON */

    n = ngx_escape_json(NULL, p, size);
    dst = ngx_pnalloc(pool, size + n + 1);
    if (dst == NULL) {
        return;
    }

    d = (u_char *) ngx_escape_json(dst, p, size);
    fz_assert((size_t) (d - dst) == size + n);
}


static void
fz_unescape(ngx_pool_t *pool, u_char *p, size_t size, ngx_uint_t type)
{
    u_char  *dst, *d, *s;

    dst = ngx_pnalloc(pool, size + 1);
    if (dst == NULL) {
        return;
    }

    d = dst;
    s = p;
    ngx_unescape_uri(&d, &s, size, type);

    fz_assert(d >= dst && (size_t) (d - dst) <= size);
    fz_assert(fz_within(s, p, p + size));
}


static void
fz_utf8(ngx_pool_t *pool, u_char *p, size_t size)
{
    u_char    *q, *last, *dst, *d;
    uint32_t   cp;

    q = p;
    last = p + size;

    while (q < last) {
        cp = ngx_utf8_decode(&q, last - q);
        fz_assert(q <= last);

        if (cp == 0xfffffffe) {
            break;   /* truncated sequence: decode does not advance */
        }
    }

    (void) ngx_utf8_length(p, size);

    dst = ngx_pnalloc(pool, size + 1);
    if (dst == NULL) {
        return;
    }

    /*
     * n counts characters, not bytes, and the copy stops at NUL: callers
     * (autoindex) pass NUL-terminated names, so this does too.
     */
    q = ngx_pnalloc(pool, size + 1);
    if (q == NULL) {
        return;
    }

    ngx_memcpy(q, p, size);
    q[size] = '\0';

    d = ngx_utf8_cpystrn(dst, q, size + 1, size);
    fz_assert(d >= dst && (size_t) (d - dst) <= size);
}


int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    u_char      *p;
    fz_ctx_t     ctx;
    ngx_uint_t   sel;

    if (size < 1) {
        return 0;
    }

    sel = data[0];
    data++;
    size--;

    if (fz_ctx_open(&ctx) != 0) {
        return 0;
    }

    p = fz_dup(data, size);

    fz_numbers(p, size);
    fz_base64(ctx.pool, p, size);
    fz_escape(ctx.pool, p, size, sel % (NGX_ESCAPE_MAIL_XTEXT + 1));
    fz_unescape(ctx.pool, p, size, sel % (NGX_UNESCAPE_REDIRECT + 1));
    fz_utf8(ctx.pool, p, size);

    fz_ctx_close(&ctx);
    free(p);

    return 0;
}
