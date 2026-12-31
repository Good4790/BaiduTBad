#include "btb_proto.h"
#include <stdlib.h>
#include <string.h>

/* ---- 字段号常量（来自 tieba-proto.js 的 schema） ---- */
#define F_DATA              2
#define F_FORUM             2
#define F_THREAD_LIST       7
#define F_ACTIVITYHEAD      23
#define F_IS_AD             13
#define F_LIVE_FUSE_FORUM   116
#define F_PAGE_DATA         126
#define F_FEED_LIST         2
#define F_FEED              2
#define F_BUSINESS_INFO     5

#define F_BANNER_LIST       33   /* ForumInfo.banner_list */
#define F_BANNER_LIST_PB    12   /* PbPageDataRes.banner_list */
#define F_BANNER_LIST_TL    3    /* ThreadListDataRes.banner_list */
#define F_BANNER_LIST_PERS  9    /* PersonalizedDataRes.banner_list */
#define F_BANNER_LIST_ADBID 1    /* AdBidDataRes.banner_list */
#define F_BANNER_APP        1
#define F_PB_BANNER_AD      5
#define F_GOODS_INFO        30
#define F_LIVE_AD           38

#define F_POST_LIST         6
#define F_OUTER_ITEM        54
#define F_NOVEL_RECOM_CARD  67
#define F_FIRST_FLOOR       6
#define F_RECOM_ALA_INFO    55
#define F_LIVE_ANSWER       17
#define F_APP_LIST          10

#define F_VIDEO_INFO        79
#define F_ALA_INFO          113

typedef void (*msg_tf)(const uint8_t *pay, size_t plen, const btb_opts *o, pb_buf *out);

/* 若 parent 里存在 singular 消息字段 no，则用 tf 变换后回填；否则原样复制。 */
static void sub_or_copy(const uint8_t *parent, size_t plen, uint32_t no,
                        msg_tf tf, const btb_opts *o, pb_buf *out) {
    const uint8_t *p = NULL;
    size_t pl = 0;
    if (pb_get_msg(parent, plen, no, &p, &pl) != 0) {
        pb_copy_without(parent, plen, 0, out);
        return;
    }
    pb_buf nb;
    pb_buf_init(&nb);
    tf(p, pl, o, &nb);
    pb_replace_msg(parent, plen, no, nb.p, nb.len, out);
    pb_buf_free(&nb);
}

/* ---------------- 通用条目回调 ---------------- */

static void cb_strip_goods_info(const uint8_t *p, size_t pl, void *ctx,
                                pb_buf *out, int *drop) {
    (void)ctx; (void)drop;
    pb_copy_without(p, pl, F_GOODS_INFO, out);
}

static void cb_filter_thread(const uint8_t *p, size_t pl, void *ctx,
                             pb_buf *out, int *drop) {
    const btb_opts *o = (const btb_opts *)ctx;
    if (pb_count(p, pl, F_ALA_INFO) > 0) { *drop = 1; return; }          /* 直播帖 */
    if (o && o->filter_video_thread && pb_count(p, pl, F_VIDEO_INFO) > 0) {
        *drop = 1;                                                       /* 视频帖 */
        return;
    }
    pb_buf_append(out, p, pl);
}

static void cb_filter_feed(const uint8_t *p, size_t pl, void *ctx,
                           pb_buf *out, int *drop) {
    (void)ctx;
    const uint8_t *feed = NULL;
    size_t fl = 0;
    if (pb_get_msg(p, pl, F_FEED, &feed, &fl) == 0 &&
        pb_repeated_has_kv(feed, fl, F_BUSINESS_INFO, 1, 2, "is_live_card", "1")) {
        *drop = 1;                                                       /* 直播卡 */
        return;
    }
    pb_buf_append(out, p, pl);
}

static void cb_strip_post(const uint8_t *p, size_t pl, void *ctx,
                          pb_buf *out, int *drop) {
    (void)ctx; (void)drop;
    pb_buf a, b;
    pb_buf_init(&a);
    pb_buf_init(&b);
    pb_copy_without(p, pl, F_OUTER_ITEM, &a);
    pb_copy_without(a.p, a.len, F_NOVEL_RECOM_CARD, &b);
    pb_buf_append(out, b.p ? (const void *)b.p : (const void *)"", b.len);
    pb_buf_free(&a);
    pb_buf_free(&b);
}

/* ---------------- banner 相关 ---------------- */

static void tf_banner(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    (void)o;
    pb_map_field(p, pl, F_BANNER_APP, cb_strip_goods_info, NULL, out);
}

static void tf_pb_banner_ad(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    (void)o;
    pb_buf a, b;
    pb_buf_init(&a);
    pb_buf_init(&b);
    pb_copy_without(p, pl, F_GOODS_INFO, &a);
    pb_copy_without(a.p, a.len, F_LIVE_AD, &b);
    pb_buf_append(out, b.p ? (const void *)b.p : (const void *)"", b.len);
    pb_buf_free(&a);
    pb_buf_free(&b);
}

/* PbPage：banner_list(12) 里 app[] 清 goods_info，pb_banner_ad 清 goods_info/live_ad */
static void tf_pbpage_banner(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    pb_buf a, b;
    pb_buf_init(&a);
    pb_buf_init(&b);
    pb_map_field(p, pl, F_BANNER_APP, cb_strip_goods_info, NULL, &a);
    sub_or_copy(a.p, a.len, F_PB_BANNER_AD, tf_pb_banner_ad, o, &b);
    pb_buf_append(out, b.p ? (const void *)b.p : (const void *)"", b.len);
    pb_buf_free(&a);
    pb_buf_free(&b);
}

/* AdBid：banner_list(1)：app[] 清 goods_info，pb_banner_ad 整条删掉 */
static void tf_adbid_banner(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    (void)o;
    pb_buf a, b;
    pb_buf_init(&a);
    pb_buf_init(&b);
    pb_map_field(p, pl, F_BANNER_APP, cb_strip_goods_info, NULL, &a);
    pb_copy_without(a.p, a.len, F_PB_BANNER_AD, &b);
    pb_buf_append(out, b.p ? (const void *)b.p : (const void *)"", b.len);
    pb_buf_free(&a);
    pb_buf_free(&b);
}

/* ---------------- data 层 ---------------- */

static void tf_page_data(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    (void)o;
    pb_map_field(p, pl, F_FEED_LIST, cb_filter_feed, NULL, out);
}

static void tf_frs_forum(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    sub_or_copy(p, pl, F_BANNER_LIST, tf_banner, o, out);
}

static void tf_frs_data(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    pb_buf a, b, c, d, e;
    pb_buf_init(&a); pb_buf_init(&b); pb_buf_init(&c); pb_buf_init(&d); pb_buf_init(&e);

    sub_or_copy(p, pl, F_FORUM, tf_frs_forum, o, &a);            /* 吧头 banner */
    pb_map_field(a.p, a.len, F_THREAD_LIST, cb_filter_thread, (void *)o, &b);
    pb_copy_without(b.p, b.len, F_LIVE_FUSE_FORUM, &c);          /* 吧头直播 */

    const uint8_t *ah = NULL;
    size_t ahl = 0;
    if (pb_get_msg(c.p, c.len, F_ACTIVITYHEAD, &ah, &ahl) == 0 &&
        pb_has_varint_nonzero(ah, ahl, F_IS_AD)) {
        pb_copy_without(c.p, c.len, F_ACTIVITYHEAD, &d);         /* 吧内头图广告 */
    } else {
        pb_copy_without(c.p, c.len, 0, &d);
    }

    sub_or_copy(d.p, d.len, F_PAGE_DATA, tf_page_data, o, &e);   /* feed 直播卡 */

    pb_buf_append(out, e.p ? (const void *)e.p : (const void *)"", e.len);
    pb_buf_free(&a); pb_buf_free(&b); pb_buf_free(&c);
    pb_buf_free(&d); pb_buf_free(&e);
}

static void tf_feedad_data(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    (void)o;
    pb_buf a, b, c, d;
    pb_buf_init(&a); pb_buf_init(&b); pb_buf_init(&c); pb_buf_init(&d);
    pb_map_field(p, pl, 1, cb_strip_goods_info, NULL, &a);   /* recom */
    pb_map_field(a.p, a.len, 2, cb_strip_goods_info, NULL, &b); /* frs */
    pb_map_field(b.p, b.len, 3, cb_strip_goods_info, NULL, &c); /* pb_banner */
    pb_map_field(c.p, c.len, 4, cb_strip_goods_info, NULL, &d); /* pb_comment */
    pb_buf_append(out, d.p ? (const void *)d.p : (const void *)"", d.len);
    pb_buf_free(&a); pb_buf_free(&b); pb_buf_free(&c); pb_buf_free(&d);
}

static void tf_adbid_data(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    sub_or_copy(p, pl, F_BANNER_LIST_ADBID, tf_adbid_banner, o, out);
}

static void tf_pbpage_data(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    pb_buf a, b, c;
    pb_buf_init(&a); pb_buf_init(&b); pb_buf_init(&c);
    sub_or_copy(p, pl, F_BANNER_LIST_PB, tf_pbpage_banner, o, &a);
    pb_copy_without(a.p, a.len, F_RECOM_ALA_INFO, &b);   /* 详情页直播推荐 */
    pb_map_field(b.p, b.len, F_POST_LIST, cb_strip_post, NULL, &c);
    pb_buf_append(out, c.p ? (const void *)c.p : (const void *)"", c.len);
    pb_buf_free(&a); pb_buf_free(&b); pb_buf_free(&c);
}

static void tf_first_floor(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    (void)o;
    pb_copy_without(p, pl, F_NOVEL_RECOM_CARD, out);     /* 小说推荐卡 */
}

static void tf_pblist_data(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    sub_or_copy(p, pl, F_FIRST_FLOOR, tf_first_floor, o, out);
}

static void tf_pers_data(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    pb_buf a, b, c;
    pb_buf_init(&a); pb_buf_init(&b); pb_buf_init(&c);
    sub_or_copy(p, pl, F_BANNER_LIST_PERS, tf_banner, o, &a);
    pb_map_field(a.p, a.len, 2, cb_filter_thread, (void *)o, &b);
    pb_copy_without(b.p, b.len, F_LIVE_ANSWER, &c);      /* 推荐页上方 banner */
    pb_buf_append(out, c.p ? (const void *)c.p : (const void *)"", c.len);
    pb_buf_free(&a); pb_buf_free(&b); pb_buf_free(&c);
}

static void tf_threadlist_data(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    sub_or_copy(p, pl, F_BANNER_LIST_TL, tf_banner, o, out);
}

static void tf_generaltab_data(const uint8_t *p, size_t pl, const btb_opts *o, pb_buf *out) {
    (void)o;
    pb_map_field(p, pl, F_APP_LIST, cb_strip_goods_info, NULL, out);
}

/* ---------------- 类型自检 ---------------- */
/* 响应体和预期消息类型对不上时宁可不改，避免把无关接口改坏。 */
static int looks_like(btb_proto_kind kind, const uint8_t *d, size_t dl) {
    switch (kind) {
        case BTB_PROTO_FRS_PAGE:
            return pb_count(d, dl, F_THREAD_LIST) > 0 || pb_count(d, dl, F_PAGE_DATA) > 0 ||
                   pb_count(d, dl, F_FORUM) > 0;
        case BTB_PROTO_GET_FEED_AD:
            return pb_count(d, dl, 1) + pb_count(d, dl, 2) +
                   pb_count(d, dl, 3) + pb_count(d, dl, 4) > 0;
        case BTB_PROTO_AD_BID:
            return pb_count(d, dl, F_BANNER_LIST_ADBID) > 0;
        case BTB_PROTO_PB_PAGE_OLD:
            return pb_count(d, dl, F_POST_LIST) > 0 || pb_count(d, dl, F_BANNER_LIST_PB) > 0;
        case BTB_PROTO_PB_PAGE_LIST:
            return pb_count(d, dl, F_FIRST_FLOOR) > 0;
        case BTB_PROTO_PERSONALIZED:
            return pb_count(d, dl, 2) > 0 || pb_count(d, dl, F_LIVE_ANSWER) > 0 ||
                   pb_count(d, dl, F_BANNER_LIST_PERS) > 0;
        case BTB_PROTO_THREAD_LIST:
            return pb_count(d, dl, F_BANNER_LIST_TL) > 0;
        case BTB_PROTO_GENERAL_TAB:
            return pb_count(d, dl, F_APP_LIST) > 0;
    }
    return 0;
}

int btb_proto_rewrite(btb_proto_kind kind, const uint8_t *in, size_t len,
                      const btb_opts *o, pb_buf *out) {
    const uint8_t *data = NULL;
    size_t dl = 0;
    if (!in || len == 0) return -1;
    if (pb_get_msg(in, len, F_DATA, &data, &dl) != 0) return -1;
    if (!looks_like(kind, data, dl)) return -1;

    pb_buf d;
    pb_buf_init(&d);

    switch (kind) {
        case BTB_PROTO_FRS_PAGE:      tf_frs_data(data, dl, o, &d);        break;
        case BTB_PROTO_GET_FEED_AD:   tf_feedad_data(data, dl, o, &d);     break;
        case BTB_PROTO_AD_BID:        tf_adbid_data(data, dl, o, &d);      break;
        case BTB_PROTO_PB_PAGE_OLD:   tf_pbpage_data(data, dl, o, &d);     break;
        case BTB_PROTO_PB_PAGE_LIST:  tf_pblist_data(data, dl, o, &d);     break;
        case BTB_PROTO_PERSONALIZED:  tf_pers_data(data, dl, o, &d);       break;
        case BTB_PROTO_THREAD_LIST:   tf_threadlist_data(data, dl, o, &d); break;
        case BTB_PROTO_GENERAL_TAB:   tf_generaltab_data(data, dl, o, &d); break;
        default:
            pb_buf_free(&d);
            return -1;
    }

    int rc = pb_replace_msg(in, len, F_DATA, d.p, d.len, out);
    pb_buf_free(&d);
    return rc;
}
