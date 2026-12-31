# 04 protobuf 协议（.tbclient）

## 1. 怎么拿到 schema

`TBClient` 是 GPB（Google Protobuf ObjC）legacy 生成的代码，消息名与字段名以**明文字符串**落在
`__TEXT,__cstring` 里的描述符表中，排布规律是：

```
字段名(snake_case) → 类型引用(.tbclient.父消息.子消息) → 子消息声明名(CamelCase) → 它的字段…
```

所以即使拿不到 `.proto` 源文件，也能重建「消息名 → 字段名」清单（`dump/proto_schema.txt`，4,773 条有字段的消息节点）。
**拿不到的只有字段号（field number）** —— 字段号是写死在生成代码里的整数，静态表里没有；
需要运行时用 `+[消息类 descriptor]` 读 `GPBFieldDescriptor.fieldNumber` 才能得到（可以在插件里加一次性 probe）。

提取脚本：`tools/extract_proto_schema.py`（启发式按作用域归属，嵌套消息名可能偏移一层，**字段名存在性是可靠的**）。

## 2. 规模

- `.tbclient.*` 命名空间消息名：**741 个**（`.tbclient.FrsPage.DataRes`、`.tbclient.PbPage.DataRes` 这类嵌套名一起算）
- 另外还混着 `google.protobuf.*` 的元消息（`DescriptorProto`/`FieldDescriptorProto`），说明包里是标准 GPB 运行时
- 有字段的消息节点 4,773 个（含跨模块 SDK 的误命中，如 CoreImage 常量名，读的时候注意甄别）

## 3. 信息流：`FrsPage`

```
FrsPageReqIdl { data }                       # 请求 envelope
FrsPageResIdl { error, data }                # 响应 envelope（lpx 里 data = 2，一致）
FrsPage.DataRes { 103 个字段 }               # 真正的信息流载荷
```

`FrsPage.DataRes` 关键字段（12.0.3 实测存在）：

| 类别 | 字段 |
| --- | --- |
| 吧与用户 | `forum`、`user`、`user_list`、`gcon_account`、`forum_head_icon` |
| 帖子流 | `thread_list`、`thread_id_list`、`push_thread_info`、`general_list`、`new_thread_num` |
| 页签 | `sub_tab_list`、`frs_tab_info`、`frs_tab_default`、`nav_tab_info`、`game_default_tab_id` |
| 活动/横幅 | `activityhead`、`banner_thread_list`、`agree_banner`、`brand_forum_info`、`na_guide`、`enter_pop_info` |
| 直播 | `ala_live_insert`、`ala_insert_thread`、`ala_insert_floor`、`ala_stage_list`、`ala_live_count`、`twzhibo_info` |
| 电商/推广 | `store_card`、`business_promot`、`item_info`、`recommend_book`、`service_area` |
| 其它 | `bottom_menu`、`vitality_info`、`client_platform`、`has_more`、`sort_type`、`sort_option` |

### 嵌套消息（与插件相关）

| 消息 | 字段 | 与插件的关系 |
| --- | --- | --- |
| `FrsPage.Adkiller` | `show_hint, show_ad, hint_url, ad_left_num, ad_list` | "广告拦截面板"；`ad_list` 是广告列表 |
| `FrsPage.AdkillerAd` | `game_url, can_close` | 单条可关闭广告（与 lpx 的 `AdkillerAd` 一致） |
| `FrsPage.BusinessPromot` | `title, img_popup, type, thread_id, join_num, comment_list, thread_type` | 商业推广（带货/引流） |
| `FrsPage.BusinessPromotCommentList` | `title, username, is_lz` | 推广的"评论样式" |
| `FrsPage.AlaLiveInsert` | `ala_live_list` | 直播插入卡 |
| `FrsPage.Banner` | `banner_url, banner_type, value, type, desc, template_id, obj_id, tag_name, tag_name_url, tag_name_wh` | 横幅位 |
| `FrsPage.BannerThreadInfo` | `thread_info, from` | 横幅挂的帖子 |
| `FrsPage.BrandForumInfo` | `relation_forum, head_imgs, brand_desc, jump_url, jump_desc` | 品牌吧导流 |
| `FrsPage.ActivityHead` | `activity_type, activity_title, head_imgs, top_size, obj_id` | 活动头 |
| `FrsPage.ForumInfo` | 含 `banner_list` | 吧信息里的横幅（lpx `ForumInfo.banner_list = 33`） |
| `FrsPage.AdParam` | `load_count, refresh_count, yoga_lib_version` | 广告请求参数（新） |

## 4. 帖子详情：`PbPage`

```
PbPageReqIdl { data }
PbPageResIdl { error, data }
PbPage.DataRes { 57 个字段 }
```

关键字段：`post_list`、`first_floor_post`、`thread`、`forum`、`user`、`page`、`banner_list`、`post_banner`、
`ala_info`、`recom_ala_info`、`promotion`、`business_promot_info`、`recommend_book`、`news_info`、
`feed_thread_list`、`guess_like`、`god_card`、`hot_post_list`、`sort_type`、`fold_tip`、`na_guide`。

广告/引流落点（对应插件里那几个字段号）：

| 字段 | 含义 | 客户端类 |
| --- | --- | --- |
| `promotion` / `business_promot_info` | 帖子下方推广 | `TBCPBPromotionItem`、`TBCPBGoodsInfoItem` |
| `recom_ala_info` | 推荐直播间 | `TBCPBRecommendLiveView` |
| `banner_list` / `post_banner` | 详情页横幅 | `TBCPBListItem` 的 `pbBanner*` |
| `recommend_book` | 小说卡 | `PbPage.RecommendBook`（10 字段） |
| `ala_info` | 直播信息 | — |
| `feed_thread_list` | 详情页内的推荐流 | — |

## 5. lpx（11.x）字段 ↔ 12.0.3 对照

| lpx 里的字段 | 12.0.3 | 结论 |
| --- | --- | --- |
| `data`（各 ResIdl 的 2 号字段） | ✅ `FrsPageResIdl{error,data}`、`PbPageResIdl{error,data}` | 仍有效 |
| `thread_list` | ✅ `FrsPage.DataRes` | 仍有效 |
| `activityhead` | ✅ `FrsPage.DataRes.activityhead` | 仍有效 |
| `banner_list` | ✅ `FrsPage.ForumInfo`、`PbPage.DataRes`、`VideoItem`、`GetVipInfo.DataRes` | 仍有效 |
| `ad_list` | ✅ `FrsPage.Adkiller.ad_list`、`GetADList.DataRes.ad_list` | **新增主入口** |
| `is_ad` | ✅ `CheckRealName.ThreadInfo.is_ad`、`SportPageHeadInfo` | 仍有效 |
| `pb_banner_ad` | ✅ `CheckRealName.BannerList.pb_banner_ad` | 仍有效 |
| `recom_ala_info` | ✅ `PbPage.DataRes.recom_ala_info` | 仍有效 |
| `promotion` | ✅ `PbPage.DataRes.promotion` | 仍有效 |
| `ala_live_insert` | ✅ `FrsPage.DataRes.ala_live_insert`（lpx 叫 `live_fuse_forum`） | 改名 |
| `page_data` / `feed_list` / `business_info` | ❌ 全表无 | 结构已重排，lpx 这套嵌套路径失效 |
| `live_fuse_forum` | ❌ | 被 `ala_live_insert` / `ala_live_count` 取代 |
| `outer_item` / `novel_recom_card` / `is_live_card` | ❌ | 字段名已不存在 |
| `goods_info` | ⚠️ 只在会员/实名等别的消息里出现，`FrsPage` / `PbPage` 下无此名 | 帖内商品卡改走 `promotion` / `store_card` |

> 这条表就是改插件规则的依据：**保留 `data / thread_list / activityhead / banner_list / ad_list / recom_ala_info /
> promotion / ala_live_insert`，删掉 `page_data / feed_list / business_info / is_live_card / live_fuse_forum /
> outer_item / novel_recom_card / goods_info`（在 12.x 是空规则）。**

## 6. 另一个疑点：广告位可能走 JSON

- `TBCAdCriusManager` 有 `criusItemForJson:`（JSON → 广告项）
- `TBCFrsDataItem` / `TBCFrsDataListItem` 的 `handleDataAfterParse`（44 个类共享这个钩子）
- `NSDictionary+TBCCoder`（源码路径可见）负责字典 → 模型

也就是说「内容流」与「广告位」可能是两种通道：内容走 protobuf，广告位走 JSON/客户端拼装。
真要定论只能真机抓包。验证办法（不改代码也能做）：

1. 装上 `BaiduTBad` 并打开 `DebugLog`，看 `[net]` 行里 `/c/f/frs/page`、`/c/f/frs/getadlist` 是否被拦到；
2. 命中说明走 `NSURLSession`（AFNetworking）→ protobuf/JSON 都能改；
3. 没命中说明该请求由 Flutter 或自研 socket 发出 → 只能进程外方案（Loon/Surge）或 Flutter 侧 hook。

## 7. 字段号怎么补（下一步可选工作）

在插件里加一次性 probe（只在 `DebugLog` 打开且首次解析时跑）：

```objc
Class c = objc_getClass("FrsPageResIdl");      // 或运行时按 .tbclient 名找
GPBDescriptor *d = [c descriptor];
for (GPBFieldDescriptor *f in d.fields) {
    NSLog(@"%@ -> %u (%@)", f.name, f.fieldNumber, f.containingMessage.fullName);
}
```

这样一次运行就能把所有消息的「字段名 → 字段号」补齐，比读 lpx 的 JS 表更可靠（也能覆盖 12.x 新增字段）。
