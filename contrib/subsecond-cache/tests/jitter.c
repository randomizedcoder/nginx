
/*
 * Copyright (C) Dave Seddon
 */


/*
 * Problem 20: caches given the same millisecond lifetime at the same moment
 * all revalidate together.  cache_fine_jitter sends each response a
 * lifetime moved by a random amount within a percentage.  These tables
 * check the arithmetic and the rewriting of a Cache-Control line; the draw
 * is an argument, so every row is exact.
 */
#include <ngx_config.h>
#include <ngx_core.h>
#include <ngx_http.h>

#define LOWEST   0
#define MIDDLE   0x80000000
#define HIGHEST  0xffffffff
#define DOWN     0
#define BOTH     1
#define LARGEST  999999999999999


int
main(void)
{
    size_t       i, failed;
    int64_t      got;
    ngx_int_t    rc;
    ngx_log_t    log = { 0 };
    ngx_str_t    value;
    ngx_pool_t  *pool;
    u_char      *original;
    char         copy[256];

    struct {
        const char  *description;
        const char  *tags;
        int64_t      value;
        ngx_uint_t   percent, both;
        uint32_t     draw;
        int64_t      expected;
    } moved[] = {
        { "the middle draw leaves the value", "20:positive", 500, 10, BOTH,
          MIDDLE, 500 },
        { "a draw part of the way down", "20:positive", 1000, 20, DOWN,
          MIDDLE, 900 },
        { "lowest draw, both ways", "20:boundary", 500, 10, BOTH, LOWEST,
          450 },
        { "highest draw, both ways", "20:boundary", 500, 10, BOTH, HIGHEST,
          550 },
        { "lowest draw, down only", "20:boundary", 500, 10, DOWN, LOWEST,
          450 },
        { "highest draw, down only, is the value itself", "20:boundary", 500,
          10, DOWN, HIGHEST, 500 },
        { "largest percentage, lowest draw", "20:boundary", 500, 50, BOTH,
          LOWEST, 250 },
        { "largest percentage, highest draw", "20:boundary", 500, 50, BOTH,
          HIGHEST, 750 },
        { "a percentage above the largest is the largest", "20:boundary",
          500, 90, BOTH, LOWEST, 250 },
        { "smallest value with a range, lowest draw", "20:boundary", 10, 10,
          DOWN, LOWEST, 9 },
        { "percentage zero", "20:negative", 500, 0, BOTH, LOWEST, 500 },
        { "negative value is returned as it is", "20:negative", -5, 50, BOTH,
          LOWEST, -5 },
        { "value above the wire maximum is returned as it is", "20:negative",
          LARGEST + 1, 50, BOTH, LOWEST, LARGEST + 1 },
        { "a range that rounds to nothing leaves the value", "20:corner", 5,
          10, BOTH, LOWEST, 5 },
        { "zero stays zero", "20:corner", 0, 50, BOTH, HIGHEST, 0 },
        { "one stays one at the largest percentage", "20:corner", 1, 50,
          BOTH, LOWEST, 1 },
        { "the wire maximum is not exceeded", "20:corner", LARGEST, 50, BOTH,
          HIGHEST, LARGEST },
        { "the range is capped at 31 bits, lowest draw", "20:corner",
          100000000000000, 50, BOTH, LOWEST, 100000000000000 - 2147483647 },
        { "the range is capped at 31 bits, highest draw", "20:corner",
          100000000000000, 50, BOTH, HIGHEST, 100000000000000 + 2147483647 },
        { "a result may gain a digit", "20:corner", 99, 50, BOTH, HIGHEST,
          148 }
    };

    /* expected is the line sent; NULL when the line is to be left alone. */
    struct {
        const char  *description;
        const char  *tags;
        const char  *line;
        ngx_uint_t   percent, both;
        uint32_t     draw;
        const char  *expected;
    } lines[] = {
        { "the companion moves and the base does not", "20:positive",
          "max-age=0, max-age-ms=500", 10, DOWN, LOWEST,
          "max-age=0, max-age-ms=450" },
        { "one draw moves all four companions by the same fraction",
          "20:positive",
          "max-age=0, max-age-ms=500, s-maxage-ms=200, "
          "stale-while-revalidate=0, stale-while-revalidate-ms=1000, "
          "stale-if-error-ms=2000", 10, DOWN, LOWEST,
          "max-age=0, max-age-ms=450, s-maxage-ms=180, "
          "stale-while-revalidate=0, stale-while-revalidate-ms=900, "
          "stale-if-error-ms=1800" },
        { "both ways, highest draw, raises", "20:positive",
          "max-age=0, max-age-ms=500", 10, BOTH, HIGHEST,
          "max-age=0, max-age-ms=550" },
        { "a base directive alone", "20:negative", "max-age=1", 50, BOTH,
          LOWEST, NULL },
        { "base directives with large arguments", "20:negative",
          "max-age=600, stale-while-revalidate=600, s-maxage=600", 50, BOTH,
          LOWEST, NULL },
        { "a decimal argument", "20:negative", "max-age=0, max-age-ms=0.5",
          50, BOTH, LOWEST, NULL },
        { "a quoted argument", "20:negative",
          "max-age=0, max-age-ms=\"500\"", 50, BOTH, LOWEST, NULL },
        { "a signed argument", "20:negative", "max-age=0, max-age-ms=+500",
          50, BOTH, LOWEST, NULL },
        { "sixteen digits", "20:negative", "max-age-ms=1000000000000000", 50,
          BOTH, LOWEST, NULL },
        { "no argument", "20:negative", "max-age-ms, max-age-ms=", 50, BOTH,
          LOWEST, NULL },
        { "a longer name", "20:negative", "max-age-msx=500", 50, BOTH,
          LOWEST, NULL },
        { "a prefixed name", "20:negative", "x-max-age-ms=500", 50, BOTH,
          LOWEST, NULL },
        { "a request companion", "20:negative",
          "min-fresh-ms=500, max-stale-ms=500", 50, BOTH, LOWEST, NULL },
        { "a space before the equals sign", "20:negative", "max-age-ms =500",
          50, BOTH, LOWEST, NULL },
        { "a space after the equals sign", "20:negative", "max-age-ms= 500",
          50, BOTH, LOWEST, NULL },
        { "percentage zero", "20:negative", "max-age=0, max-age-ms=500", 0,
          BOTH, LOWEST, NULL },
        { "the draw that leaves every value", "20:negative",
          "max-age=0, max-age-ms=500", 10, DOWN, HIGHEST, NULL },
        { "an empty line", "20:negative", "", 50, BOTH, LOWEST, NULL },
        { "a name inside a quoted string", "20:corner",
          "ext=\"a, max-age-ms=500\"", 50, BOTH, LOWEST, NULL },
        { "a whole directive inside a quoted string", "20:corner",
          "ext=\"a, max-age-ms=500, b\"", 50, BOTH, LOWEST, NULL },
        { "an escaped quote does not end the string", "20:corner",
          "ext=\"a\\\", max-age-ms=500\"", 50, BOTH, LOWEST, NULL },
        { "a companion after a quoted string", "20:corner",
          "ext=\"a, b\", max-age-ms=500", 10, DOWN, LOWEST,
          "ext=\"a, b\", max-age-ms=450" },
        { "an unterminated quoted string leaves the whole line", "20:corner",
          "max-age-ms=500, ext=\"a", 10, DOWN, LOWEST, NULL },
        { "an upper-case name keeps its bytes", "20:corner",
          "MAX-AGE-MS=500", 10, DOWN, LOWEST, "MAX-AGE-MS=450" },
        { "the result gains a digit", "20:corner", "max-age-ms=99", 50, BOTH,
          HIGHEST, "max-age-ms=148" },
        { "every companion gains a digit", "20:corner",
          "max-age-ms=99,max-age-ms=99,max-age-ms=99,max-age-ms=99,"
          "max-age-ms=99", 50, BOTH, HIGHEST,
          "max-age-ms=148,max-age-ms=148,max-age-ms=148,max-age-ms=148,"
          "max-age-ms=148" },
        { "the result loses a digit", "20:corner", "max-age-ms=100,public",
          50, DOWN, LOWEST, "max-age-ms=50,public" },
        { "spacing and other directives are kept", "20:corner",
          "public ,max-age=0 ,\tmax-age-ms=500 ,immutable", 10, DOWN, LOWEST,
          "public ,max-age=0 ,\tmax-age-ms=450 ,immutable" },
        { "a repeated companion has each occurrence moved", "20:corner",
          "max-age-ms=500, max-age-ms=300", 10, DOWN, LOWEST,
          "max-age-ms=450, max-age-ms=270" },
        { "a malformed companion beside a good one", "20:corner",
          "max-age-ms=abc, s-maxage-ms=200", 10, DOWN, LOWEST,
          "max-age-ms=abc, s-maxage-ms=180" },
        { "leading zeros are not kept", "20:corner", "max-age-ms=0500", 10,
          DOWN, LOWEST, "max-age-ms=450" },
        { "fifteen digits is the longest argument", "20:boundary",
          "max-age-ms=100000000000000", 10, DOWN, MIDDLE,
          "max-age-ms=99998926258177" },
        { "the shortest line with a companion", "20:boundary",
          "max-age-ms=10", 10, DOWN, LOWEST, "max-age-ms=9" }
    };

    /* The age a response is sent with: only what is left can be taken. */

    struct {
        const char  *description;
        const char  *tags;
        int64_t      value, age;
        ngx_uint_t   percent, both;
        uint32_t     draw;
        int64_t      expected;
    } aged[] = {
        { "age zero lowers by a share of the whole", "20:positive",
          2000, 0, 10, DOWN, LOWEST, 1800 },
        { "half way through lowers by a share of the rest", "20:positive",
          2000, 1000, 10, DOWN, LOWEST, 1900 },
        { "both ways lowers by a share of the rest", "20:positive",
          2000, 1000, 10, BOTH, LOWEST, 1900 },
        { "both ways raises by a share of the whole", "20:positive",
          2000, 1000, 10, BOTH, HIGHEST, 2200 },
        { "age equal to the lifetime, lowering", "20:negative",
          2000, 2000, 10, DOWN, LOWEST, 2000 },
        { "age equal to the lifetime is not raised either", "20:negative",
          2000, 2000, 10, BOTH, HIGHEST, 2000 },
        { "age above the lifetime, lowering", "20:negative",
          2000, 5000, 10, DOWN, LOWEST, 2000 },
        { "age above the lifetime is not raised either", "20:negative",
          2000, 5000, 10, BOTH, HIGHEST, 2000 },
        { "one millisecond left cannot be lowered", "20:boundary",
          2000, 1999, 10, DOWN, LOWEST, 2000 },
        { "one millisecond left, both ways, lowest draw", "20:boundary",
          2000, 1999, 10, BOTH, LOWEST, 2000 },
        { "one millisecond left, both ways, is still raised", "20:boundary",
          2000, 1999, 10, BOTH, HIGHEST, 2200 },
        { "the rest just large enough to lose one millisecond",
          "20:boundary", 2000, 1990, 10, DOWN, LOWEST, 1999 },
        { "the rest one millisecond too small", "20:boundary",
          2000, 1991, 10, DOWN, LOWEST, 2000 },
        { "a negative age counts as none", "20:corner",
          2000, -5, 10, DOWN, LOWEST, 1800 },
        { "largest value, one millisecond left, lowering", "20:corner",
          LARGEST, LARGEST - 1, 50, DOWN, LOWEST, LARGEST },
        { "largest value, one millisecond left, raised and held",
          "20:corner", LARGEST, LARGEST - 1, 50, BOTH, HIGHEST, LARGEST }
    };

    struct {
        const char  *description;
        const char  *tags;
        const char  *line;
        int64_t      age;
        const char  *expected;      /* NULL: the line is left as it is */
    } aged_lines[] = {
        { "each lifetime loses a share of what it has left", "20:positive",
          "max-age-ms=2000, s-maxage-ms=4000", 1000,
          "max-age-ms=1900, s-maxage-ms=3700" },
        { "the age is past the only lifetime", "20:negative",
          "max-age=0, max-age-ms=500", 1000, NULL },
        { "the age is exactly the lifetime", "20:boundary",
          "max-age=1, max-age-ms=1000", 1000, NULL },
        { "a stale window is not reduced by the age", "20:corner",
          "max-age=0, max-age-ms=2000, stale-while-revalidate-ms=2000", 1000,
          "max-age=0, max-age-ms=1900, stale-while-revalidate-ms=1800" },
        { "past one lifetime and inside the other", "20:corner",
          "max-age-ms=500, s-maxage-ms=2000", 1000,
          "max-age-ms=500, s-maxage-ms=1900" },
        { "a stale response keeps its lifetime and its window still moves",
          "20:corner", "max-age-ms=500, stale-if-error-ms=1000", 700,
          "max-age-ms=500, stale-if-error-ms=900" }
    };

    static int64_t  ages[] = { 0, 1, 500, 1000, 1900, 1990, 1999 };
    size_t          n;
    uint64_t        draw;
    int64_t         floor;

    failed = 0;
    ngx_pagesize = 4096;

    for (i = 0; i < sizeof(aged) / sizeof(aged[0]); i++) {
        got = ngx_http_cache_fine_jitter(aged[i].value, aged[i].age,
                                         aged[i].percent, aged[i].both,
                                         aged[i].draw);
        if (got != aged[i].expected) {
            fprintf(stderr, "jitter age: %s failed\n", aged[i].description);
            failed++;
        }
    }

    for (i = 0; i < sizeof(aged_lines) / sizeof(aged_lines[0]); i++) {
        pool = ngx_create_pool(1024, &log);
        if (pool == NULL) {
            return 2;
        }

        strcpy(copy, aged_lines[i].line);
        value.data = (u_char *) copy;
        value.len = strlen(copy);

        rc = ngx_http_cache_fine_jitter_line(pool, &value, aged_lines[i].age,
                                             10, DOWN, LOWEST);

        if (aged_lines[i].expected == NULL
            ? rc != NGX_DECLINED
            : (rc != NGX_OK
               || value.len != strlen(aged_lines[i].expected)
               || memcmp(value.data, aged_lines[i].expected, value.len) != 0))
        {
            fprintf(stderr, "jitter age line: %s failed\n",
                    aged_lines[i].description);
            failed++;
        }

        ngx_destroy_pool(pool);
    }

    /* 20:corner  no draw gives a lifetime at or below its age */

    for (n = 0; n < sizeof(ages) / sizeof(ages[0]); n++) {
        floor = 2000 - (2000 - ages[n]) / 10;

        for (draw = 0; draw <= HIGHEST; draw += 0x00ffffff) {
            got = ngx_http_cache_fine_jitter(2000, ages[n], 10, DOWN,
                                             (uint32_t) draw);
            if (got <= ages[n] || got < floor || got > 2000) {
                fprintf(stderr, "jitter age: a draw lowering out of range "
                        "failed\n");
                failed++;
                break;
            }

            got = ngx_http_cache_fine_jitter(2000, ages[n], 10, BOTH,
                                             (uint32_t) draw);
            if (got <= ages[n] || got < floor || got > 2200) {
                fprintf(stderr, "jitter age: a draw both ways out of range "
                        "failed\n");
                failed++;
                break;
            }
        }
    }

    for (i = 0; i < sizeof(moved) / sizeof(moved[0]); i++) {
        got = ngx_http_cache_fine_jitter(moved[i].value, 0, moved[i].percent,
                                         moved[i].both, moved[i].draw);
        if (got != moved[i].expected) {
            fprintf(stderr, "jitter value: %s failed\n",
                    moved[i].description);
            failed++;
        }
    }

    for (i = 0; i < sizeof(lines) / sizeof(lines[0]); i++) {
        pool = ngx_create_pool(1024, &log);
        if (pool == NULL) {
            return 2;
        }

        /* The line given is a copy, to show that it is not written to. */
        strcpy(copy, lines[i].line);
        original = (u_char *) copy;
        value.data = original;
        value.len = strlen(copy);

        rc = ngx_http_cache_fine_jitter_line(pool, &value, 0,
                                             lines[i].percent, lines[i].both,
                                             lines[i].draw);

        if (strcmp(copy, lines[i].line) != 0) {
            fprintf(stderr, "jitter line: %s failed\n", lines[i].description);
            failed++;

        } else if (lines[i].expected == NULL) {
            if (rc != NGX_DECLINED || value.data != original
                || value.len != strlen(copy))
            {
                fprintf(stderr, "jitter line: %s failed\n",
                        lines[i].description);
                failed++;
            }

        } else if (rc != NGX_OK || value.data == original
                   || value.len != strlen(lines[i].expected)
                   || memcmp(value.data, lines[i].expected, value.len) != 0)
        {
            fprintf(stderr, "jitter line: %s failed\n", lines[i].description);
            failed++;
        }

        ngx_destroy_pool(pool);
    }

    printf("jitter: %d rows, %d failures\n",
           (int) (sizeof(moved) / sizeof(moved[0])
                  + sizeof(lines) / sizeof(lines[0])
                  + sizeof(aged) / sizeof(aged[0])
                  + sizeof(aged_lines) / sizeof(aged_lines[0]) + 1),
           (int) failed);

    return failed != 0;
}
