/*
 * btb_proto.h —— 贴吧 protobuf 接口的去广告改写（纯 C，可离线单测）
 *
 * 对应 Loon 插件 tieba-proto.js 的全部 7 个接口分支。
 * 所有操作只有两种：删字段、按条件删 repeated 里的条目。
 */
#ifndef BTB_PROTO_H
#define BTB_PROTO_H

#include "pb.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    BTB_PROTO_FRS_PAGE = 0,     /* /c/f/frs/page         FrsPageResIdl      */
    BTB_PROTO_GET_FEED_AD,      /* /c/f/ad/getFeedAd     GetFeedAdResIdl    */
    BTB_PROTO_AD_BID,           /* /c/b/ad/adBid         AdBidResIdl        */
    BTB_PROTO_PB_PAGE_OLD,      /* /c/f/pb/page cmd=302001  PbPageResIdl   */
    BTB_PROTO_PB_PAGE_LIST,     /* /c/f/pb/page cmd=309751  PbListResIdl   */
    BTB_PROTO_PERSONALIZED,     /* /c/f/excellent/personalized Personalized */
    BTB_PROTO_THREAD_LIST,      /* /c/f/frs/threadlist   ThreadListResIdl  */
    BTB_PROTO_GENERAL_TAB       /* /c/f/frs/generalTabList GeneralTabList  */
} btb_proto_kind;

typedef struct {
    int filter_video_thread;    /* 是否过滤推荐页视频帖（Loon 参数 per_filter_video_thread） */
} btb_opts;

/* 成功返回 0，结果写入 out；返回 -1 表示消息类型与预期不符或数据畸形，
   调用方必须原样放行，不得使用 out。 */
int btb_proto_rewrite(btb_proto_kind kind, const uint8_t *in, size_t len,
                      const btb_opts *o, pb_buf *out);

#ifdef __cplusplus
}
#endif
#endif /* BTB_PROTO_H */
