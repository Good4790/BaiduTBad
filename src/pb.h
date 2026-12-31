/*
 * pb.h —— 极简 protobuf 线格式编辑器（纯 C，无 Foundation 依赖）
 *
 * 设计原则：只做「删字段 / 逐条过滤 repeated 字段」这两种操作，
 * 不做 decode→encode 全量重写，因此不需要完整 schema，
 * 也不会改动未识别字段、字段顺序与原始字节。
 */
#ifndef BTB_PB_H
#define BTB_PB_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---------- 可增长字节缓冲 ---------- */
typedef struct {
    uint8_t *p;
    size_t len;
    size_t cap;
} pb_buf;

void pb_buf_init(pb_buf *b);
void pb_buf_free(pb_buf *b);
int  pb_buf_append(pb_buf *b, const void *p, size_t n);
int  pb_buf_append_varint(pb_buf *b, uint64_t v);

/* ---------- 解析视图（指向原缓冲区，不复制） ---------- */
typedef struct {
    uint32_t no;
    uint8_t  wire;
    const uint8_t *raw;      /* 整个字段（含 tag） */
    size_t   rawlen;
    const uint8_t *payload;  /* wire==2 时的内容 */
    size_t   plen;
    uint64_t varint;         /* wire==0 时的值 */
    int      has_varint;
} pb_field;

/* 成功返回 0，*out 由调用方 free()。任一字段畸形则整体失败。 */
int pb_parse(const uint8_t *buf, size_t len, pb_field **out, size_t *count);

/* 取第一个 wire==2 且 number==no 的字段内容（视图）。命中返回 0。 */
int pb_get_msg(const uint8_t *buf, size_t len, uint32_t no,
               const uint8_t **payload, size_t *plen);

/* 取第一个 wire==2 字段当字符串做精确比较。命中返回 0。 */
int pb_str_equals(const uint8_t *buf, size_t len, uint32_t no, const char *s);

/* 字段 no 出现次数（任意 wire） */
int pb_count(const uint8_t *buf, size_t len, uint32_t no);

/* 字段 no（wire==0）存在且非 0 */
int pb_has_varint_nonzero(const uint8_t *buf, size_t len, uint32_t no);

/* 字段 listNo 是 repeated 消息，每条内有 keyNo/valueNo 两个字符串字段；
   若存在某条 key==key 且 value==value 则返回 1。 */
int pb_repeated_has_kv(const uint8_t *buf, size_t len, uint32_t listNo,
                       uint32_t keyNo, uint32_t valueNo,
                       const char *key, const char *value);

/* ---------- 输出 ---------- */
/* 复制 buf 的所有字段，但丢弃 number==drop_no 的字段（drop_no==0 表示全保留）。 */
int pb_copy_without(const uint8_t *buf, size_t len, uint32_t drop_no, pb_buf *out);

/* 把第一个 number==no 的字段内容替换为 pay/plen（缺失则追加在末尾）。
   no 字段重复出现时，多余的直接丢弃。 */
int pb_replace_msg(const uint8_t *buf, size_t len, uint32_t no,
                   const uint8_t *pay, size_t plen, pb_buf *out);

/* 对 repeated 字段 no 逐条变换：cb 把「新内容」写进 out（即字段 payload），
   置 *drop=1 表示删掉这一条。 */
typedef void (*pb_map_fn)(const uint8_t *payload, size_t plen, void *ctx,
                          pb_buf *out, int *drop);

int pb_map_field(const uint8_t *buf, size_t len, uint32_t no,
                 pb_map_fn fn, void *ctx, pb_buf *out);

#ifdef __cplusplus
}
#endif
#endif /* BTB_PB_H */
