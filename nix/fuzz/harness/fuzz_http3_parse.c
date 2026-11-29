/*
 * HTTP/3 and QPACK parsers (src/http/v3/ngx_http_v3_parse.c), driven the
 * way ngx_http_v3_request.c and ngx_http_v3_uni.c drive them.
 *
 * gcc -fanalyzer reports 8 possible infinite loops in these state
 * machines. Each call here must make progress or return, and libFuzzer's
 * -timeout catches a loop that never ends.
 *
 * Input: byte 0 is the option byte.
 *   bits 0-1  mode
 *             0  request stream: HEADERS frame (field section)
 *             1  request stream: body frames (ngx_http_v3_parse_data)
 *             2  unidirectional stream (control, encoder, decoder, ...)
 *             3  encoder stream, then a request stream that can refer to
 *                the dynamic table: byte 1 is the encoder stream length
 *   bits 2-7  read size; 0 means the whole input in one read
 *
 * The fake session has one parent QUIC connection and one sink stream for
 * each server stream (control, encoder, decoder). The sinks discard what
 * the parser sends, so no real QUIC code runs.
 */

#include "fuzz_common.h"


/* Same layout as the private type in ngx_http_v3_uni.c. */
typedef struct {
    ngx_http_v3_parse_uni_t         parse;
    ngx_int_t                       index;
} fz_uni_stream_t;


typedef struct {
    ngx_connection_t               *pc;
    ngx_http_v3_session_t          *h3c;
    ngx_connection_t               *sink;
} fz_h3_t;


static ngx_http_core_srv_conf_t  fz_cscf;
static ngx_http_v3_srv_conf_t    fz_h3scf;
static void                     *fz_srv_conf[2];
static ngx_http_conf_ctx_t       fz_conf_ctx;


static ssize_t
fz_sink_send(ngx_connection_t *c, u_char *buf, size_t size)
{
    return size;
}


static void
fz_h3_init(void)
{
    static int  done;

    if (done) {
        return;
    }

    done = 1;

    /* nginx sets these in ngx_count_modules(); no other module is used */
    ngx_http_core_module.ctx_index = 0;
    ngx_http_v3_module.ctx_index = 1;

    fz_cscf.large_client_header_buffers.num = 4;
    fz_cscf.large_client_header_buffers.size = 8192;

    fz_h3scf.enable = 1;
    fz_h3scf.max_table_capacity = NGX_HTTP_V3_MAX_TABLE_CAPACITY;
    fz_h3scf.max_blocked_streams = 16;
    fz_h3scf.max_concurrent_streams = 128;

    fz_srv_conf[0] = &fz_cscf;
    fz_srv_conf[1] = &fz_h3scf;
    fz_conf_ctx.srv_conf = fz_srv_conf;
}


static int
fz_h3_open(fz_ctx_t *ctx, fz_h3_t *h3)
{
    ngx_uint_t              i;
    ngx_http_connection_t  *hc;

    fz_h3_init();

    h3->pc = ngx_pcalloc(ctx->pool, sizeof(ngx_connection_t));
    h3->h3c = ngx_pcalloc(ctx->pool, sizeof(ngx_http_v3_session_t));
    h3->sink = ngx_pcalloc(ctx->pool, sizeof(ngx_connection_t));
    hc = ngx_pcalloc(ctx->pool, sizeof(ngx_http_connection_t));

    if (h3->pc == NULL || h3->h3c == NULL || h3->sink == NULL || hc == NULL) {
        return -1;
    }

    hc->conf_ctx = &fz_conf_ctx;

    h3->pc->pool = ctx->pool;
    h3->pc->log = &fz_log;
    h3->pc->data = h3->h3c;

    h3->sink->pool = ctx->pool;
    h3->sink->log = &fz_log;
    h3->sink->send = fz_sink_send;

    /* as ngx_http_v3_init_session() does */

    h3->h3c->http_connection = hc;
    ngx_queue_init(&h3->h3c->blocked);

    h3->h3c->table.send_insert_count.log = &fz_log;
    h3->h3c->table.send_insert_count.data = h3->pc;
    h3->h3c->table.send_insert_count.handler =
                                          ngx_http_v3_inc_insert_count_handler;

    for (i = NGX_HTTP_V3_STREAM_SERVER_CONTROL;
         i < NGX_HTTP_V3_MAX_KNOWN_STREAM;
         i += 2)
    {
        h3->h3c->known_streams[i] = h3->sink;
    }

    ngx_queue_init(&ngx_posted_events);

    return 0;
}


static void
fz_h3_close(fz_h3_t *h3)
{
    ngx_queue_init(&ngx_posted_events);
    ngx_http_v3_cleanup_table(h3->h3c);
}


/* Run posted events, as the event loop would between reads. */
static void
fz_h3_posted(void)
{
    ngx_queue_t  *q;
    ngx_event_t  *ev;

    while (!ngx_queue_empty(&ngx_posted_events)) {
        q = ngx_queue_head(&ngx_posted_events);
        ev = ngx_queue_data(q, ngx_event_t, queue);

        ngx_delete_posted_event(ev);

        if (ev->handler) {
            ev->handler(ev);
        }
    }
}


static ngx_connection_t *
fz_h3_stream(fz_ctx_t *ctx, fz_h3_t *h3, uint64_t id)
{
    ngx_connection_t   *c;
    ngx_quic_stream_t  *qs;

    c = ngx_pcalloc(ctx->pool, sizeof(ngx_connection_t));
    qs = ngx_pcalloc(ctx->pool, sizeof(ngx_quic_stream_t));
    if (c == NULL || qs == NULL) {
        return NULL;
    }

    c->read = ngx_pcalloc(ctx->pool, sizeof(ngx_event_t));
    if (c->read == NULL) {
        return NULL;
    }

    c->read->data = c;
    c->read->log = &fz_log;

    qs->parent = h3->pc;
    qs->connection = c;
    qs->id = id;

    c->quic = qs;
    c->pool = ctx->pool;
    c->log = &fz_log;

    return c;
}


static size_t
fz_chunk(size_t left, size_t step)
{
    return (step == 0 || step > left) ? left : step;
}


/*
 * Request stream headers, as ngx_http_v3_process_request(): call the
 * parser again on NGX_OK (one field line done) and on NGX_AGAIN with the
 * next read. Returns the last result.
 */
static ngx_int_t
fz_h3_headers(ngx_connection_t *c, u_char *p, size_t size, size_t step)
{
    u_char                       *last, *pos;
    ngx_buf_t                     b;
    ngx_int_t                     rc;
    ngx_http_v3_parse_headers_t   st;

    ngx_memzero(&st, sizeof(st));
    last = p + size;
    rc = NGX_AGAIN;

    while (p < last) {
        fz_buf(&b, p, fz_chunk(last - p, step));

        for ( ;; ) {
            pos = b.pos;
            rc = ngx_http_v3_parse_headers(c, &st, &b);

            fz_assert(fz_within(b.pos, b.start, b.last));
            fz_assert(b.pos >= pos);

            if (rc == NGX_OK) {
                fz_assert(st.field_rep.field.name.len == 0
                          || st.field_rep.field.name.data != NULL);
                fz_assert(st.field_rep.field.value.len == 0
                          || st.field_rep.field.value.data != NULL);
                continue;
            }

            break;
        }

        if (rc != NGX_AGAIN) {
            return rc;
        }

        /* NGX_AGAIN: the parser must have used the whole read */
        fz_assert(b.pos == b.last);

        p = b.last;
    }

    return rc;
}


/* Request body, as ngx_http_v3_do_read_client_request_body(). */
static void
fz_h3_data(ngx_connection_t *c, u_char *p, size_t size, size_t step)
{
    u_char                    *last, *pos;
    size_t                     n;
    ngx_buf_t                  b;
    ngx_int_t                  rc;
    ngx_http_v3_parse_data_t   st;

    ngx_memzero(&st, sizeof(st));
    last = p + size;

    while (p < last) {
        fz_buf(&b, p, fz_chunk(last - p, step));

        while (b.pos < b.last) {

            if (st.length == 0) {
                pos = b.pos;
                rc = ngx_http_v3_parse_data(c, &st, &b);

                fz_assert(fz_within(b.pos, b.start, b.last));
                fz_assert(b.pos >= pos);

                if (rc == NGX_AGAIN) {
                    fz_assert(b.pos == b.last);
                    continue;
                }

                if (rc != NGX_OK) {
                    return;     /* NGX_DONE (trailers) or an error */
                }

                fz_assert(b.pos > pos);
                continue;
            }

            /* DATA payload */

            n = ngx_min((uint64_t) (b.last - b.pos), st.length);
            b.pos += n;
            st.length -= n;
        }

        p = b.last;
    }
}


/* Unidirectional stream, as ngx_http_v3_uni_read_handler(). */
static ngx_int_t
fz_h3_uni(ngx_connection_t *c, u_char *p, size_t size, size_t step)
{
    u_char           *last;
    ngx_buf_t         b;
    ngx_int_t         rc;
    fz_uni_stream_t   us;

    ngx_memzero(&us, sizeof(us));
    us.index = -1;
    c->data = &us;

    last = p + size;
    rc = NGX_AGAIN;

    while (p < last) {
        fz_buf(&b, p, fz_chunk(last - p, step));

        rc = ngx_http_v3_parse_uni(c, &us.parse, &b);

        fz_assert(fz_within(b.pos, b.start, b.last));

        if (rc != NGX_AGAIN) {
            break;
        }

        fz_assert(b.pos == b.last);

        fz_h3_posted();

        p = b.last;
    }

    c->data = NULL;

    return rc;
}


int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    u_char            *p, *q;
    size_t             step, enc;
    fz_h3_t            h3;
    fz_ctx_t           ctx;
    ngx_uint_t         mode;
    ngx_connection_t  *c, *uc;

    if (size < 1) {
        return 0;
    }

    mode = data[0] & 3;
    step = data[0] >> 2;
    data++;
    size--;

    if (fz_ctx_open(&ctx) != 0) {
        return 0;
    }

    p = fz_dup(data, size);

    if (fz_h3_open(&ctx, &h3) != 0) {
        goto done;
    }

    /* client-initiated: request stream 0, unidirectional stream 2 */

    c = fz_h3_stream(&ctx, &h3, 0);
    uc = fz_h3_stream(&ctx, &h3, 2);
    if (c == NULL || uc == NULL) {
        goto close;
    }

    switch (mode) {

    case 0:
        (void) fz_h3_headers(c, p, size, step);
        break;

    case 1:
        fz_h3_data(c, p, size, step);
        break;

    case 2:
        (void) fz_h3_uni(uc, p, size, step);
        break;

    default: /* 3 */

        if (size < 1) {
            break;
        }

        q = p + 1;
        enc = ngx_min((size_t) p[0], size - 1);

        (void) fz_h3_uni(uc, q, enc, step);
        fz_h3_posted();

        (void) fz_h3_headers(c, q + enc, size - 1 - enc, step);
        fz_h3_posted();
    }

close:

    fz_h3_close(&h3);

done:

    fz_ctx_close(&ctx);
    free(p);

    return 0;
}
