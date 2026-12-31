# 版本记录

## 1.0.0 (2026-12-31)

首个版本。把 Loon 插件 `Tieba_remove_ads.lpx` 的规则完整搬进越狱插件：

- 拦截层：`NSURLProtocol` 子类 `BTBProtocol` 注入 `NSURLSessionConfiguration.protocolClasses`
  （钩 `+sessionWithConfiguration:delegate:delegateQueue:`、`-initWithConfiguration:delegate:delegateQueue:`、
  `+sharedSession`），`NSURLConnection` 走 `+registerClass:`；只匹配贴吧域名与规则表里的路径。
- JSON：`c/s/sync`、`c/u/user/profile`、`c/f/forum/forumGuide`、`c/f/frs/frsBottom`、`c/f/sidebar/home`。
- 本地应答：`getInterestClassList` / `search/discover` / `getForumAlbum` / `hotforum` → `{}`；
  `mo/q/search/startPage` → `{"no":0,"error":"success"}`；`180.76.76.200` → 空 200。
- protobuf：`frs/page`、`ad/getFeedAd`、`b/ad/adBid`、`pb/page(cmd=302001/309751)`、
  `excellent/personalized`、`frs/threadlist`、`frs/generalTabList`，全部按线格式定点删字段。
- 安全：消息类型自检不过就原样放行；内部会话 bypass 注入 + 请求打标记双保险防递归。
- 交付：`BaiduTBad_1.0.0_RootHide.deb`（`iphoneos-arm64e`，`var/jb/Library/MobileSubstrate/DynamicLibraries/`）。
