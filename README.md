# BaiduTBad

百度贴吧去广告越狱插件（RootHide / ElleKit），把 Loon 插件 [`Tieba_remove_ads.lpx`](https://kelee.one/Tool/Loon/Lpx/Tieba_remove_ads.lpx)（作者 可莉🅥 / app2smile）的 MITM 改写规则，改写成 App 进程内的网络层改写。

- 包名：`BaiduTBad_<版本>_RootHide.deb`，当前 `BaiduTBad_1.0.0_RootHide.deb`
- 架构：`iphoneos-arm64e`，装到 `<jbroot>/Library/MobileSubstrate/DynamicLibraries/`（包内路径 `var/jb/...`）
- 注入目标：只注入 `com.baidu.tieba`（Filter.Bundles 白名单）
- 运行时日志：优先 `/var/mobile/Library/Logs/BaiduTBad.log`，贴吧沙盒写不进去时自动退到 `/var/tmp/BaiduTBad.log` 或 App 容器 tmp（载入那一行会打印实际路径）

## 1.8.1 关键根因（2026-12-31）

- 关注/粉丝 type 不再写死常量：首次进页前后台造 `type=0` 的实例、读标题（「我的粉丝」/「我关注的人」）反推真映射并缓存。
- 去重归组从「同父容器/30% 重叠」改为「最近 `*Cell*` 祖先 + 同文案」，控件字优先保留；同时 dump 候选与整树取证。
- 右滑：`UIScreenEdgePanGestureRecognizer` **不能挂 UIWindow**（系统手势闸门会吞触摸），改挂 `nav.view` / 根 VC 的 view。

「我的」页 = Flutter（1.3.1 实测），因此 1.4.0 改为原生页顶替

- 点击「我的」后窗口树：`UIViewControllerWrapperView 375x812 → UIView → FlutterView 375x729@0,0`，另加 `TBCTabBar 375x83@0,729`。
- 结论：整页由 `App.framework` 的 Dart 侧（`flutter_assets/packages/personal_center`）绘制，
  `TBCPersonalCreateCenterView` / `TBCDynamicPersonalFunctionsView` 等类在运行时**不参与渲染**，
  1.2.5 起那套 131 个类钩子对它无效（日志中从未出现任何 `[personal]` 命中即为此故）。
- 1.4.0 起：`src/BTBMyPage.m` 用原生页覆盖 FlutterView（用户卡 + 三入口），FlutterView `alpha=0`。

## 为什么不是直接搬 Loon 规则

Loon 的 `.lpx` 依赖 MITM：解密 HTTPS、在代理侧改响应。越狱插件没有代理，所以在 App 进程里做同一件事——
把 `BTBProtocol`（`NSURLProtocol` 子类）塞进每个 `NSURLSessionConfiguration.protocolClasses`，
命中规则表的 URL 由插件自己发一次请求，拿到响应体后按规则改写，再回给 App。
`NSURLConnection` 走 `+[NSURLProtocol registerClass:]` 全局注册。

规则只有两类操作：

| 类型 | 做法 |
| --- | --- |
| JSON 接口 | `NSJSONSerialization` 解析 → 删键 / 改值 / 过滤数组 → 回写 |
| protobuf 接口 | 按线格式「定点删字段 / 按条件删 repeated 条目」→ 直接改写原始字节 |

protobuf 没有做 decode→encode 全量重写：字段号、未知字段、字段顺序全部原样保留，
只把要删的字段从父消息里摘掉（protobuf 语义上等价于脚本里的 `= null` / `= []`）。

## 规则对照（Loon `[Rewrite]`/`[Script]` → 本插件）

| Loon 规则 | 本插件 | 实现 |
| --- | --- | --- |
| `tiebac.baidu.com/c/s/sync` 删 41 个配置键 + `wl_config` 7 个子键 + 8 个数值置 0/999999999 | `BTBRuleSyncConfig` | JSON |
| 同上 `.index_tab_info` 只留「推荐」、`top_level_navi` 只留 推荐/侧边栏/关注 | 同上 | JSON |
| `tiebac.baidu.com/c/u/user/profile` 删 11 键 + `user.consume_info`、`user.shake_ad_switch.is_show=0`、`custom_grid`/`zone_info` 过滤 | `BTBRuleProfile` | JSON |
| `tieba.baidu.com/c/f/forum/forumGuide` 删 `hot_search` | `BTBRuleForumGuide` | JSON |
| `c/f/frs/frsBottom` 删 `card_activity` | `BTBRuleFrsBottom` | JSON |
| `tiebac.baidu.com/c/f/sidebar/home` 删 game_center/tools/task_list/vip_banner | `BTBRuleSidebarHome` | JSON |
| `getInterestClassList`、`search/discover`、`getForumAlbum`、`hotforum` → `reject_dict(200)` | `BTBRuleBlockJSON` | 本地直接回 `{}` |
| `tieba.baidu.com/mo/q/search/startPage` → mock JSON | `BTBRuleMockStartPage` | 本地回 `{"no":0,"error":"success"}` |
| `[Rule] DOMAIN/IP-CIDR 180.76.76.200 REJECT` | `BTBRuleBlockHost` | 空 200 |
| `frs/page`（FrsPageResIdl） | `BTBRuleProtoFrsPage` | protobuf |
| `ad/getFeedAd`（GetFeedAdResIdl） | `BTBRuleProtoGetFeedAd` | protobuf |
| `b/ad/adBid`（AdBidResIdl） | `BTBRuleProtoAdBid` | protobuf |
| `pb/page cmd=302001`（PbPageResIdl） | `BTBRuleProtoPbPageOld` | protobuf |
| `pb/page cmd=309751`（PbListResIdl） | `BTBRuleProtoPbPageList` | protobuf |
| `excellent/personalized`（PersonalizedResIdl） | `BTBRuleProtoPersonalized` | protobuf |
| `frs/threadlist`（ThreadListResIdl） | `BTBRuleProtoThreadList` | protobuf |
| `frs/generalTabList`（GeneralTabListResIdl） | `BTBRuleProtoGeneralTab` | protobuf |

protobuf 具体删什么（字段号取自 `tieba-proto.js` 的 schema）：

- `FrsPage`：`data.forum.bannerList.app[].goods_info(30)`、`data.threadList[]` 里带 `ala_info(113)`（直播帖）与 `video_info(79)`（视频帖，受开关控制）的条目、`data.live_fuse_forum(116)` 整条、`data.activityhead(23)`（当其 `is_ad(13)!=0`）、`data.pageData.feedList[]` 里 `feed.businessInfo` 含 `is_live_card=1` 的条目
- `GetFeedAd`：`data.recom/frs/pbBanner/pbComment` 四个 App 列表内的 `goods_info`
- `AdBid`：`data.bannerList.app[].goods_info`、`data.bannerList.pbBannerAd` 整条
- `PbPage`：`bannerList.app[].goods_info`、`pbBannerAd.goods_info` 与 `.live_ad(38)`、`recom_ala_info(55)`、`postList[].outer_item(54)/novel_recom_card(67)`
- `PbList`：`data.firstFloor.novel_recom_card`
- `Personalized`：`bannerList.app[].goods_info`、`threadList[]` 的直播帖/视频帖、`live_answer(17)`
- `ThreadList` / `GeneralTabList`：`bannerList.app[].goods_info` / `app_list[].goods_info`


## 界面精简（1.2.0 起：运行时结构驱动）

**1.1.0 为什么全失效（已确证）**：12.0.3 的 `TBClient` 里 `custom_grid` / `common_func_noraml` /
`zone_info` / `my_collection` 全部 0 命中，靠 `/c/u/user/profile` 字段白名单改 JSON 打在了死字段上；
「我的」页入口在 12.0.3 已转成 Lego 卡片（`TBCLegoIDL`、`TBCLegoBaseCardItem -initWithJsonData:`），
底栏也不保证是 `UITabBarController.viewControllers` 形态（另有 `TBCTabBar`/`myTabBtn`/`BBAMultiTabBar`
手写 item）。所以 1.2.0 改成不依赖字段名与固定类名的做法。

| 需求 | 落点 | 做法 |
| --- | --- | --- |
| 底栏去掉「视频」并重排 | `src/BTBTabs.m` | 枚举所有 `TabBar` 命名的控制器挂布局钩子：①数据层按 `viewControllers` 去「视频」；②视觉层在底栏区域按文字找 item 隐藏并等分重排；③认不出容器时按「精确文案=视频 且在屏幕下部」隐藏两层 |
| 「我的」页只留三入口 | `src/BTBPersonal.m` | 枚举类名含 `Personal/Profile/Mine/Lego` 的宿主，在其视图树里按文案找行；黑名单入口连同行隐藏 |
| 去掉创作中心胶囊 | 同上 | 找到「创作中心」行 → 记下 frame → 隐藏 |
| 三入口放到胶囊位置 | 同上 | 三行搬进胶囊 frame：宽=胶囊宽/3、高=胶囊高，图标在上文字在下；同容器内尺寸相近的旧行一并隐藏 |
| 我的帖子同款镂空图标 | 同上 | 把「我的收藏」那行的 `UIImage` 直接赋给「我的帖子」的 `UIImageView` |

配置（`/var/mobile/Library/Preferences/com.ps.baidutbad.plist`）：

| 键 | 默认 | 作用 |
| --- | --- | --- |
| `Enabled` | YES | 总开关 |
| `FilterVideoThread` | YES | 过滤信息流视频帖（1.0.0 行为） |
| `HideVideoTab` | YES | 去掉底栏「视频」Tab |
| `SlimPersonal` | YES | 「我的」页只留三个入口 + 去胶囊 + 三列并排 |
| `DebugLog` | NO | 详细日志；打开后会打印类存在性自检、覆盖类清单、「我的」页视图树采样（≤420 节点） |

日志位置（沙盒 App 写不进 /var，照 AppCacheFree 的做法多路径 + 容器镜像）：

```
/var/mobile/Library/Logs/BaiduTBad.log      # 能写就写这里（RootHide 一般被拒）
/var/tmp/BaiduTBad.log                      # 同上
<App 容器>/tmp/BaiduTBad.log                # 一定有一份：ls /var/mobile/Containers/Data/Application/*/tmp/BaiduTBad.log
```

排查用日志关键字：`[check] 存在/缺失`、`[tab] 视觉层钩子安装`、`[tab] 视觉移除底栏项`、
`[tab] 兜底隐藏底栏`、`[personal] 覆盖类`、`[personal] 第 N 轮整形`、`[personal] 三入口在表格/集合视图里`。

## 配置

不装设置面板，直接写 plist（面板改的也是它）：

```sh
# /var/mobile/Library/Preferences/com.ps.baidutbad.plist
# Enabled           总开关，默认 true
# FilterVideoThread 是否拦截推荐页视频帖，默认 true（与 .lpx 的 Argument 默认值一致）
# DebugLog          详细日志，默认 false（关着也会记录每进程前 24 条事件）
```

## 安装与验证

```sh
dpkg -i BaiduTBad_1.0.0_RootHide.deb   # 或 Sileo/Filza 安装
# 安装后注销（respring），再冷启动贴吧
```

验证：打开贴吧刷十几秒，看日志

```sh
cat /var/mobile/Library/Logs/BaiduTBad.log 2>/dev/null || cat /var/tmp/BaiduTBad.log
```

- 出现 `BaiduTBad 1.0.0 载入 pid=... bundle=com.baidu.tieba log=...` → 注入成功（log= 是实际写入路径）
- 出现 `[net] GET rule=1 ...` / `[json] rule=1 12KB -> 8KB` / `[proto] rule=8 24KB -> 22KB` → 真的拦到并改写了
- 只有载入行、没有任何 `[net]` → 贴吧这批接口没走 `NSURLSession`/`NSURLConnection`，需要换拦截层（见下）

## 已知边界

1. 只在 `NSURLSession` / `NSURLConnection` 这一层拦截。若贴吧某些接口走自研 socket 或 CFNetwork 底层流，不会被改写（日志能看出是哪种情况）。
2. 内部会话刻意不带 `BTBProtocol`，并给请求打 `com.ps.baidutbad.handled` 标记，双重防自我递归。
3. protobuf 改写前有消息类型自检（`looks_like`），类型对不上就原样放行，不改坏别的接口。
4. 响应头里 `Content-Length` / `Content-Encoding` / `Transfer-Encoding` 会被重算（App 内拿到的已是解压后的体）。

## 构建

```sh
./build.sh            # 出 dist/Library/MobileSubstrate/DynamicLibraries/BaiduTBad.dylib
python3 package_deb.py # 出 dist/BaiduTBad_<版本>_RootHide.deb
```

工具链：`~/theos`（Linux 版 clang/ld64/ldid2）+ `iPhoneOS16.5.sdk`。arm64e 三段补丁按既往流程：
`fix_abi.py`（cpusubtype→ABI v1，逐对象）→ `patch_cfstring_auth.py`（cfstring isa 改 auth bind）→
`patch_objc_isa_auth.py`（`__objc_data` 的 isa/superclass 改 auth），最后 `ldid2 -S`。

protobuf 规则可离线自测（不依赖设备）：

```sh
cd tests && gcc -I../src pb_test.c ../src/pb.c ../src/btb_proto.c -o pb_test && ./pb_test
```

## 代码结构

```
src/pb.[ch]        protobuf 线格式解析 / 删字段 / repeated 过滤（纯 C）
src/btb_proto.[ch] 7 个接口的改写规则（纯 C，可单测）
src/BTBRewrite.m   规则匹配、JSON 改写、protobuf 分发、日志与配置
src/BTBProtocol.m  NSURLProtocol 子类 + 内部会话 delegate
src/BTBHooks.m     NSURLSession 钩子注入 protocolClasses、构造入口
tests/pb_test.c    protobuf 规则自测（合成报文）
```

## 逆向分析存档（analysis/）

贴吧 App 12.0.3 的解包与逆向分析结果都在 [`analysis/`](analysis/)：

- `analysis/docs/01_应用架构与源码结构.md`：包结构、Frameworks、内嵌广告 SDK、**Flutter 模块清单**、从二进制还原的源码目录树
- `analysis/docs/02_页面地图.md`：首页 / 吧页 / 帖子详情 / 视频直播 / 个人中心 / 消息 / 搜索 / 设置 / H5 各页的控制器与数据来源
- `analysis/docs/03_网络与接口清单.md`：网络栈、468 条接口分组、**本插件 19 条规则在 12.0.3 的存活情况**
- `analysis/docs/04_protobuf协议.md`：`.tbclient` schema（741 个消息）、`FrsPage`/`PbPage` 关键字段、**lpx 字段 ↔ 12.0.3 字段对照**
- `analysis/docs/05_广告面与插件对照.md`：8 类广告面、规则逐条体检、建议新增的规则、覆盖不到的场景
- `analysis/docs/06_类名词术语表.md`：前缀体系 + 枢纽类速查
- `analysis/dump/`：类清单（13,201 类 / 169,913 选择子，gz 存放）、接口清单、protobuf 字段表、中文文案、源码路径

结论摘要：`frs/page`、`threadlist`、`pb/page`、`generalTabList`、`sync`、`profile`、`hotforum` 仍在；
`getFeedAd`、`adBid`、`getForumAlbum`、`getInterestClassList` 在 12.0.3 已消失；广告主入口改为
`/c/f/frs/getadlist`（`GetADList.DataRes.ad_list`）与 `FrsPage.Adkiller.ad_list`；
吧详情/吧入口/个人中心是 Flutter 页面，网络走 Dart 自己的 socket，进程内 `NSURLProtocol` 覆盖不到。

### 12.0.3 真实结构（1.2.5 起的事实依据，改版先看这里）

- 底栏：`TBCTabBarController` + `TBCTabBar`（UITabBar 子类，按钮是 UIKit 的 `UITabBarButton`），5 项 = **首页 / 进吧 / 频道 / 消息 / 我的**
  （第三项是「频道」，不是「视频」；「视频」是老版本叫法）。删 `viewControllers` 会错位下标；
  只隐藏 `UITabBarButton` 会被 UIKit 下次布局覆盖 —— 必须改 `bar.items` 真删一项。
- 我的页：`TBCDynamicPersonalFunctionsView`（按钮网格，`TBCDynamicPersonalFunctionButton`）
  + `TBCPersonalCreateCenterView`（创作中心胶囊），数据来自
  `TBCDynamicPersonalFunctionsDataSource`（`items` / `collectionItem` / `historyItem` / `cardBagItem` / …）。
  入口不是「行」，是按 items 生成的按钮。
- 日志：`<贴吧容器>/tmp/BaiduTBad.log`。关键行 `[tab] 结构 …`、`[tab] 视觉层移除底栏项`、
  `[personal] items 重写 …`、`[personal] 网格 …`、`[personal] 隐藏创作中心胶囊 …`。

### 1.9.6：右滑返回改为交还宿主系统手势（黑底/触摸泄漏/层级缺失的根因）
1.9.5 真机日志：`栈=[TBCTabBarController, TBCPersonAttentionViewController]`、`下层=TBCTabBarController` ——
「我的」这条栈的栈底就是 tab 容器，所谓"下层页"是 `nav.view` 的后代，自绘"垫一层再位移"在这种形状上必错（黑底、触摸漏给列表、只覆盖挂过手势的 nav）。
1.9.6 恢复宿主 `fullscreenPopGestureRecognizer`（系统级正确：下层页/视差/触摸吞噬/多级返回），我们只补两件事：
① 宿主手势 `Cancelled` 时**同步**解卡（滑一半锁死的真身）；② 心跳兜底重开宿主手势，覆盖进吧→吧→帖子等深层页面。
不再自绘位移（`popViewControllerAnimated:YES` 走系统转场）。

### 2.0.0 正式版（代码清点版）
功能与 1.9.8 一致，只做清理：删掉旧 Flutter 个人页模块（`BTBPersonal.m`/`BTBPPClass.m`，命中 0）与右滑自建动画整组死代码；未用函数/变量清零；
日志默认全关（plist `LogAll` 打开才写，仅保留每次启动一行 `BTBLogBoot`）；`-Wall` 0 warning；源码 6,298 → 5,158 行。

### 2.0.1
适配 Dopamine RootHide + ElleKit 1.2-3（无 substrate 符号依赖）；修消息页「通知权限」引导去掉后的空白（数据层关闭 + 行高返 0）；
逐模块盘点见 `docs/源码盘点-2.0.1.md`。
