#include "pb.h"
#include <stdlib.h>
#include <string.h>

void pb_buf_init(pb_buf *b) { b->p = NULL; b->len = 0; b->cap = 0; }

void pb_buf_free(pb_buf *b) {
    free(b->p);
    b->p = NULL;
    b->len = b->cap = 0;
}

int pb_buf_append(pb_buf *b, const void *p, size_t n) {
    if (n == 0) return 0;
    if (b->len + n > b->cap) {
        size_t cap = b->cap ? b->cap : 256;
        while (cap < b->len + n) cap *= 2;
        uint8_t *np = (uint8_t *)realloc(b->p, cap);
        if (!np) return -1;
        b->p = np;
        b->cap = cap;
    }
    memcpy(b->p + b->len, p, n);
    b->len += n;
    return 0;
}

int pb_buf_append_varint(pb_buf *b, uint64_t v) {
    uint8_t tmp[10];
    int n = 0;
    do {
        uint8_t c = (uint8_t)(v & 0x7f);
        v >>= 7;
        if (v) c |= 0x80;
        tmp[n++] = c;
    } while (v);
    return pb_buf_append(b, tmp, (size_t)n);
}

static int rd_varint(const uint8_t *b, size_t len, size_t *pos, uint64_t *out) {
    uint64_t v = 0;
    int shift = 0;
    while (*pos < len && shift < 70) {
        uint8_t c = b[(*pos)++];
        v |= (uint64_t)(c & 0x7f) << shift;
        if (!(c & 0x80)) { *out = v; return 0; }
        shift += 7;
    }
    return -1;
}

static int skip_value(const uint8_t *b, size_t len, size_t *pos, uint8_t wire) {
    uint64_t v;
    switch (wire) {
        case 0:
            return rd_varint(b, len, pos, &v);
        case 1:
            if (len - *pos < 8) return -1;
            *pos += 8;
            return 0;
        case 2: {
            uint64_t l;
            if (rd_varint(b, len, pos, &l)) return -1;
            if (l > len - *pos) return -1;
            *pos += (size_t)l;
            return 0;
        }
        case 5:
            if (len - *pos < 4) return -1;
            *pos += 4;
            return 0;
        case 3: { /* 已废弃的 group，按其规则整段跳过 */
            int depth = 1;
            while (*pos < len && depth > 0) {
                uint64_t t2;
                if (rd_varint(b, len, pos, &t2)) return -1;
                uint8_t w2 = (uint8_t)(t2 & 7);
                if (w2 == 3) depth++;
                else if (w2 == 4) depth--;
                else if (skip_value(b, len, pos, w2)) return -1;
            }
            return depth == 0 ? 0 : -1;
        }
        default:
            return -1;
    }
}

int pb_parse(const uint8_t *buf, size_t len, pb_field **out, size_t *count) {
    pb_field *arr = NULL;
    size_t n = 0, cap = 0, pos = 0;

    while (pos < len) {
        size_t start = pos;
        uint64_t tag;
        if (rd_varint(buf, len, &pos, &tag)) goto fail;
        uint32_t no = (uint32_t)(tag >> 3);
        uint8_t wire = (uint8_t)(tag & 7);
        if (no == 0) goto fail;

        pb_field f;
        memset(&f, 0, sizeof(f));
        f.no = no;
        f.wire = wire;

        if (wire == 2) {
            uint64_t l;
            if (rd_varint(buf, len, &pos, &l)) goto fail;
            if (l > len - pos) goto fail;
            f.payload = buf + pos;
            f.plen = (size_t)l;
            pos += (size_t)l;
        } else if (wire == 0) {
            uint64_t v;
            if (rd_varint(buf, len, &pos, &v)) goto fail;
            f.varint = v;
            f.has_varint = 1;
        } else if (skip_value(buf, len, &pos, wire)) {
            goto fail;
        }

        f.raw = buf + start;
        f.rawlen = pos - start;

        if (n == cap) {
            size_t ncap = cap ? cap * 2 : 16;
            pb_field *na = (pb_field *)realloc(arr, ncap * sizeof(*arr));
            if (!na) goto fail;
            arr = na;
            cap = ncap;
        }
        arr[n++] = f;
    }
    *out = arr;
    *count = n;
    return 0;
fail:
    free(arr);
    return -1;
}

int pb_get_msg(const uint8_t *buf, size_t len, uint32_t no,
               const uint8_t **payload, size_t *plen) {
    pb_field *f = NULL;
    size_t n = 0;
    if (pb_parse(buf, len, &f, &n)) return -1;
    int ret = -1;
    for (size_t i = 0; i < n; i++) {
        if (f[i].no == no && f[i].wire == 2) {
            *payload = f[i].payload;
            *plen = f[i].plen;
            ret = 0;
            break;
        }
    }
    free(f);
    return ret;
}

int pb_str_equals(const uint8_t *buf, size_t len, uint32_t no, const char *s) {
    pb_field *f = NULL;
    size_t n = 0;
    if (pb_parse(buf, len, &f, &n)) return 0;
    int hit = 0;
    size_t sl = strlen(s);
    for (size_t i = 0; i < n; i++) {
        if (f[i].no != no) continue;
        if (f[i].wire != 2) break;
        if (f[i].plen == sl && (sl == 0 || memcmp(f[i].payload, s, sl) == 0)) hit = 1;
        break;
    }
    free(f);
    return hit;
}

int pb_count(const uint8_t *buf, size_t len, uint32_t no) {
    pb_field *f = NULL;
    size_t n = 0;
    if (pb_parse(buf, len, &f, &n)) return 0;
    int c = 0;
    for (size_t i = 0; i < n; i++) if (f[i].no == no) c++;
    free(f);
    return c;
}

int pb_has_varint_nonzero(const uint8_t *buf, size_t len, uint32_t no) {
    pb_field *f = NULL;
    size_t n = 0;
    if (pb_parse(buf, len, &f, &n)) return 0;
    int hit = 0;
    for (size_t i = 0; i < n; i++) {
        if (f[i].no != no) continue;
        if (f[i].wire == 0 && f[i].varint != 0) hit = 1;
        break;
    }
    free(f);
    return hit;
}

int pb_repeated_has_kv(const uint8_t *buf, size_t len, uint32_t listNo,
                       uint32_t keyNo, uint32_t valueNo,
                       const char *key, const char *value) {
    pb_field *f = NULL;
    size_t n = 0;
    if (pb_parse(buf, len, &f, &n)) return 0;
    int hit = 0;
    for (size_t i = 0; i < n && !hit; i++) {
        if (f[i].no != listNo || f[i].wire != 2) continue;
        if (pb_str_equals(f[i].payload, f[i].plen, keyNo, key) &&
            pb_str_equals(f[i].payload, f[i].plen, valueNo, value)) {
            hit = 1;
        }
    }
    free(f);
    return hit;
}

int pb_copy_without(const uint8_t *buf, size_t len, uint32_t drop_no, pb_buf *out) {
    pb_field *f = NULL;
    size_t n = 0;
    if (pb_parse(buf, len, &f, &n)) return -1;
    for (size_t i = 0; i < n; i++) {
        if (drop_no && f[i].no == drop_no) continue;
        if (pb_buf_append(out, f[i].raw, f[i].rawlen)) { free(f); return -1; }
    }
    free(f);
    return 0;
}

static int append_as_msg(pb_buf *out, uint32_t no, const uint8_t *pay, size_t plen) {
    if (pb_buf_append_varint(out, ((uint64_t)no << 3) | 2)) return -1;
    if (pb_buf_append_varint(out, plen)) return -1;
    return pb_buf_append(out, pay, plen);
}

int pb_replace_msg(const uint8_t *buf, size_t len, uint32_t no,
                   const uint8_t *pay, size_t plen, pb_buf *out) {
    pb_field *f = NULL;
    size_t n = 0;
    if (pb_parse(buf, len, &f, &n)) return -1;
    int done = 0;
    for (size_t i = 0; i < n; i++) {
        if (f[i].no == no && f[i].wire == 2) {
            if (!done) {
                if (append_as_msg(out, no, pay, plen)) { free(f); return -1; }
                done = 1;
            }
            continue;
        }
        if (pb_buf_append(out, f[i].raw, f[i].rawlen)) { free(f); return -1; }
    }
    free(f);
    if (!done && append_as_msg(out, no, pay, plen)) return -1;
    return 0;
}

int pb_map_field(const uint8_t *buf, size_t len, uint32_t no,
                 pb_map_fn fn, void *ctx, pb_buf *out) {
    pb_field *f = NULL;
    size_t n = 0;
    if (pb_parse(buf, len, &f, &n)) return -1;
    for (size_t i = 0; i < n; i++) {
        if (f[i].no != no || f[i].wire != 2) {
            if (pb_buf_append(out, f[i].raw, f[i].rawlen)) { free(f); return -1; }
            continue;
        }
        pb_buf nb;
        pb_buf_init(&nb);
        int drop = 0;
        fn(f[i].payload, f[i].plen, ctx, &nb, &drop);
        if (!drop) {
            if (append_as_msg(out, no, nb.p ? nb.p : (const uint8_t *)"", nb.len)) {
                pb_buf_free(&nb);
                free(f);
                return -1;
            }
        }
        pb_buf_free(&nb);
    }
    free(f);
    return 0;
}
