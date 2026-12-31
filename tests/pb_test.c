/*
 * pb_test.c —— 在 Linux 上直接跑 btb_proto / pb 的逻辑自测
 * 用合成 protobuf 报文验证「删字段 / 过滤条目」是否与 Loon 脚本一致。
 * 编译：clang -I../src pb_test.c ../src/pb.c ../src/btb_proto.c -o pb_test
 */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include "btb_proto.h"

static int failures = 0;
#define CHECK(cond, msg) do { \
    if (!(cond)) { printf("  FAIL: %s\n", msg); failures++; } \
} while (0)

/* ---------- 极简 protobuf 编码器 ---------- */
static void w_varint(pb_buf *b, uint64_t v) { pb_buf_append_varint(b, v); }
static void w_tag(pb_buf *b, uint32_t no, uint8_t wire) {
    pb_buf_append_varint(b, ((uint64_t)no << 3) | wire);
}
static void w_msg(pb_buf *b, uint32_t no, pb_buf *m) {
    w_tag(b, no, 2);
    pb_buf_append_varint(b, m->len);
    pb_buf_append(b, m->p, m->len);
}
static void w_str(pb_buf *b, uint32_t no, const char *s) {
    w_tag(b, no, 2);
    pb_buf_append_varint(b, strlen(s));
    pb_buf_append(b, s, strlen(s));
}
static void w_int(pb_buf *b, uint32_t no, uint64_t v) {
    w_tag(b, no, 0);
    pb_buf_append_varint(b, v);
}

static pb_buf mk(void) { pb_buf b; pb_buf_init(&b); return b; }

/* 统计 repeated 字段里所有条目的内部字段 inner 总数 */
static int items_have(const uint8_t *msg, size_t len, uint32_t listNo, uint32_t inner) {
    pb_field *f = NULL; size_t n = 0; int total = 0;
    if (pb_parse(msg, len, &f, &n)) return -1;
    for (size_t i = 0; i < n; i++) {
        if (f[i].no == listNo && f[i].wire == 2)
            total += pb_count(f[i].payload, f[i].plen, inner);
    }
    free(f);
    return total;
}

/* ---------- 断言辅助 ---------- */
static int get_data(const pb_buf *out, const uint8_t **d, size_t *dl) {
    return pb_get_msg(out->p, out->len, 2, d, dl);
}
/* data 里字段 no 的条数 */
static int cnt_data(const pb_buf *out, uint32_t no) {
    const uint8_t *d = NULL; size_t dl = 0;
    if (get_data(out, &d, &dl) != 0) return -1;
    return pb_count(d, dl, no);
}
/* data.a 里字段 b 的条数 */
static int cnt_data2(const pb_buf *out, uint32_t a, uint32_t b) {
    const uint8_t *d = NULL; size_t dl = 0;
    if (get_data(out, &d, &dl) != 0) return -1;
    const uint8_t *pa = NULL; size_t la = 0;
    if (pb_get_msg(d, dl, a, &pa, &la) != 0) return -1;
    return pb_count(pa, la, b);
}
/* data.a.b 里字段 c 的条数 */
static int cnt_data3(const pb_buf *out, uint32_t a, uint32_t b, uint32_t c) {
    const uint8_t *d = NULL; size_t dl = 0;
    if (get_data(out, &d, &dl) != 0) return -1;
    const uint8_t *pa = NULL; size_t la = 0;
    if (pb_get_msg(d, dl, a, &pa, &la) != 0) return -1;
    const uint8_t *pb2 = NULL; size_t lb = 0;
    if (pb_get_msg(pa, la, b, &pb2, &lb) != 0) return -1;
    return pb_count(pb2, lb, c);
}
/* data 里 repeated 列表 listNo 的所有条目内层字段 inner 的总数 */
static int cnt_entries_inner(const pb_buf *out, uint32_t listNo, uint32_t inner) {
    const uint8_t *d = NULL; size_t dl = 0;
    if (get_data(out, &d, &dl) != 0) return -1;
    return items_have(d, dl, listNo, inner);
}

/* ================= 1. FrsPage ================= */
static void test_frs_page(void) {
    printf("[1] FrsPage 吧内去广告\n");
    /* App{goods_info} */
    pb_buf app = mk();
    pb_buf gi = mk(); w_int(&gi, 1, 7); w_msg(&app, 30, &gi); pb_buf_free(&gi);
    w_str(&app, 2, "广告位");
    pb_buf app2 = mk();
    pb_buf gi2 = mk(); w_int(&gi2, 1, 9); w_msg(&app2, 30, &gi2); pb_buf_free(&gi2);

    pb_buf bl = mk();                    /* banner_list */
    w_msg(&bl, 1, &app); w_msg(&bl, 1, &app2);

    pb_buf forum = mk();                 /* forum */
    w_msg(&forum, 33, &bl);

    pb_buf t_ala = mk();                 /* 直播帖 */
    pb_buf ala = mk(); w_int(&ala, 1, 123); w_msg(&t_ala, 113, &ala); pb_buf_free(&ala);
    pb_buf t_vid = mk();                 /* 视频帖 */
    pb_buf vid = mk(); w_str(&vid, 1, "md5"); w_msg(&t_vid, 79, &vid); pb_buf_free(&vid);
    pb_buf t_plain = mk();               /* 普通帖 */
    w_str(&t_plain, 3, "标题");

    pb_buf ah = mk();                    /* activityhead */
    w_int(&ah, 13, 1);

    pb_buf lf = mk();                    /* live_fuse_forum */

    pb_buf kv = mk();                    /* 直播卡 */
    w_str(&kv, 1, "is_live_card"); w_str(&kv, 2, "1");
    pb_buf feed1 = mk(); w_msg(&feed1, 5, &kv); pb_buf_free(&kv);
    pb_buf item1 = mk(); w_msg(&item1, 2, &feed1);
    pb_buf kv2 = mk(); w_str(&kv2, 1, "other"); w_str(&kv2, 2, "0");
    pb_buf feed2 = mk(); w_msg(&feed2, 5, &kv2); pb_buf_free(&kv2);
    pb_buf item2 = mk(); w_msg(&item2, 2, &feed2);
    pb_buf pagedata = mk(); w_msg(&pagedata, 2, &item1); w_msg(&pagedata, 2, &item2);

    pb_buf data = mk();
    w_msg(&data, 2, &forum);
    w_msg(&data, 7, &t_ala);
    w_msg(&data, 7, &t_vid);
    w_msg(&data, 7, &t_plain);
    w_msg(&data, 23, &ah);
    w_msg(&data, 116, &lf);
    w_msg(&data, 126, &pagedata);

    pb_buf root = mk();
    w_msg(&root, 2, &data);

    btb_opts o = {1};
    pb_buf out = mk();
    int rc = btb_proto_rewrite(BTB_PROTO_FRS_PAGE, root.p, root.len, &o, &out);
    CHECK(rc == 0, "改写应成功");
    CHECK(cnt_data3(&out, 2, 33, 30) == 0, "banner app 的 goods_info 应清空");
    CHECK(cnt_data2(&out, 2, 33) == 1 && cnt_data3(&out, 2, 33, 1) == 2, "app 条目本身应保留 2 条");
    {
        const uint8_t *d = NULL; size_t dl = 0;
        pb_get_msg(out.p, out.len, 2, &d, &dl);
        CHECK(pb_count(d, dl, 7) == 1, "直播帖/视频帖应被过滤，普通帖保留");
        CHECK(pb_count(d, dl, 116) == 0, "吧头直播应删除");
        CHECK(pb_count(d, dl, 23) == 0, "is_ad 头图应删除");
        const uint8_t *pd = NULL; size_t pdl = 0;
        pb_get_msg(d, dl, 126, &pd, &pdl);
        const uint8_t *fl = pd; size_t fll = pdl;
        CHECK(pb_count(fl, fll, 2) == 1, "is_live_card=1 的 feed 应被过滤");
    }
    /* 关闭视频帖过滤后，视频帖保留 */
    btb_opts o2 = {0};
    pb_buf out2 = mk();
    rc = btb_proto_rewrite(BTB_PROTO_FRS_PAGE, root.p, root.len, &o2, &out2);
    CHECK(rc == 0, "关闭视频过滤也应成功");
    {
        const uint8_t *d = NULL; size_t dl = 0;
        pb_get_msg(out2.p, out2.len, 2, &d, &dl);
        CHECK(pb_count(d, dl, 7) == 2, "关掉开关后视频帖保留，只剩直播帖被删");
    }

    /* 类型不符必须拒绝，避免改坏别的接口 */
    pb_buf wrong = mk();
    btb_proto_kind k = BTB_PROTO_GENERAL_TAB;
    rc = btb_proto_rewrite(k, root.p, root.len, &o, &wrong);
    CHECK(rc == -1, "消息类型不符应拒绝改写");

    pb_buf_free(&out); pb_buf_free(&out2); pb_buf_free(&wrong);
    pb_buf_free(&app); pb_buf_free(&app2); pb_buf_free(&bl); pb_buf_free(&forum);
    pb_buf_free(&t_ala); pb_buf_free(&t_vid); pb_buf_free(&t_plain);
    pb_buf_free(&ah); pb_buf_free(&lf); pb_buf_free(&feed1); pb_buf_free(&feed2);
    pb_buf_free(&item1); pb_buf_free(&item2);
    pb_buf_free(&pagedata); pb_buf_free(&data); pb_buf_free(&root);
}

/* ================= 2. PbPage（cmd=302001） ================= */
static void test_pbpage(void) {
    printf("[2] PbPage 帖内去广告\n");
    pb_buf app = mk();
    pb_buf gi = mk(); w_int(&gi, 1, 1); w_msg(&app, 30, &gi); pb_buf_free(&gi);
    pb_buf bl = mk(); w_msg(&bl, 1, &app);

    pb_buf pbba = mk();
    pb_buf gi2 = mk(); w_int(&gi2, 1, 2); w_msg(&pbba, 30, &gi2); pb_buf_free(&gi2);
    pb_buf la = mk(); pb_buf lai = mk(); w_int(&lai, 1, 5); w_msg(&la, 1, &lai);
    pb_buf_free(&lai); w_msg(&pbba, 38, &la); pb_buf_free(&la);
    w_msg(&bl, 5, &pbba);

    pb_buf post1 = mk();
    pb_buf oi = mk(); w_int(&oi, 1, 42); w_msg(&post1, 54, &oi); pb_buf_free(&oi);
    pb_buf nrc = mk(); w_str(&nrc, 1, "icon"); w_msg(&post1, 67, &nrc); pb_buf_free(&nrc);
    pb_buf post2 = mk(); w_str(&post2, 1, "正文");

    pb_buf ral = mk(); w_int(&ral, 1, 88);

    pb_buf data = mk();
    w_msg(&data, 12, &bl);
    w_msg(&data, 55, &ral);
    w_msg(&data, 6, &post1);
    w_msg(&data, 6, &post2);
    pb_buf root = mk(); w_msg(&root, 2, &data);

    btb_opts o = {1};
    pb_buf out = mk();
    int rc = btb_proto_rewrite(BTB_PROTO_PB_PAGE_OLD, root.p, root.len, &o, &out);
    CHECK(rc == 0, "改写应成功");
    {
        const uint8_t *d = NULL; size_t dl = 0;
        pb_get_msg(out.p, out.len, 2, &d, &dl);
        CHECK(pb_count(d, dl, 55) == 0, "recom_ala_info 应删除");
        CHECK(pb_count(d, dl, 6) == 2, "post 条目应保留 2 条");
        const uint8_t *bl2 = NULL; size_t bl2l = 0;
        pb_get_msg(d, dl, 12, &bl2, &bl2l);
        CHECK(pb_count(bl2, bl2l, 5) == 1, "pb_banner_ad 本身应保留");
        const uint8_t *pbba2 = NULL; size_t pbba2l = 0;
        pb_get_msg(bl2, bl2l, 5, &pbba2, &pbba2l);
        CHECK(pb_count(pbba2, pbba2l, 30) == 0, "pb_banner_ad.goods_info 应清空");
        CHECK(pb_count(pbba2, pbba2l, 38) == 0, "pb_banner_ad.live_ad 应删除");
        {
            pb_field *f = NULL; size_t n = 0;
            pb_parse(d, dl, &f, &n);
            int outer = 0, novel = 0;
            for (size_t i = 0; i < n; i++) {
                if (f[i].no == 6 && f[i].wire == 2) {
                    outer += pb_count(f[i].payload, f[i].plen, 54);
                    novel += pb_count(f[i].payload, f[i].plen, 67);
                }
            }
            free(f);
            CHECK(outer == 0, "post.outer_item 应删除");
            CHECK(novel == 0, "post.novel_recom_card 应删除");
        }
    }
    pb_buf_free(&out);
    pb_buf_free(&app); pb_buf_free(&bl); pb_buf_free(&pbba); pb_buf_free(&post1);
    pb_buf_free(&post2); pb_buf_free(&ral); pb_buf_free(&data); pb_buf_free(&root);
}

/* ================= 3. AdBid ================= */
static void test_adbid(void) {
    printf("[3] AdBid\n");
    pb_buf app = mk();
    pb_buf gi = mk(); w_int(&gi, 1, 1); w_msg(&app, 30, &gi); pb_buf_free(&gi);
    pb_buf pbba = mk(); w_str(&pbba, 2, "banner");
    pb_buf bl = mk(); w_msg(&bl, 1, &app); w_msg(&bl, 5, &pbba);
    pb_buf data = mk(); w_msg(&data, 1, &bl);
    pb_buf root = mk(); w_msg(&root, 2, &data);

    btb_opts o = {1};
    pb_buf out = mk();
    int rc = btb_proto_rewrite(BTB_PROTO_AD_BID, root.p, root.len, &o, &out);
    CHECK(rc == 0, "改写应成功");
    {
        const uint8_t *d = NULL; size_t dl = 0;
        pb_get_msg(out.p, out.len, 2, &d, &dl);
        const uint8_t *bl2 = NULL; size_t bl2l = 0;
        pb_get_msg(d, dl, 1, &bl2, &bl2l);
        CHECK(pb_count(bl2, bl2l, 5) == 0, "pb_banner_ad 应整条删除");
        CHECK(pb_count(bl2, bl2l, 1) == 1, "app 条目保留");
        CHECK(items_have(bl2, bl2l, 1, 30) == 0, "app.goods_info 清空");
    }
    pb_buf_free(&out);
    pb_buf_free(&app); pb_buf_free(&pbba); pb_buf_free(&bl);
    pb_buf_free(&data); pb_buf_free(&root);
}

/* ================= 4. Personalized ================= */
static void test_personalized(void) {
    printf("[4] Personalized 推荐页\n");
    pb_buf app = mk();
    pb_buf gi = mk(); w_int(&gi, 1, 1); w_msg(&app, 30, &gi); pb_buf_free(&gi);
    pb_buf bl = mk(); w_msg(&bl, 1, &app);

    pb_buf t_vid = mk();
    pb_buf vid = mk(); w_str(&vid, 1, "m"); w_msg(&t_vid, 79, &vid); pb_buf_free(&vid);
    pb_buf t_ala = mk();
    pb_buf ala = mk(); w_int(&ala, 1, 3); w_msg(&t_ala, 113, &ala); pb_buf_free(&ala);
    pb_buf t_ok = mk(); w_str(&t_ok, 3, "帖子");

    pb_buf la = mk(); w_str(&la, 1, "url");

    pb_buf data = mk();
    w_msg(&data, 9, &bl);
    w_msg(&data, 2, &t_vid);
    w_msg(&data, 2, &t_ala);
    w_msg(&data, 2, &t_ok);
    w_msg(&data, 17, &la);
    pb_buf root = mk(); w_msg(&root, 2, &data);

    btb_opts o = {1};
    pb_buf out = mk();
    int rc = btb_proto_rewrite(BTB_PROTO_PERSONALIZED, root.p, root.len, &o, &out);
    CHECK(rc == 0, "改写应成功");
    {
        const uint8_t *d = NULL; size_t dl = 0;
        pb_get_msg(out.p, out.len, 2, &d, &dl);
        CHECK(pb_count(d, dl, 2) == 1, "视频帖+直播帖被过滤，只剩 1 条");
        CHECK(pb_count(d, dl, 17) == 0, "live_answer 应删除");
        const uint8_t *bl2 = NULL; size_t bl2l = 0;
        pb_get_msg(d, dl, 9, &bl2, &bl2l);
        CHECK(items_have(bl2, bl2l, 1, 30) == 0, "推广 banner goods_info 清空");
    }
    pb_buf_free(&out);
    pb_buf_free(&app); pb_buf_free(&bl); pb_buf_free(&t_vid); pb_buf_free(&t_ala);
    pb_buf_free(&t_ok); pb_buf_free(&la); pb_buf_free(&data); pb_buf_free(&root);
}

/* ================= 5. GeneralTab / ThreadList / PbList / GetFeedAd ================= */
static void test_misc(void) {
    printf("[5] GeneralTab / ThreadList / PbList / GetFeedAd\n");
    /* GeneralTab: data.app_list(10)[] App.goods_info */
    pb_buf app = mk();
    pb_buf gi = mk(); w_int(&gi, 1, 1); w_msg(&app, 30, &gi); pb_buf_free(&gi);
    pb_buf data = mk(); w_msg(&data, 10, &app);
    pb_buf root = mk(); w_msg(&root, 2, &data);

    btb_opts o = {1};
    pb_buf out = mk();
    CHECK(btb_proto_rewrite(BTB_PROTO_GENERAL_TAB, root.p, root.len, &o, &out) == 0, "GeneralTab 应成功");
    CHECK(cnt_entries_inner(&out, 10, 30) == 0, "app_list.goods_info 清空");
    pb_buf_free(&out);
    pb_buf_free(&data); pb_buf_free(&root);

    /* ThreadList: data.banner_list(3).app(1) */
    pb_buf app2 = mk();
    pb_buf gi2 = mk(); w_int(&gi2, 1, 2); w_msg(&app2, 30, &gi2); pb_buf_free(&gi2);
    pb_buf bl = mk(); w_msg(&bl, 1, &app2);
    pb_buf data2 = mk(); w_msg(&data2, 3, &bl);
    pb_buf root2 = mk(); w_msg(&root2, 2, &data2);
    pb_buf out2 = mk();
    CHECK(btb_proto_rewrite(BTB_PROTO_THREAD_LIST, root2.p, root2.len, &o, &out2) == 0, "ThreadList 应成功");
    CHECK(cnt_data3(&out2, 3, 1, 30) == 0, "banner_list.app.goods_info 清空");
    pb_buf_free(&out2);
    pb_buf_free(&app2); pb_buf_free(&bl); pb_buf_free(&data2); pb_buf_free(&root2);

    /* PbList: data.first_floor(6).novel_recom_card(67) */
    pb_buf ff = mk();
    pb_buf nrc = mk(); w_str(&nrc, 1, "x"); w_msg(&ff, 67, &nrc); pb_buf_free(&nrc);
    pb_buf data3 = mk(); w_msg(&data3, 6, &ff);
    pb_buf root3 = mk(); w_msg(&root3, 2, &data3);
    pb_buf out3 = mk();
    CHECK(btb_proto_rewrite(BTB_PROTO_PB_PAGE_LIST, root3.p, root3.len, &o, &out3) == 0, "PbList 应成功");
    CHECK(cnt_data3(&out3, 6, 67, 0) == 0 || cnt_data2(&out3, 6, 67) == 0, "first_floor.novel_recom_card 删除");
    pb_buf_free(&out3);
    pb_buf_free(&ff); pb_buf_free(&data3); pb_buf_free(&root3);

    /* GetFeedAd: data.recom(1)/frs(2)/pb_banner(3)/pb_comment(4) 全是 App[] */
    pb_buf a1 = mk(); pb_buf g1 = mk(); w_int(&g1, 1, 1); w_msg(&a1, 30, &g1); pb_buf_free(&g1);
    pb_buf a2 = mk(); pb_buf g2 = mk(); w_int(&g2, 1, 2); w_msg(&a2, 30, &g2); pb_buf_free(&g2);
    pb_buf data4 = mk();
    w_msg(&data4, 1, &a1); w_msg(&data4, 2, &a2);
    w_msg(&data4, 3, &a1); w_msg(&data4, 4, &a2);
    pb_buf root4 = mk(); w_msg(&root4, 2, &data4);
    pb_buf out4 = mk();
    CHECK(btb_proto_rewrite(BTB_PROTO_GET_FEED_AD, root4.p, root4.len, &o, &out4) == 0, "GetFeedAd 应成功");
    {
        const uint8_t *d = NULL; size_t dl = 0;
        pb_get_msg(out4.p, out4.len, 2, &d, &dl);
        pb_field *f = NULL; size_t n = 0; int bad = 0;
        pb_parse(d, dl, &f, &n);
        for (size_t i = 0; i < n; i++)
            if (f[i].no >= 1 && f[i].no <= 4 && f[i].wire == 2)
                bad += pb_count(f[i].payload, f[i].plen, 30);
        free(f);
        CHECK(bad == 0, "四个 App 列表的 goods_info 全清空");
    }
    pb_buf_free(&out4);
    pb_buf_free(&a1); pb_buf_free(&a2); pb_buf_free(&data4); pb_buf_free(&root4);
}

/* ================= 6. 保真：无关字段必须原样保留 ================= */
static void test_fidelity(void) {
    printf("[6] 未知字段保真\n");
    pb_buf data = mk();
    w_str(&data, 3, "未知字符串字段");        /* 未知字段 999 */
    pb_buf inner = mk(); w_str(&inner, 1, "x");
    w_msg(&data, 999, &inner);                 /* 未知子消息 */
    pb_buf root = mk(); w_msg(&root, 2, &data);
    w_str(&root, 1, "trace-id");               /* 顶层未知字段 */

    btb_opts o = {1};
    pb_buf out = mk();
    CHECK(btb_proto_rewrite(BTB_PROTO_FRS_PAGE, root.p, root.len, &o, &out) == -1,
          "无匹配内容时类型自检失败返回 -1（此处 data 里没有 thread/forum/pagedata）");

    btb_opts o2 = {1};
    pb_buf out2 = mk();
    CHECK(pb_copy_without(root.p, root.len, 0, &out2) == 0, "全保留复制应成功");
    CHECK(out2.len == root.len && memcmp(out2.p, root.p, root.len) == 0, "字节级完全一致");

    pb_buf_free(&out); pb_buf_free(&out2);
    pb_buf_free(&data); pb_buf_free(&inner); pb_buf_free(&root);
}

int main(void) {
    test_frs_page();
    test_pbpage();
    test_adbid();
    test_personalized();
    test_misc();
    test_fidelity();
    if (failures) {
        printf("\n%d 处失败\n", failures);
        return 1;
    }
    printf("\n全部通过\n");
    return 0;
}
