/*
 * Client request: request line, URI normalisation, arguments, headers,
 * cookies, and the unsafe-URI check used by SSI and X-Accel-Redirect.
 *
 * Mirrors ngx_http_process_request_line / ngx_http_process_request_uri /
 * ngx_http_process_request_headers without the event loop.
 *
 * Input: byte 0 selects options (bit 0 merge_slashes, bit 1
 * allow_underscores); the rest is the request as read from the socket.
 */

#include "fuzz_common.h"


static void
fz_request_uri(fz_ctx_t *ctx, ngx_uint_t merge_slashes)
{
    size_t               alloc;
    ngx_str_t            uri, args, value;
    ngx_uint_t           flags;
    ngx_http_request_t  *r;

    r = ctx->r;

    if (r->args_start) {
        r->uri.len = r->args_start - 1 - r->uri_start;
    } else {
        r->uri.len = r->uri_end - r->uri_start;
    }

    if (r->complex_uri || r->quoted_uri || r->empty_path_in_uri) {

        if (r->empty_path_in_uri) {
            r->uri.len++;
        }

        alloc = r->uri.len;

        r->uri.data = ngx_pnalloc(r->pool, alloc);
        if (r->uri.data == NULL) {
            return;
        }

        if (ngx_http_parse_complex_uri(r, merge_slashes) != NGX_OK) {
            return;
        }

        fz_assert(r->uri.len <= alloc);

    } else {
        r->uri.data = r->uri_start;
    }

    if (r->args_start && r->uri_end > r->args_start) {
        r->args.len = r->uri_end - r->args_start;
        r->args.data = r->args_start;
    }

    (void) ngx_http_arg(r, (u_char *) "a", 1, &value);
    (void) ngx_http_arg(r, (u_char *) "long_argument_name", 18, &value);

    uri = r->uri;
    args.len = 0;
    args.data = NULL;
    ngx_http_split_args(r, &uri, &args);

    flags = NGX_HTTP_LOG_UNSAFE;
    (void) ngx_http_parse_unsafe_uri(r, &uri, &args, &flags);
}


int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    u_char           *p;
    ngx_int_t         rc;
    ngx_buf_t         b;
    ngx_str_t         name, value;
    fz_ctx_t          ctx;
    ngx_uint_t        opts;
    ngx_table_elt_t  *headers;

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
    fz_buf(&b, p, size);

    rc = ngx_http_parse_request_line(ctx.r, &b);

    if (rc == NGX_OK) {
        fz_assert(fz_within(ctx.r->request_end, p, p + size));
        fz_assert(ctx.r->uri_start <= ctx.r->uri_end);
        fz_assert(fz_within(ctx.r->uri_end, p, p + size));

        fz_request_uri(&ctx, opts & 1);

        headers = fz_parse_headers(&ctx, &b, opts & 2);

        ngx_str_set(&name, "c");
        (void) ngx_http_parse_cookie_lines(ctx.r, headers, &name, &value);
        ngx_str_set(&name, "x");
        (void) ngx_http_parse_multi_header_lines(ctx.r, headers, &name,
                                                 &value);
    }

    fz_ctx_close(&ctx);
    free(p);

    return 0;
}
