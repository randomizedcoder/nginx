/*
 * HTTP/2 HPACK: the dynamic table (src/http/v2/ngx_http_v2_table.c) and
 * Huffman coding (src/http/ngx_http_huff_decode.c, huff_encode.c).
 *
 * The input is a header block. The harness walks it the way
 * ngx_http_v2_state_header_block() and ngx_http_v2_state_field_len() do,
 * and calls the exported functions:
 *   ngx_http_v2_get_indexed_header  indexed fields and indexed names
 *   ngx_http_v2_add_header          literals with incremental indexing
 *   ngx_http_v2_table_size          dynamic table size updates
 *   ngx_http_huff_decode            Huffman literals, in pieces
 *
 * nginx keeps the table in a 4096-byte ring. The harness also keeps a
 * plain RFC 7541 model of the table, and checks that every entry the model
 * has comes back from nginx with the same name and value, so wrap-around
 * and eviction bugs show up as an invariant failure.
 *
 * Each decoded literal is also Huffman encoded (as is and lowercased) and
 * decoded again, and must round-trip.
 *
 * Input: byte 0, bits 0-5: Huffman read size; 0 means the whole literal.
 * The rest is the header block.
 */

#include "fuzz_common.h"


#define FZ_TABLE_SIZE    4096
#define FZ_MAX_ENTRIES   (FZ_TABLE_SIZE / 32)
#define FZ_FIELD_LIMIT   8192       /* large_client_header_buffers size */


typedef struct {
    ngx_str_t                  name;
    ngx_str_t                  value;
} fz_entry_t;


/* RFC 7541 section 4: entries[0] is the newest. */
typedef struct {
    fz_entry_t                 entries[FZ_MAX_ENTRIES];
    ngx_uint_t                 n;
    size_t                     used;
    size_t                     size;

    /*
     * nginx sets up its table on the first insert, with size 4096, so a
     * size update before that is not kept. The model follows the RFC, so
     * after such an update nginx may know more entries than the model.
     */
    ngx_uint_t                 early_size;
    ngx_uint_t                 inserted;
} fz_model_t;


static size_t
fz_entry_size(ngx_str_t *name, ngx_str_t *value)
{
    return 32 + name->len + value->len;
}


static void
fz_model_evict(fz_model_t *m, size_t limit)
{
    while (m->used > limit) {
        m->n--;
        m->used -= fz_entry_size(&m->entries[m->n].name,
                                 &m->entries[m->n].value);
    }
}


static void
fz_model_add(fz_model_t *m, ngx_pool_t *pool, ngx_http_v2_header_t *h)
{
    size_t       size;
    fz_entry_t  *e;

    m->inserted = 1;

    size = fz_entry_size(&h->name, &h->value);

    if (size > m->size) {
        m->n = 0;
        m->used = 0;
        return;
    }

    fz_model_evict(m, m->size - size);

    fz_assert(m->n < FZ_MAX_ENTRIES);

    ngx_memmove(&m->entries[1], &m->entries[0], m->n * sizeof(fz_entry_t));

    e = &m->entries[0];

    e->name.len = h->name.len;
    e->name.data = ngx_pnalloc(pool, h->name.len + 1);
    e->value.len = h->value.len;
    e->value.data = ngx_pnalloc(pool, h->value.len + 1);

    if (e->name.data == NULL || e->value.data == NULL) {
        abort();
    }

    ngx_memcpy(e->name.data, h->name.data, h->name.len);
    ngx_memcpy(e->value.data, h->value.data, h->value.len);

    m->n++;
    m->used += size;
}


/* Every entry in the model must come back from nginx unchanged. */
static void
fz_model_check(fz_model_t *m, ngx_http_v2_connection_t *h2c)
{
    ngx_uint_t             i;
    ngx_http_v2_header_t  *h;

    h = &h2c->state.header;

    for (i = 0; i < m->n; i++) {
        fz_assert(ngx_http_v2_get_indexed_header(h2c, 62 + i, 0) == NGX_OK);

        fz_assert(h->name.len == m->entries[i].name.len);
        fz_assert(h->value.len == m->entries[i].value.len);
        fz_assert(ngx_memcmp(h->name.data, m->entries[i].name.data,
                             h->name.len) == 0);
        fz_assert(ngx_memcmp(h->value.data, m->entries[i].value.data,
                             h->value.len) == 0);
        fz_assert(h->name.data[h->name.len] == '\0');
        fz_assert(h->value.data[h->value.len] == '\0');
    }

    if (!m->early_size) {
        fz_assert(ngx_http_v2_get_indexed_header(h2c, 62 + m->n, 0)
                  == NGX_ERROR);
    }
}


/* ngx_http_v2_parse_int(), which is static in ngx_http_v2.c. */
static ngx_int_t
fz_parse_int(u_char **pos, u_char *end, ngx_uint_t prefix)
{
    u_char      *start, *p;
    ngx_uint_t   value, octet, shift;

    start = *pos;
    p = start;

    value = *p++ & prefix;

    if (value != prefix) {
        *pos = p;
        return value;
    }

    if (end - start > NGX_HTTP_V2_INT_OCTETS) {
        end = start + NGX_HTTP_V2_INT_OCTETS;
    }

    for (shift = 0; p != end; shift += 7) {
        octet = *p++;

        value += (octet & 0x7f) << shift;

        if (octet < 128) {
            *pos = p;
            return value;
        }
    }

    return NGX_ERROR;
}


static void
fz_huff_roundtrip(ngx_pool_t *pool, ngx_str_t *s)
{
    u_char      *enc, *dec, *d, state;
    size_t       hlen;
    ngx_uint_t   lower, i;

    if (s->len == 0) {
        return;
    }

    enc = ngx_pnalloc(pool, s->len);
    dec = ngx_pnalloc(pool, s->len + 1);
    if (enc == NULL || dec == NULL) {
        return;
    }

    for (lower = 0; lower < 2; lower++) {
        hlen = ngx_http_huff_encode(s->data, s->len, enc, lower);

        if (hlen == 0) {
            continue;           /* not shorter: sent raw */
        }

        fz_assert(hlen < s->len);

        state = 0;
        d = dec;

        fz_assert(ngx_http_huff_decode(&state, enc, hlen, &d, 1, &fz_log)
                  == NGX_OK);
        fz_assert((size_t) (d - dec) == s->len);

        for (i = 0; i < s->len; i++) {
            fz_assert(dec[i] == (lower ? ngx_tolower(s->data[i])
                                       : s->data[i]));
        }
    }
}


/*
 * A string literal, as ngx_http_v2_state_field_len() and
 * ngx_http_v2_state_field_huff() read it. Returns 0, or -1 on bad input.
 */
static int
fz_literal(ngx_pool_t *pool, u_char **pos, u_char *end, size_t step,
    ngx_str_t *out)
{
    u_char      *p, *dst, *d, state;
    size_t       len, alloc, n;
    ngx_int_t    rc;
    ngx_uint_t   huff;

    p = *pos;

    if (p == end) {
        return -1;
    }

    huff = *p >> 7;

    rc = fz_parse_int(&p, end, ngx_http_v2_prefix(7));
    if (rc < 0) {
        return -1;
    }

    len = rc;

    if (len > FZ_FIELD_LIMIT || len > (size_t) (end - p)) {
        return -1;
    }

    alloc = (huff ? len * 8 / 5 : len) + 1;

    dst = ngx_pnalloc(pool, alloc);
    if (dst == NULL) {
        return -1;
    }

    d = dst;

    if (huff) {
        state = 0;

        while (len) {
            n = (step == 0 || step > len) ? len : step;
            len -= n;

            if (ngx_http_huff_decode(&state, p, n, &d, len == 0, &fz_log)
                != NGX_OK)
            {
                return -1;
            }

            fz_assert(d >= dst && (size_t) (d - dst) < alloc);

            p += n;
        }

    } else {
        d = ngx_cpymem(d, p, len);
        p += len;
    }

    *d = '\0';

    out->data = dst;
    out->len = d - dst;

    *pos = p;

    fz_huff_roundtrip(pool, out);

    return 0;
}


int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    u_char                    *buf, *p, *end, ch;
    size_t                     step;
    fz_ctx_t                   ctx;
    ngx_int_t                  value;
    fz_model_t                *m;
    ngx_uint_t                 index, prefix;
    ngx_http_v2_header_t      *h;
    ngx_http_v2_connection_t  *h2c;

    if (size < 1) {
        return 0;
    }

    step = data[0] & 0x3f;
    data++;
    size--;

    if (fz_ctx_open(&ctx) != 0) {
        return 0;
    }

    buf = fz_dup(data, size);

    h2c = ngx_pcalloc(ctx.pool, sizeof(ngx_http_v2_connection_t));
    m = ngx_pcalloc(ctx.pool, sizeof(fz_model_t));
    if (h2c == NULL || m == NULL) {
        goto done;
    }

    h2c->connection = ctx.c;
    h2c->pool = ctx.pool;
    h2c->state.pool = ctx.pool;

    m->size = FZ_TABLE_SIZE;

    h = &h2c->state.header;

    p = buf;
    end = buf + size;

    while (p < end) {
        ch = *p;
        index = 0;

        if (ch >= (1 << 7)) {
            prefix = ngx_http_v2_prefix(7);     /* indexed field */

        } else if (ch >= (1 << 6)) {
            prefix = ngx_http_v2_prefix(6);     /* incremental indexing */
            index = 1;

        } else if (ch >= (1 << 5)) {
            prefix = ngx_http_v2_prefix(5);     /* table size update */

        } else {
            prefix = ngx_http_v2_prefix(4);     /* not indexed */
        }

        value = fz_parse_int(&p, end, prefix);
        if (value < 0) {
            break;
        }

        fz_assert(fz_within(p, buf, end));

        if (ch >= (1 << 7)) {
            if (ngx_http_v2_get_indexed_header(h2c, value, 0) != NGX_OK) {
                break;
            }

            fz_assert(h->name.data != NULL && h->value.data != NULL);
            continue;
        }

        if (prefix == ngx_http_v2_prefix(5)) {
            if (ngx_http_v2_table_size(h2c, value) != NGX_OK) {
                fz_assert((size_t) value > FZ_TABLE_SIZE);
                break;
            }

            fz_assert(h2c->hpack.size == (size_t) value);

            if (!m->inserted) {
                m->early_size = 1;
            }

            m->size = value;
            fz_model_evict(m, m->size);
            fz_model_check(m, h2c);
            continue;
        }

        if (value == 0) {
            if (fz_literal(ctx.pool, &p, end, step, &h->name) != 0
                || h->name.len == 0)
            {
                break;
            }

        } else if (ngx_http_v2_get_indexed_header(h2c, value, 1) != NGX_OK) {
            break;
        }

        if (fz_literal(ctx.pool, &p, end, step, &h->value) != 0) {
            break;
        }

        fz_assert(fz_within(p, buf, end));

        if (index) {
            if (ngx_http_v2_add_header(h2c, h) != NGX_OK) {
                break;
            }

            fz_model_add(m, ctx.pool, h);
            fz_model_check(m, h2c);
        }
    }

done:

    fz_ctx_close(&ctx);
    free(buf);

    return 0;
}
