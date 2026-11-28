/*
 * Shared setup for the nginx libFuzzer harnesses.
 *
 * The harnesses link against every object of a normal nginx build (main()
 * renamed away), so they call the production parsers unchanged. Each input
 * gets a fresh pool, connection and request, freed before returning, so
 * LeakSanitizer sees per-input leaks.
 *
 * Logging goes to /dev/null at NGX_LOG_DEBUG_ALL: nothing is printed, but
 * every ngx_log_debug/ngx_log_error format in the parse paths is evaluated,
 * so a bad %V or length argument is caught by ASan.
 *
 * Inputs are copied into exactly-sized heap buffers so ASan flags any read
 * past the end, which libFuzzer's own buffer would not guarantee for
 * pointer-pair (pos/last) APIs.
 */

#ifndef NGX_FUZZ_COMMON_H
#define NGX_FUZZ_COMMON_H

#include <ngx_config.h>
#include <ngx_core.h>
#include <ngx_http.h>

#include <stdint.h>
#include <stdlib.h>
#include <string.h>


typedef struct {
    ngx_pool_t          *pool;
    ngx_connection_t    *c;
    ngx_http_request_t  *r;
} fz_ctx_t;


static ngx_open_file_t  fz_log_file;
static ngx_log_t        fz_log;


static void
fz_init(void)
{
    static int  done;
    ngx_uint_t  n;

    if (done) {
        return;
    }

    done = 1;

    ngx_pagesize = getpagesize();
    ngx_cacheline_size = NGX_CPU_CACHE_LINE;
    for (n = ngx_pagesize; n >>= 1; ngx_pagesize_shift++) { /* void */ }

    ngx_time_init();

    ngx_use_stderr = 0;

    fz_log_file.fd = open("/dev/null", O_WRONLY);
    fz_log.file = &fz_log_file;
    fz_log.log_level = getenv("FUZZ_QUIET_LOG") ? NGX_LOG_EMERG
                                                : NGX_LOG_DEBUG_ALL;
}


/* Abort so libFuzzer records the input: a parser broke an invariant. */
#define fz_assert(cond)                                                       \
    do {                                                                      \
        if (!(cond)) {                                                        \
            fprintf(stderr, "%s:%d: invariant failed: %s\n",                  \
                    __FILE__, __LINE__, #cond);                               \
            abort();                                                          \
        }                                                                     \
    } while (0)


static int
fz_ctx_open(fz_ctx_t *ctx)
{
    fz_init();

    ngx_memzero(ctx, sizeof(fz_ctx_t));

    ctx->pool = ngx_create_pool(1024, &fz_log);
    if (ctx->pool == NULL) {
        return -1;
    }

    ctx->c = ngx_pcalloc(ctx->pool, sizeof(ngx_connection_t));
    ctx->r = ngx_pcalloc(ctx->pool, sizeof(ngx_http_request_t));
    if (ctx->c == NULL || ctx->r == NULL) {
        ngx_destroy_pool(ctx->pool);
        return -1;
    }

    ctx->c->pool = ctx->pool;
    ctx->c->log = &fz_log;
    ctx->r->pool = ctx->pool;
    ctx->r->connection = ctx->c;

    return 0;
}


static void
fz_ctx_close(fz_ctx_t *ctx)
{
    ngx_destroy_pool(ctx->pool);
}


/* Exactly-sized heap copy; caller frees. Never returns NULL for size 0. */
static u_char *
fz_dup(const uint8_t *data, size_t size)
{
    u_char  *p;

    p = malloc(size ? size : 1);
    if (p == NULL) {
        abort();
    }

    if (size) {
        memcpy(p, data, size);
    }

    return p;
}


static void
fz_buf(ngx_buf_t *b, u_char *p, size_t size)
{
    ngx_memzero(b, sizeof(ngx_buf_t));
    b->start = b->pos = p;
    b->end = b->last = p + size;
    b->temporary = 1;
}


#define fz_within(p, start, end)  ((u_char *) (p) >= (start)                 \
                                   && (u_char *) (p) <= (end))


/*
 * Parse header lines from b the way ngx_http_process_request_headers and
 * the upstream modules do, checking the pointers each OK result hands back,
 * and chain the headers into a list for the multi-line helpers.
 */
static ngx_table_elt_t *
fz_parse_headers(fz_ctx_t *ctx, ngx_buf_t *b, ngx_uint_t allow_underscores)
{
    ngx_int_t            rc;
    ngx_table_elt_t     *h, *first, **last;
    ngx_http_request_t  *r;

    r = ctx->r;
    first = NULL;
    last = &first;

    for ( ;; ) {
        rc = ngx_http_parse_header_line(r, b, allow_underscores);

        if (rc == NGX_OK) {
            fz_assert(fz_within(r->header_name_start, b->start, b->last));
            fz_assert(r->header_name_start <= r->header_name_end);
            fz_assert(fz_within(r->header_name_end, b->start, b->last));
            fz_assert(r->header_start <= r->header_end);
            fz_assert(fz_within(r->header_end, b->start, b->last));
            fz_assert(r->lowcase_index <= NGX_HTTP_LC_HEADER_LEN);

            h = ngx_pcalloc(r->pool, sizeof(ngx_table_elt_t));
            if (h == NULL) {
                break;
            }

            h->key.data = r->header_name_start;
            h->key.len = r->header_name_end - r->header_name_start;
            h->value.data = r->header_start;
            h->value.len = r->header_end - r->header_start;
            h->lowcase_key = r->lowcase_header;
            h->hash = r->header_hash;

            *last = h;
            last = &h->next;
            continue;
        }

        /*
         * NGX_HTTP_PARSE_HEADER_DONE, NGX_AGAIN, or
         * NGX_HTTP_PARSE_INVALID_HEADER, on which nginx closes the request
         * with 400 (ignore_invalid_headers is handled inside the parser,
         * which then returns NGX_OK with r->invalid_header set).
         */
        break;
    }

    fz_assert(fz_within(b->pos, b->start, b->last));

    return first;
}

#endif /* NGX_FUZZ_COMMON_H */
