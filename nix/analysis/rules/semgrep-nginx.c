/*
 * Test cases for semgrep-nginx.yaml, run with `semgrep --test`.
 *
 * Each case is one function. "ruleid:" marks a line the rule must report,
 * "ok:" a line it must not. Not compiled; it only has to parse.
 */


/* ngx-alloc-unchecked */

void
alloc_unchecked_positive(ngx_pool_t *pool)
{
    u_char  *p;

    // ruleid: ngx-alloc-unchecked
    p = ngx_pnalloc(pool, 10);
    p[0] = 'a';
}

void
alloc_unchecked_checked(ngx_pool_t *pool)
{
    u_char  *p;

    // ok: ngx-alloc-unchecked
    p = ngx_pnalloc(pool, 10);
    if (p == NULL) {
        return;
    }
    p[0] = 'a';
}

void *
alloc_unchecked_returned(ngx_pool_t *pool)
{
    u_char  *p;

    // ok: ngx-alloc-unchecked
    p = ngx_pnalloc(pool, 10);
    return p;
}

ngx_int_t
alloc_unchecked_after_label(ngx_pool_t *pool, ngx_uint_t n)
{
    u_char  *p;

    if (n) {
        goto found;
    }

    return NGX_OK;

found:

    // ok: ngx-alloc-unchecked
    p = ngx_pnalloc(pool, n);
    if (p == NULL) {
        return NGX_ERROR;
    }

    return NGX_OK;
}

ngx_int_t
alloc_unchecked_checked_after_branch(ngx_pool_t *pool, u_char *node)
{
    if (node == NULL) {
        // ok: ngx-alloc-unchecked
        node = ngx_slab_alloc_locked(pool, 10);
    }

    if (node == NULL) {
        return NGX_ERROR;
    }

    return NGX_OK;
}

void
alloc_unchecked_preallocated(ngx_conf_t *conf)
{
    ngx_str_t  *sn;

    if (conf->server_names.nelts == 0) {
        // ok: ngx-alloc-unchecked
        sn = ngx_array_push(&conf->server_names);
        sn->len = 0;
    }
}


/* ngx-str-data-as-cstring */

ngx_int_t
str_data_positive(ngx_http_request_t *r)
{
    // ruleid: ngx-str-data-as-cstring
    return ngx_strcmp(r->uri.data, "/") == 0;
}

ngx_int_t
str_data_positive_two_args(ngx_str_t *a, ngx_str_t *b)
{
    /* one finding for the call, not one per argument */
    // ruleid: ngx-str-data-as-cstring
    return ngx_strcmp(a->data, b->data);
}

ngx_int_t
str_data_directive_arg(ngx_conf_t *cf)
{
    ngx_str_t  *value;

    value = cf->args->elts;

    // ok: ngx-str-data-as-cstring
    return ngx_strcmp(value[1].data, "on") == 0;
}

ngx_int_t
str_data_offset_from_arg(ngx_conf_t *cf)
{
    ngx_str_t   name, *value;

    value = cf->args->elts;
    name.data = value[1].data + 5;

    // ok: ngx-str-data-as-cstring
    return ngx_strchr(name.data, ':') != NULL;
}

ngx_int_t
str_data_pointer_to_arg(ngx_conf_t *cf)
{
    ngx_str_t  *value, *net;

    value = cf->args->elts;
    net = &value[1];

    // ok: ngx-str-data-as-cstring
    return ngx_strcmp(net->data, "255.255.255.255") == 0;
}


/* ngx-sprintf-percent-s */

u_char *
sprintf_positive(u_char *buf, ngx_str_t *name)
{
    // ruleid: ngx-sprintf-percent-s
    return ngx_sprintf(buf, "name: %s", name->data);
}

u_char *
sprintf_literal(u_char *buf, ngx_uint_t app)
{
    // ok: ngx-sprintf-percent-s
    return ngx_sprintf(buf, "%s", app ? " app" : "");
}

u_char *
sprintf_percent_v(u_char *buf, ngx_str_t *name)
{
    // ok: ngx-sprintf-percent-s
    return ngx_sprintf(buf, "name: %V", name);
}


/* ngx-alloc-size-multiplication */

void *
alloc_mult_positive(ngx_pool_t *pool, size_t n, size_t size)
{
    // ruleid: ngx-alloc-size-multiplication
    return ngx_palloc(pool, n * size);
}

void *
alloc_mult_sizeof(ngx_pool_t *pool, size_t n)
{
    // ok: ngx-alloc-size-multiplication
    return ngx_palloc(pool, n * sizeof(ngx_str_t));
}

void *
alloc_mult_constants(ngx_pool_t *pool)
{
    // ok: ngx-alloc-size-multiplication
    return ngx_palloc(pool, NGX_HTTP_V3_VARLEN_INT_LEN * 2);
}

static void *
alloc_mult_zlib(void *opaque, u_int items, u_int size)
{
    ngx_pool_t  *pool = opaque;

    // ok: ngx-alloc-size-multiplication
    return ngx_palloc(pool, items * size);
}


/* ngx-memcpy-len-from-input */

void
memcpy_len_positive(u_char *dst, ngx_str_t *src, ngx_str_t *len)
{
    // ruleid: ngx-memcpy-len-from-input
    ngx_memcpy(dst, src->data, len->len);
}

ngx_int_t
memcpy_len_sized(ngx_pool_t *pool, ngx_str_t *arg, ngx_mail_session_t *s)
{
    s->login.len = arg[0].len;
    s->login.data = ngx_pnalloc(pool, s->login.len);
    if (s->login.data == NULL) {
        return NGX_ERROR;
    }

    // ok: ngx-memcpy-len-from-input
    ngx_memcpy(s->login.data, arg[0].data, s->login.len);

    return NGX_OK;
}


/* libc-unsafe-string */

void
libc_unsafe_positive(char *dst, char *src)
{
    // ruleid: libc-unsafe-string
    strcpy(dst, src);
}

void
libc_unsafe_bounded(u_char *dst, u_char *src, size_t n)
{
    // ok: libc-unsafe-string
    ngx_cpystrn(dst, src, n);
}
