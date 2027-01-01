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

## 1.1.0 (2026-12-31)

从「纯网络层去广告」扩展到「界面精简」，新增两个 UI 侧模块（不改动 1.0.0 的任何网络规则）：

### 底栏去掉「视频」并重排（`src/BTBTabs.m`）

- 宿主 `TBCTabBarController` 是 `UITabBarController` 子类，底栏项就是 `viewControllers`。
- 钩 `-setViewControllers:animated:`（入口过滤，来一次滤一次）、`-viewDidLoad`、`-viewDidLayoutSubviews`
  （兜底重排）；判定「视频」用**类名含 `Video`** 或 **tabBarItem.title 含「视频」** 双条件。
- 去掉后调宿主自己的 `layoutTabBarUI` / `relayoutAllTabsVC` / `layoutTabbar` / `layoutFirstTabVC` / `layoutBadge`，
  再 `setNeedsLayout` 底栏，保证 4 项等分不留空位。
- 选中项做了下标重映射：原来选中的 VC 还在就保持选中，否则回到第 0 项。

### 「我的」页只留三个入口 + 去创作中心胶囊（`src/BTBRewrite.m` + `src/BTBPersonal.m`）

- 主路径在 JSON：`/c/u/user/profile` 里**递归**扫所有「入口数组」（元素是带 `title`/`name` 的字典），
  只要这个数组里出现保留项或黑名单项，就按白名单裁到 **我的帖子 → 我的收藏 → 浏览历史** 三项并重排；
  同时删除键名含 `creator` / `creation` / `create_center` / `writer_center` 的创作中心胶囊字段。
- 「我的帖子」外观对齐「我的收藏」：把收藏项里含 `icon`/`img`/`pic`/`style`/`color`/`corner` 的字段抄过去，
  排除含 `jump`/`link`/`scheme`/`href` 的跳转字段（保证点进去还是我的帖子）。
- 兜底在视图层：`TBCDynamicPersonalViewController` / `TBCRebornPersonalHomeViewController` /
  `TBCRebornPersonalTabController` / `TBCDynamicPersonalFunctionsView` 上按**中文文案**藏掉创作中心胶囊与
  黑名单入口（有钱花/度小满/游戏中心/会员中心/我的礼物/卡包/直播/话题/服务中心/免流量/更多），
  并对「我的帖子」的 `UIImageView` 直接复制「我的收藏」的图标。每个实例最多 3 轮，不做周期扫描。
- `DebugLog=YES` 时打印一次「我的」页视图树采样（类名/尺寸/坐标/文案，≤160 节点），便于真机对准。

### 其它

- 新增配置键：`HideVideoTab`（默认 YES）、`SlimPersonal`（默认 YES）。
- 继承方法的钩子一律走 `class_addMethod` 覆盖，避免 `method_setImplementation` 改到
  `UITabBarController` / `UIView` 这类父类而影响整个 App。
- 交付：`BaiduTBad_1.1.0_RootHide.deb`（41,384 字节）。1.0.0 的 deb 移到 `archive/`。

## 1.2.0 (2026-12-31)

**背景**：1.1.0 装机后用户实测「4 个任务一个都没生效」。回查 12.0.3 二进制得到确证：

- `custom_grid`、`common_func_noraml`、`zone_info`、`my_collection`、`collection_entry`
  在 `TBClient` 里 **0 命中**——1.0.0 沿用的「我的页入口字段白名单」在 12.0.3 已是死字段，
  所以走 JSON 的那条主路径根本不可能生效。
- 我的页入口体系在 12.0.3 变成 **Lego 卡片**（`TBCLegoIDL` / `TBCLegoBaseCardItem -initWithJsonData:`，
  协议侧 `Lego.DataRes` 带 `page_id/page_prop/lego` 字段），不再是 `TBCDynamicPersonalFunctionsView`
  里那几个固定 `*Item`。
- 底栏也不保证是「`UITabBarController` 的 viewControllers」形态：`TBCTabBarController` 自带
  `tbcTabBar`(=`TBCTabBar`)、`myTabBtn`、`jumpToVideoTab:`，另有 `BBAMultiTabBar`/`BBAMultiTabItemView`
  这套手写 item 视图，只改 viewControllers 认不出「视频」时就等于什么都没做。

### 改法：从「猜字段/猜类名」改成「运行时枚举 + 视图结构驱动」

- `BTBInstallTabHooks`：先枚举进程内所有类，凡 UIViewController 且类名含 `TabBar`/`Tabbar` 的全挂
  `viewDidLayoutSubviews` / `viewDidAppear:`；每次布局后
  ① 数据层仍按 `viewControllers` 去「视频」（保留 1.1.0 逻辑，带重入保护）；
  ② 视觉层在底栏区域按**文字含「视频」**找 item view，隐藏它并把同级 item 等分重排
  （滚动的底栏同步 `contentSize`/`contentOffset`）；③ 认不出容器时按「精确文案=视频 且位于屏幕下部」兜底隐藏两层。
- `BTBInstallPersonalHooks`：枚举所有类名含 `Personal` / `Profile` / `Mine` / `Lego` 的
  UIViewController/UIView，全部挂 `viewDidLayoutSubviews` / `viewDidAppear:`（不再死磕 4 个类名）。
- `BTBPersonal.m` 新增真正的版面改造：找到「我的帖子/我的收藏/浏览历史」三行与「创作中心」胶囊后，
  记下胶囊 frame → 隐藏胶囊 → 把三行搬进该 frame 做一行三列（宽=胶囊宽/3，高=胶囊高），
  行内改成图标在上、文字在下，并把「我的收藏」的 UIImage 复制给「我的帖子」（同款镂空图标）；
  同容器内尺寸相近的其它同级行一并隐藏。表格/集合视图承载时只做隐藏并把原因写日志（无法改 cell 几何）。
- 日志增强：启动时打印 `[check] 存在/缺失` 类清单、`[personal] 覆盖类：…`、`[tab] 视觉层钩子安装 …`；
  `DebugLog=YES` 时把「我的」页视图树（≤420 节点，含类名/尺寸/文案）写进日志，便于下一轮定位。
- 产物：`BaiduTBad_1.2.0_RootHide.deb`（48,792 字节）。1.1.0 的 deb 归入 `archive/`。

## 1.2.1 (2026-12-31)

**用户反馈 + 崩溃日志定因**：1.2.0 装上后进程直接 `EXC_BAD_ACCESS (SIGSEGV) KERN_PROTECTION_FAILURE`，
栈顶连续几十帧 `BaiduTBad.dylib btb_tab_layout + 0xfdd8` —— **无限自我递归把栈撑爆**。
机理：`viewDidLayoutSubviews` 钩子里隐藏底栏项 + 改 item frame，改 frame 又触发宿主 layout，
再次进钩子，再次改 frame……每轮都多一层栈，直到踩到栈保护页。
另外用户反馈 `BaiduTBad.log` 在 jb 根与 `/var/tmp` 都没有。

### 修法

1. **重入保护**：`__thread int gBTBTabDepth` / `gBTBPPDepth`，重入时只调用原实现、不再改造。
2. **原始 IMP 改存类关联对象**：不再每次进钩子拼 `stringWithFormat:` 查字典（原实现每次调用都分配字符串，
   在布局热路径里既慢又加重递归开销）；子类实例沿父类链找关联 IMP。
3. **幂等**：frame 相同就不写（`CGRectEqualToRect` 提前返回）；行内排版（图标/文字）每行只做一次；
   每个控制器实例最多改造 2 轮。
4. **去掉 `layoutIfNeeded`**：钩子里不再主动触发同步布局。
5. **日志落盘照 `AppCacheFree` 的做法**：候选路径依次 `/var/mobile/Library/Logs` → `/var/tmp` →
   `/var/mobile/Library/Caches` → **App 容器 `tmp/BaiduTBad.log`**，用 POSIX fd 一次 open（`O_APPEND` + `fchmod 0666`），
   并**永远在容器 tmp 再镜像一份**（沙盒 App 只有这里一定写得进）；超过 256KB `ftruncate` 清零。
6. 载入时额外 `NSLog(@"[BaiduTBad] v… loaded … log=…")`，抓 syslog / Console 也能定位。

产物：`BaiduTBad_1.2.1_RootHide.deb`（49,108 字节）。

## 1.2.2 (2026-12-31)

**1.2.1 仍然崩，崩溃栈说明真正的原因**：栈里是
`btb_tab_layout → TBClient(+0x1baa06c) → btb_tab_layout → …` 交替，顶在 `objc_getAssociatedObject`。
交替说明「我们的钩子调用原实现 → 原实现内部又触发一次布局 → 又进钩子」，而 1.2.1 把

```objc
if (orig) orig(self, _cmd);      // ← 原实现内部再触发布局，会重新进到这里
if (gBTBTabDepth > 0) return;    // ← 深度到这才置位，已经晚了
```

深度置位放在了**调用原实现之后**，所以重入时 depth 还是 0，原实现又被调一遍 → 无限递归。

### 修法

- 深度计数改到**调用原实现之前**置位；重入时**连原实现一起跳过**，彻底断链（tab 与 personal 两个模块都改）。
- 新增**延时复查**：`viewDidAppear:` 时启动 0.35s 间隔、最多 4 次的 NSTimer，在 layout 过程之外再应用一次改造，
  这样即使 layout 钩子里那次被跳过，最终 UI 仍会被改到（同时避免在 layout 里跟宿主互相触发）。
- 日志增加系统日志镜像：前 120 条除写文件外再 `NSLog("[BaiduTBad] …")`，
  文件取不到时可用 `log show --predicate 'eventMessage CONTAINS "BaiduTBad"'` 看。

产物：`BaiduTBad_1.2.2_RootHide.deb`（50,632 字节）。1.2.1 归入 `archive/`。

## 1.2.3 (2026-12-31)

**问题**：1.2.2 装机后容器 tmp 里只看到别的插件的 `AppCacheFree.log`（空文件），`BaiduTBad.log` 全盘搜不到。
说明我们的日志一次都没落盘，不是重名冲突（`AppCacheFree.log` 是 AppCacheFree 自己的）。

**原因**：`BTBResolveLogFDs` 的容器候选只取 `NSTemporaryDirectory()` 一个来源，且它在 dylib 构造期
（很早）可能拿不到值 → 只剩 `/var/mobile/Library/Logs`、`/var/tmp`、`/var/mobile/Library/Caches` 三个
沙盒必拒的路径 → 四个候选全失败，文件从未创建。崩溃又发生在第一次布局里，来不及再试第二次。

### 修法

- 容器候选改成 **`NSHomeDirectory()` 优先**：`<容器>/tmp` → `<容器>/Documents` → `<容器>/Library/Caches`，
  再拼 `NSTemporaryDirectory()`（可能为 nil 时不再影响其它候选），最后才是三个 `/var` 路径。
- 打开成功后**立刻写一行** `=== BaiduTBad log opened ===`，避免出现"空文件以为没工作"的误判；
  镜像同样写一行 `(mirror)`。
- 全路径失败时把每个候选的 `errno` 打到 `NSLog`（最多 5 次），下次就不会只能靠猜。

### 另外（针对反复崩溃的保险）

- **所有界面改动移出 layout**：`viewDidLayoutSubviews` / `layoutSubviews` 里只**排一个延时复查**
  （0.20s 间隔、最多 6 次的 NSTimer），真正的隐藏/改 frame 全部在 layout 之外执行。
  这样即使宿主在自己的布局里再触发布局，也不存在「改 frame → 再布局 → 再改」的回路。
- 重入深度依然在调用原实现之前置位、重入时连原实现一起跳过（双保险）。

产物：`BaiduTBad_1.2.3_RootHide.deb`（51,888 字节）。1.2.2 归入 `archive/`。

## 1.2.4 (2026-12-31)

**1.2.3 的日志拿到了**（`<容器>/tmp/BaiduTBad.log`，镜像文件也在），关键事实：

- 载入正常、无崩溃：`BaiduTBad 1.2.3 载入 pid=15240 … log=<容器>/tmp/BaiduTBad.log`
- 类存在性自检：`[check] 存在：TBCTabBarController,BBATabBarController,BBAMultiTabBar,BBAMultiTabItemView,
  TBCTabBar,TBCDynamicPersonalViewController,TBCRebornPersonal*,TBCDynamicPersonalFunctionsView,
  TBCLegoTableViewController,TBCLegoIDL,TBCLegoBaseCardItem`，缺失项为空。
- 钩子都装上了：`[tab] 视觉层钩子安装 6 个类 / 11 个方法`（含 `TBCTabBarController`、`UITabBarController`），
  `[personal] 钩子安装 131 个类 / 158 个方法`。
- 但整份日志里**没有任何一条 `[tab] 移除底栏项 / 视觉层移除 / 兜底隐藏`，也没有 `[personal] 第 N 轮整形`**
  → 钩子跑了但**没找到锚点**（底栏里没有文本「视频」的可见 label，我的页里也没找到那三行的文案）。
- 顺带暴露：`[hook] swizzle 失败 initWithConfiguration:delegate:delegateQueue:`（不影响已生效的两个工厂钩子），
  日志现在会打出「原方法/替换方法是否存在」。

### 本版只做取证（不盲改）

- `[tab] 结构 cls=… vcs=N [标题(VC类名),…] 下部文字=[…]`：每个底栏类首次进入时打一条，
  直接给出「底栏到底有几项、每项标题是什么、下部可见文字有哪些」。
- `[personal] 进入 <类> 文字采样=[…]`：每个宿主类首次进入时采样最多 40 条短文案，
  直接看到「我的」页真实入口叫法（我的帖子/我的收藏/浏览记录/浏览历史…）。
- 「我的」页视图树采样改为即使没开 `DebugLog` 也会打一次（≤420 节点，含类名/尺寸/文案）。
- swizzle 失败日志补上「原方法/替换方法/isClass」三个布尔。

产物：`BaiduTBad_1.2.4_RootHide.deb`（53,512 字节）。1.2.3 归入 `archive/`。

## 1.2.5 (2026-12-31) —— 首次拿到真实结构，改按类做

1.2.4 的日志（用户回传，19:15:40 起）给出了决定性事实：

```
[tab] 结构 cls=TBCTabBarController vcs=5
       [首页(TBCChoicenessScrollViewController),进吧(UIViewController),频道(UIViewController),消息(UIViewController),我的(UIViewController)]
       下部文字=[首页,进吧,消息,我的,频道,…]
```

### 根因：1.1.0～1.2.4 一直在找不存在的东西

- **底栏第三项叫「频道」，不是「视频」。** 五版全部按「视频」匹配，`BTBTabVCIsVideo` 恒为 NO，
  `BTBTabVisualApply` 永远搜不到文本 → 一条改造日志都没有。用户最初的原话就是「底栏的**频道**去掉」，
  是后续需求描述把它记成了「视频」，代码跟着错到底。
- **「我的」页不是「行」，是按钮网格。** dump 显示 `TBCDynamicPersonalFunctionsView` 由一堆
  `TBCDynamicPersonalFunctionButton` 组成，数据来自 `TBCDynamicPersonalFunctionsDataSource`
  （`collectionItem` / `historyItem` / `cardBagItem` / `liveItem` / `membershipItem` / `serviceCenterItem` / `items`）。
  旧代码在里面找「我的帖子/我的收藏/浏览历史」三「行」并搬 frame，方向本身就不成立。
- 附带修掉一个长期隐性 bug：`BTBTabScheduleRecheck` 用「host 上有没有 timer 关联」判重，
  但收尾时只 invalidate 不清关联 → **整个进程只会修第一次**，之后任何 layout 都不再排复查。

### 改法

**底栏（需求 1）**：数据层过滤**主动停用**。`TBCTabBarController` 的底栏是 `TBCTabBar` 自绘
（`tbcTabBar` / `myTabBtn` / `jumpToVideoTab:` 按固定下标走），删 `viewControllers` 会让下标整体左移
——点「我的」会跳到「消息」。改成纯视觉层：按文案「频道」/「视频」定位 item → `hidden` + `alpha=0` →
同级可见项按屏幕左右顺序（`frame.origin.x` 排序，不再按 `subviews` 顺序）等分整条宽度。
等分对象加了「单项宽度 ≤ 底栏宽 45%」过滤，避免把整条背景容器也切成一格。

**我的页（需求 2/3/4）**：新增 `src/BTBPPClass.m`，挂在三个类上：
- `TBCDynamicPersonalFunctionsDataSource -bindData:` → `items` 重写成恰好三项
  `[我的帖子, 我的收藏, 浏览历史]`；「我的帖子」没有现成项时**从「我的收藏」克隆**
  （KVC 拷 `title/iconName/showRedPoint/btnType`），图标天然同款镂空（需求 3）；
  其余 11 个入口随 `items` 消失（需求 2 的入口部分）。
- `TBCDynamicPersonalFunctionsView -setupSubviews / -refreshColorAndSetupSubviews` →
  收集 `FunctionButton`，只留三项，按 [帖子,收藏,历史] 排一行三列（宽=网格/3、高=网格高）（需求 4）。
- `TBCPersonalCreateCenterView -setupSubviews` → 隐藏胶囊并把高度压成 0，下方内容自然上移占位（需求 2 的胶囊部分）。
- 宿主布局会把 frame 写回去 → `BTBPPKeeper` 0.2s×6 复查把改动压回；`BTBPPKeepViews` 结束后清空。
- 旧的「文案找行 + 搬 frame」整段停用（`BTBPPApply` 里采样后直接 return），只保留视图树导出（深度放到 8、预算 900），
  两套逻辑不再互相打架。

产物：`BaiduTBad_1.2.5_RootHide.deb`（54,092 字节）。1.2.4 归入 `archive/`。

## 1.2.6 (2026-12-31) —— 底栏改成真删 items；切 Tab 时抓整窗视图树

1.2.5 的日志（19:22:26 载入）已经证明「命中」了，但仍有两件事没成：

```
[tab] 视觉层移除底栏项「频道」 UITabBarButton 71x48 bar=TBCTabBar
[tab] 视觉层等分重排 4 项，单项宽 94 bar=TBCTabBar
… 0.4s 后 …
[tab] 视觉层移除底栏项「频道」 UITabBarButton 71x48 bar=TBCTabBar   ← 又一次
```

### 根因：`TBCTabBar` 是 UITabBar，按钮由 UIKit 按 items 自己摆

只把 `UITabBarButton` 设为 `hidden` + 手写 frame，等于跟 UIKit 的 `layoutSubviews` 抢位置：
每次布局它都按 `items`（5 个）重新摆一遍，我们的 94pt 等分立刻被覆盖，洞留在原位。
所以「移除成功」是真的，界面没排版也是真的 —— 两者可以同时成立。

**改法**：直接改 `bar.items`。定位到「频道」按钮后，按按钮的左右顺序求下标，
再从 `items` 里删掉那一项（先按标题校验下标，顺序不一致就按标题重找，避免误删别的 tab）。
item 对象还是原来那些，`UITabBarController` 的 item→VC 映射不受影响，
所以点「我的」仍然进「我的」，不会错位。删完 UIKit 自己把 4 项等分排满。
没有 `items` 数组的自绘栏才退回「隐藏 + 手动等分」。

### 「我的」页：日志只能证明没被打开过

用户回传的这份 1.2.5 日志从 `19:22:26.277 载入` 起，到 `19:22:28.95` 结束（共 2.7 秒，全是 HTTPDNS 探测），
期间**没有任何 `[personal]` 行**，也没有任何一次 Tab 切换。也就是说这一轮「我的」页根本没进过，
`items 重写` / `网格` / `胶囊` 三条日志没有出现，不能说明代码没命中。

为避免再来一轮「装了但没人看」的往返，本版加了切 Tab 取证：
- `TBCTabBarController -setSelectedIndex:` 装探针，打 `[tab] 选中 index=N（类名）`；
- 每次切 Tab 后 0.9s 把**整个窗口视图树**导出一次（≤700 节点，含类名/尺寸/文案，最多 3 次），
  标签 `[probe] 窗口视图树`。原生还是 Flutter（出现 `FlutterView` 就说明这页不是 ObjC 渲染）一眼可判。

产物：`BaiduTBad_1.2.6_RootHide.deb`（57,228 字节）。1.2.5 归入 `archive/`。

## 1.2.7 (2026-12-31) —— 底栏定位到「五等分槽位里的第 3 槽」，items 删除加诊断

1.2.6 的日志（19:27:41 载入）第一次拿到了 **TBCTabBar 自己的布局真相**：

```
TBCTabBar 375x83@0,729
  UITabBarButton 71x48@2,1     「首页」
  UITabBarButton 71x48@77,1    「进吧」
  UITabBarButton 71x48@152,1   「频道」   ← 中间那一槽
  UITabBarButton 71x48@227,1   「消息」
  UITabBarButton 71x48@302,1   「我的」
```

- 底栏是 **5 个等宽槽位（75pt 间距、按钮 71x48）**，「频道」不是浮动按钮，就是第 3 槽。
  1.2.6 里我们把它 `hidden` 后，槽位仍然留着 → 中间一个洞，这就是「还没有排版」。
- 1.2.6 的 `setItems:` 那条路**一声不响地失败了**（日志里既没有删除成功也没有异常），
  说明它在某个守卫处提前 return：要么 `items` 读不到，要么下标对不上，要么 `setItems:` 抛异常被吞掉。
- 顺带发现另一个坑：`[probe]` 的 3 次预算在启动时被 `选中 index=0` 连发几次全部吃光，
  等他真的点「我的」时已经没预算了 —— 所以三轮日志里一次都没抓到「我的」页。

### 本版

1. `BTBTabDropBarItem` 全流程加诊断：先打 `items 诊断 bar=… items=N 按钮=M 按钮序=i item标题=[…]`，
   再按标题校验下标；`TBCTabBar setItems:` 抛异常时打 reason，并**直接调用 `UITabBar` 的实现绕过它**
   （`class_getMethodImplementation([UITabBar class], @selector(setItems:))`）；成功后 1.0s 再打一条
   `[tab] 自查 bar=… items=N 按钮=M [标题@x(hid)]`，确认 TBCTabBar 没把项加回去。
2. 等分兜底改成**只改横向**（x 与宽度），不再强改 71x48 → 94x83：
   上一版按钮被拉宽但图标/文字留在原位，视觉上更糟。
3. `[probe]` 改为「每个 index 只抓一次、最多 6 次」，且同一 index 重复选中直接跳过，
   保证真正切到「我的」时还有预算。

产物：`BaiduTBad_1.2.7_RootHide.deb`（59,404 字节）。1.2.6 归入 `archive/`。

## 1.2.8 (2026-12-31) —— items 走不通（UIKit 明确禁止），改接管 TBCTabBar 的 layoutSubviews

1.2.7 的诊断日志把最后一块拼图给出来了：

```
[tab] items 诊断 bar=TBCTabBar items=5 按钮=5 按钮序=2 item标题=[首页,进吧,频道,消息,我的]
[tab] TBCTabBar setItems: 抛异常：Directly modifying a tab bar managed by a tab bar controller is not allowed.
[tab] UITabBar setItems: 也异常：Directly modifying a tab bar managed by a tab bar controller is not allowed.
```

- **`setItems:` 这条路是死的**：只要 bar 挂在 UITabBarController 上，UIKit 就拒绝，
  连直接调用 `UITabBar` 自己的 IMP 也一样被拦。所以 1.2.6 的「静默失败」不是我们的 bug，是系统硬限制。
- 底栏真实几何：5 个按钮各 71x48，按 75pt 间距摆在 5 个槽位里，`频道` 在第 3 槽（x=152）。
- 1.2.6/1.2.7 的等分把按钮拉成 94x48，但 UITabBarButton 内部的图标/文字不会跟着重新居中
  （实测 label 仍停在 x=25），所以看上去"变宽了但没排版"。

### 改法

1. 放弃 `setItems:`，只记录一次「禁止改 items」。
2. 接管 `TBCTabBar -layoutSubviews`：**每次布局之后**隐藏「频道」按钮，并把其余可见按钮的**中心**
   摆到 `底栏宽 / 可见数` 的各槽位中心，**按钮自身尺寸保持 71x48 不变**（图标/文字因此在按钮内居中）。
   因为是在 layout 之后立刻施加，UIKit 再也盖不回去，不需要靠定时器反复修补。
3. `BTBTabVisualApply` 里也同步改成槽位重排，不再调用拉宽版本。

产物：`BaiduTBad_1.2.8_RootHide.deb`（58,968 字节）。1.2.7 归入 `archive/`。

## 1.2.9 (2026-12-31) —— 红点跟随消息；按钮内部重新 layout

1.2.8 的 `[probe]` 窗口树确认了两件事：

```
TBCTabBar
  UITabBarButton 71x48@11,1   「首页」
  TBCNavigationBarBadgeView 16x16@268,2   ← 红点是 bar 的直接子视图，不属于按钮
  UITabBarButton 71x48@105,1  「进吧」
  UITabBarButton 71x48@199,1  「消息」
  UITabBarButton 71x48@293,1  「我的」
  UITabBarButton [hid]71x48@152,1 「频道」
```

- 按钮已经按 4 槽均分到位（中心 46.5 / 140.5 / 234.5 / 328.5，理想值 46.9 / 140.6 / 234.4 / 328.1）。
- **红点 `TBCNavigationBarBadgeView` 是 `TBCTabBar` 的直接子视图**，由 `TBCTabBarController -layoutBadge`
  按「5 槽」坐标摆。我们把「消息」从 x=227 挪到 x=199，红点还留在 268 → 看起来红点飘在按钮右外侧。
- 另外 `UITabBarButtonLabel` 的坐标变成了 `@0,0`：只改 `center` 不会让 `UITabBarButton`
  重新布局它的图标/文字。

### 改法

1. 每次底栏 `layoutSubviews`（UIKit 已按 5 槽摆好、红点也在原槽位）时，**先**为每个红点找最近的可见按钮，
   记下横向偏移 `dx`；**再**把按钮中心挪到 4 槽中心；最后按 `新按钮中心 + dx` 放回红点。
   因为 `dx` 是在 UIKit 原始布局上算的，下一轮 layout 仍然稳定，不会逐次漂移。
2. 挪完中心后对该按钮 `setNeedsLayout` + `layoutIfNeeded`，让 `UITabBarButton` 自己把图标/文字重新居中。

产物：`BaiduTBad_1.2.9_RootHide.deb`。1.2.8 归入 `archive/`。

## 1.3.0 (2026-12-31) —— 红点锚到按钮右上角；点击探针改挂 didSelectItem

### 红点跑到左上角的原因

1.2.9 用的是「红点相对所属按钮中心的偏移 dx」：第一轮算 dx 时按钮还在 UIKit 的 5 槽位置，没问题；
但**每一轮 `layoutSubviews` UIKit 都会把按钮摆回 5 槽，我们再挪走**，而红点每一轮都是拿"已被挪过"的
位置重新算 dx —— 偏移被反复累加，红点一轮比一轮靠左，最后爬到按钮左上角。

改法：第一次见到红点时缓存**它相对所属按钮右边沿的间距 gap**（实测 `268 - 298 = -30`），
之后每轮都用「当前按钮右边沿 + gap」摆放。这样与按钮在哪个槽无关，稳定落在右上角。
日志：`[tab] 红点跟随（锚定按钮右上角）：消息@240`。

### 为什么「点了不止一次我的」日志里没有记录

之前只有 `-setSelectedIndex:` 一个探针，而用户点击走的是
`-tabBar:didSelectItem:`（UITabBarController 内部改 `_selectedIndex` ivar，不经过 setter），
所以除了启动时那一次 `选中 index=0`，点击行为一条都记不到。

本版补上 `-tabBar:didSelectItem:` 探针：每次点击打
`[tab] 点击底栏项「我的」 items序=4（TBCTabBarController）`，并在 0.9s 后抓一次整窗视图树
（最多 8 次）。这样即使「我的」页不经过我们那 131 个 Personal/Lego 钩子，也能从视图树里看到它到底是什么。

产物：`BaiduTBad_1.3.0_RootHide.deb`。1.2.9 归入 `archive/`。

## 1.3.1 (2026-12-31) —— 红点钉右上角；确认「我的」页是 Flutter 渲染

### 红点

1.2.9 用「相对按钮中心的偏移」、1.3.0 用「缓存相对右边沿的间距」，两者都错在**用当前位置反推偏移**：
按钮每轮被 UIKit 摆回 5 槽再被我们挪走，反推出的偏移一轮偏一点 —— 1.2.9 红点爬到左上角，
1.3.0 停在 `x=211`（消息槽 199..270 的内侧）。本版不再推算，直接钉：
`x = 按钮右边沿 - 红点宽 - 2`、`y = 按钮顶 + 2`。与槽位无关，每轮结果相同。
日志：`[tab] 红点钉在按钮右上角：消息@248,3`。

### 「我的」页：Flutter 渲染，四条需求从根上无法用 ObjC 钩子实现

补上 `tabBar:didSelectItem:` 探针后，点击「我的」能记到 `[tab] 点击底栏项「我的」 items序=4`，
紧接着 `[probe]` 视图树里是这个结构：

```
UIViewControllerWrapperView 375x812
  UIView 375x812
    FlutterView 375x729@0,0      ← 整页由 Flutter(Dart) 绘制
TBCTabBar 375x83@0,729
```

结论：`我的` 页跑在 `App.framework` 的 Dart 侧（`flutter_assets/packages/personal_center`），
视图里没有 `TBCPersonalCreateCenterView` / `TBCDynamicPersonalFunctionsView` 这些原生类，
所以 1.2.5 起那 131 个类钩子、`bindData:`/`setupSubviews` 重写、胶囊隐藏**一件事都不可能生效**。
之前所有版本在「我的」页上的失败都不是匹配条件写错，而是**这一页根本不是 ObjC 渲染**。

产物：`BaiduTBad_1.3.1_RootHide.deb`。1.3.0 归入 `archive/`。

## 1.4.0 (2026-12-31) —— 自建原生页顶替「我的」（Flutter 页不再参与渲染）

### 为什么必须换实现路径

1.3.1 的 `[probe]` 已证明「我的」页整页是 `FlutterView 375x729`（Dart 绘制）。
Flutter 的界面由 Dart 侧 widget 树决定，ObjC 运行时里没有对应的 UIView/UILabel，
任何 `swizzle` 都改不到它。所以「去胶囊 / 去 11 个入口 / 只留三行」这三条在 Flutter 页内部**不可能实现**，
唯一可行的是：**盖一层原生页**，视觉上把 Flutter 页整页替换掉。

### 做法（`src/BTBMyPage.m`）

| 环节 | 实现 |
| --- | --- |
| 触发 | `swizzle` `FlutterView -didMoveToWindow`（Flutter.framework 里的真实 ObjC 类） |
| 只作用于「我的」 | 底栏最后一项被选中 **且** 该 FlutterView 在其视图树里（否则别的 Flutter 页会被误盖） |
| 替换 | 在 FlutterView 的父视图上挂 `BTBMyPageView`（frame = FlutterView.frame，`autoresizingMask` 自适应）；`FlutterView.alpha = 0` |
| 用户卡 | 头像 58pt 圆 + 昵称 20pt 半粗 + 副标题 12pt，数据取自 `SAPIMainManager.currentLoginModel`（`displayname`/`uname`/`uid`/`os_headImgURLString`/`portrait`） |
| 头像地址 | 优先 `os_headImgURLString`；否则按二进制里的模板 `https://himg.bdimg.com/sys/portrait/item/%@.jpg` 拼 |
| 三入口 | 一行三个等分，图标在上（SF Symbols 线性镂空 `doc.text` / `star` / `clock.arrow.circlepath`）、文字在下；行高 66pt，位于用户卡正下方，即原创作中心胶囊的位置 |
| 点击 | 我的帖子 → `TBCRebornPersonalPostViewController initWithUserID:isHost:`（兜底 `TBCMyPostViewController` + `setUserID:`）；我的收藏 → `TBCFavoriteForumViewController` / `TBCPersonFavouriteBarsViewController`；浏览历史 → `TBCUserHistoryViewController initWithSourceType:forumName:dateFilter:` |
| 120Hz | 整页只有静态 `UILabel`/`UIImageView`/`UIControl`，无 `UIVisualEffectView`、无滚动视图、无阴影光栅化、无定时器；头像一次后台下载后回主线程赋值 |

### 踩过的坑（都写进代码注释）

1. **swizzle 继承方法必须先把实现落到本类**：`FlutterView` 的 `didMoveToWindow` 继承自 `UIView`，
   `class_getInstanceMethod` 返回的是 `UIView` 的那个 Method；直接 `method_exchangeImplementations`
   等于把 `UIView` 的实现换掉 —— 全 App 每个视图的 `didMoveToWindow` 都会跑到我们的函数里。
   正确顺序：`class_addMethod(cls, orig, 继承来的 IMP, types)` → `class_addMethod(cls, repl, ...)` →
   `method_setImplementation(repl, newImp)` → `method_exchangeImplementations`。
2. **不用 `objc_msgSend` 强转**：本工具链（iPhoneOS16.5.sdk + clang）对 `objc_msgSend` 的函数指针强转报
   `too few arguments to function call`，改用 `NSInvocation`（顺便天然处理 BOOL/NSInteger 参数类型）。
3. 布局不写 `layoutSubviews` 钩子：`BTBMyPageView` 自己算自己的 frame，宿主尺寸变化靠 `autoresizingMask`，
   避免 1.2.x 那类「layout 里改 frame 自我递归」。
4. `BTBMyEntryView` 重写 `touchesBegan/Ended` 做按压反馈，不用 UIButton 的 imageEdgeInsets 老 API。

产物：`BaiduTBad_1.4.0_RootHide.deb`（73,376 字节）。

## 1.4.1 (2026-12-31) —— 修 1.4.0 启动崩溃（swizzle 递归）；红点改为搭在图标角上

### 1.4.0 崩溃：`btb_fv_didMove` 无限递归（用户崩溃日志 A08DCF91）

栈里 `btb_fv_didMove` 连排 100+ 帧、`EXC_BAD_ACCESS KERN_PROTECTION_FAILURE`（栈被递归吃穿）。
根因是自己 swizzle 时调错了「原实现」：

```
method_exchangeImplementations(m1, m2) 之后：
  didMoveToWindow          → 我们的 btb_fv_didMove
  btb_fv_didMoveToWindow   → 原来的 FlutterView 实现
```

而 1.4.0 的 `btb_fv_didMove` 里写的是 `objc_msgSend(self, _cmd)` —— 交换后 `_cmd == didMoveToWindow`
已经指向**本函数自己**，于是自己调自己。正确写法是调**替换选择子**：
`objc_msgSend(self, @selector(btb_fv_didMoveToWindow))`。同时加 `depth` 重入守卫兜底。

> 这条与 1.2.0 的「layout 钩子改 frame 自我递归」是同一类错误的两个变种：
> swizzle 出来的替代实现里，`_cmd` 永远是**被替换的那个选择子**，不是原来的选择子。

### 红点：从「按钮右上角」改成「图标右上角 + 5pt 交集」

用户实测「红点跟消息图标分得太开」。原因是锚点取错了：`UITabBarButton` 是 71x48，
里面的图标只有 ~26x26 且居中，钉在按钮右上角自然离图标很远。
本版在按钮子树里找 `UIImageView`（`UITabBarSwappableImageView`）作为锚点，换算到 tabBar 坐标系后：

```
x = 图标 maxX - 5      // 红点左半压住图标的右上角，形成「一点点交集」
y = 图标 minY - 5
```

找不到图标时退回按钮 frame（日志会打 `(锚按钮)`）。日志文案：`[tab] 红点搭在图标右上角（5pt 交集）：消息@43,0(锚图标)`。

产物：`BaiduTBad_1.4.1_RootHide.deb`。

## 1.5.0 (2026-12-31) —— 我的页即刻挂载 + 顶栏(扫一扫/设置) + 关注粉丝吧 + 红点贴图标

### 1. 我的页“加载太慢”的真因：页面被挂成了 0x0

1.4.1 日志：`[my] 「我的」页已替换为原生页（FlutterView 0x0 已隐）`。
页面尺寸取的是 `FlutterView.frame`，而 Flutter 引擎刚建出视图时 frame 是 `0x0`
（真正的 375x729 是稍后才赋的），于是原生页挂成 0x0、看不见，要等下一次 `didMoveToWindow`
再挂一次才“慢慢出现”。

修法（两条一起上）：
- 尺寸改用**宿主 VC 的 `view.bounds`**，不再依赖 FlutterView 的 frame；
- 点中「我的」（`tabBar:didSelectItem:`）时**立刻**挂载，并先把 `selectedIndex` 摆到该项
  （didSelect 早于 selectedIndex 更新）。Flutter 引擎起来要几百 ms，等它起来再挂必然有空白期。

### 2. 补齐用户卡区域

- 左上角 扫一扫 → `TBCQRCodeScannerViewController`
- 右上角 设置 → `TBCSettingViewController`
- 头像下一行：`关注 xx   粉丝 xx   吧 xx`（数字 14pt 半粗、标签 11pt 灰）
  数据取 `TBCPersonalInfoManager.cachedProfile` / `personalInfoModel.profile`，
  逐字段试 `followNum|followCount|concernNum` / `fansNum|fansCount` / `forumNum|forumnum|forumCount`
  及 `profile.user.*`；取不到显示 `-`，日志打 `[my] 统计数据 …（profile=类名）`

### 3. 红点：1.4.1 反而更远的原因

1.4.1 日志 `消息@265,0(锚按钮)` —— 按钮里没找到图标，走到了按钮兜底分支，
而兜底公式写成了 `按钮 maxX - 5`（漏减红点自身宽度），比 1.4.0 的 `maxX - 16 - 2 = 252` 更靠右。

本版锚点优先级 + 最终位置：
1. 按钮内 `UIImageView`（尺寸 8..40 才算图标，避免抓到整宽的背景图）→ 用它自己的 rect；
2. 否则用 `UITabBarButtonLabel` 反推：图标框 = `(label.midX - 13, label.minY - 28, 26, 26)`；
3. 最后才用按钮几何框 `(按钮 midX - 13, 按钮 minY + 2, 26, 26)`。

三种情况统一按 `x = 图标 maxX - 5`、`y = 图标 minY - 5`（与图标 5pt 交集，搭在角上）。
日志会标锚点来源：`(锚图标)` / `(锚图标(label反推))` / `(锚图标(几何))`。

产物：`BaiduTBad_1.5.0_RootHide.deb`。

## 1.6.0 (2026-12-31) —— 入口改走 App 自己的路由 key、统计项拉开间距、彩色图标、整页可滚动

### 1. 「我的收藏」打开成「进吧」：类选错了

1.5.0 用的是 `TBCFavoriteForumViewController`。它在二进制里的方法为
`initBarSquareModel` / `loadBarSquareInfoFromCache` / `gotoRecommendForumTabIfNeed` / `hasGotoRecommendForumTab`
—— 这是**吧广场**页，所以点进去看到的是「进吧」。

真正的入口本版从二进制里挖到了：Flutter 侧打开原生页用的 key 常量（`App.framework` 与主二进制里都有）

```
kNativePageKeyMyPostAndReply   我的帖子
kNativePageKeyMyCollection     我的收藏
kNativePageKeyViewHistory      浏览历史
kNativePageKeyQRCodeScanner    扫一扫
kNativePageKeySetting          设置
```

于是新增 `BTBMyOpenPageKey()`：调 `TBCFlutterRouter -open:urlParams:exts:completion:`（先尝试取实例，
取不到就 `alloc/init`，并把当前 `navigationController`、`presentWindow` 设进去）。
这就是 App 自己打开这些页面的方式，内容不会再错。
兜底：`performSelector:afterDelay:0.9` 检查顶页有没有变化，没变才退回原生 VC 类
（收藏类兜底改为 `TBCFavoriteForumCategoryTabViewController` / `TBCPersonFavouriteBarsViewController`，
**不再用**吧广场那个）。日志：`[my] 路由 open key=…` / `[my] 路由生效（1）：顶页已变 …`。

### 2. 关注 / 粉丝 / 吧 挤在一起

原来是拼成一个 attributed string，中间只有 3 个空格，数字变长就贴在一起。
本版拆成三个独立 `UILabel`，各自 `sizeThatFits` 取宽，**项间距固定 24pt**，数字多长都不会挤。

### 3. 图标要彩色的

原页那三个图标是服务端下发的图片（`personal_center` 的 Flutter 资源里只有 `icon_mask_Crown24.webp` 一张，
本地没有这三个图标），离线拿不到原图。本版改用同风格**实心彩色字形**：
我的帖子=蓝 `doc.text.fill`、我的收藏=橙 `star.fill`、浏览历史=青 `clock.fill`，
统一 `UIImageRenderingModeAlwaysTemplate` + 各自 tintColor。要换成别的图形/颜色，说一声即可。

### 4. 整页要能上下滑、有触顶触底 Q 弹

页面重构成 `UIScrollView + contentView`：`alwaysBounceVertical = YES`、隐藏滚动条、
`contentInsetAdjustmentBehavior = Never`；内容高度不足一屏时按 `bounds.height + 1` 撑开，
所以内容很少也能拖动并有橡皮筋回弹。整页仍是静态控件，120Hz 无压力。

产物：`BaiduTBad_1.6.0_RootHide.deb`。

## 1.7.0 (2026-12-31) —— 消息页屏蔽、入口全部改回原生类、统计数字改按 ivar 扫描

### 0. 根因（1.6.0 全废的原因）

1.6.0 把五个入口交给 `TBCFlutterRouter -open:key:` 传 `kNativePageKey*`。真机日志已经打得很清楚：

```
[my] 路由 open key=kNativePageKeyMyCollection
[my] 路由生效（1）：顶页已变 FLBFlutterViewContainer
```

**开出来的是 `FLBFlutterViewContainer` —— 一个空的 Flutter 容器页**，因为那个 router 实例是我们
`alloc/init` 出来的，没有注册任何页面规则，key 只被当成了一个没有内容的 Dart 页面名。
所以「点进去全白」。这条路由**彻底作废**，五个入口一律回到直接 `alloc` 原生 VC。

### 1. 消息页屏蔽（新增 `src/BTBMsg.m`）

消息页是原生 `TBCMessageCollectionView`（UICollectionView 子类，1.2.x 探针树里就在），所以按视图过滤：

- 关键词命中即隐藏整条 cell：`活动君`（贴吧活动君v1）、`通知权限` / `打开通知` / `开启通知` / `开启推送`；
- `TBCMessageFeedHeaderPushNoticeCell`（通知权限引导 cell）不看文案，直接隐藏；
- 挂三处钩子：`TBCMessageCollectionView -layoutSubviews`、`TBCMessageContainerViewController` 等 5 个
  消息 VC 的 `-viewDidAppear:`；
- 只写 `hidden` / `alpha`，**绝不写 frame**（布局里写 frame 会自我递归到 watchdog，1.5.x 的坑）；
- 全树扫描 0.12s 节流，滚动时不会变成每帧扫描。

### 2. 五个入口改回原生 VC，收藏换成 `TBCPersonMarksViewController`

marks = 收藏。它的方法表有 `marksModel` / `updateMarks` / `updateMarksByDict:` / `addFavoriteReturn` /
`favoritePostId`，一整套收藏列表逻辑 —— 这才是「我收藏的帖子」。

已彻底排除的两个错类：
- `TBCFavoriteForumViewController`：`initBarSquareModel` / `gotoRecommendForumTabIfNeed` → **吧广场**（就是「跳进吧」）；
- `TBCFavoriteForumCategoryTabViewController`：`tabListModel` / `categoryTabModel` / 视频 cell / 吧推荐 cell → **分类信息流**，不是收藏。

### 3. 关注 / 粉丝 / 吧 全是「-」

1.6.0 是猜字段名（`followNum` / `fansNum` / `forumNum`）。日志显示 `profile=TBCUserProfileItem`，
而这个类**根本没有这三个字段**（它的成员是 `user` / `antiStat` / `postItemList` / `concernedForumList` …），
数字在它的 `user` 子对象里。

本版不再猜：直接把 `profile` 及 `user` / `profile` / `userInfo` / `*InfoItem` 子对象的**数字型 ivar 全扫一遍**，
按名字归类（forum/bar → 吧；fans → 粉丝；follow/concern → 关注），并打印命中清单：

```
[my] 统计数据 关注=… 粉丝=… 吧=…（profile=…；命中=TBCUserProfileItem.user.xxx=…）
```

「吧」还有一条独立兜底：`profile.concernedForumList` 的条数。

### 4. 三个统计项 + 用户卡都可点

- 关注 → `TBCPersonAttentionViewController initWithUserID:userSex:type:`，type=0；
- 粉丝 → 同一个类，type=1；
- 吧 → `TBCPersonFavouriteBarsViewController initWithNibName:bundle:userId:userSex:showCommonTab:`；
- 用户卡（头像+昵称+ID）→ `TBCRebornPersonalHomeViewController initWithUserID:isHost:`（isHost=YES）。

统计项各自是独立 `UIControl`（比 label 上下各多 6pt，好点），加在用户卡之后，点统计项不会误触用户卡。

### 5. 自检日志

挂载后多打一条：`[my] 页面自检：子视图=… 昵称=… 关注=… 粉丝=… 吧=… 入口数=3`，
下次出问题一眼能判断是「页面没内容」还是「数据没取到」。

产物：`BaiduTBad_1.7.0_RootHide.deb`。

## 1.7.1 (2026-12-31) —— 主页/帖子放进分页容器、统计数字改从 profile 接口抓、消息钩子修好

### 1. 「我的主页」空白 + 「我的帖子」滑不动/点不开

根因：`TBCRebornPersonalHomeViewController` / `TBCRebornPersonalPostViewController` 这两个**不是整页**，
它们只是宿主个人页容器 `TBCRebornPersonalTabController`（237 个方法）里的**子页**。容器负责：
`canScrollContentView` / `subViewControllerDidScrollWithOffsetY:` / 上下拉刷新 / 点击回调 / 分段切换。
把子页单独 push，就会有「内容能渲染、但滚不动也点不开」这种半死状态。

本版改成打开容器本身：
`TBCRebornPersonalTabController` + `setUserID:` + `setIsHost:YES` + `setCurrentTabIndex:` +
`setNavigationVC:`（它自己的返回按钮要用），push 后 0.6s 再 `gotoTabPageWithIndex:` 校正一次分页。
- 用户卡（头像/昵称）→ 容器 tab=0（主页 feed）
- 我的帖子 → 容器 tab=2（帖子页）
容器缺失才退回单页实现。

### 2. 关注/粉丝/吧 一直是「-」

1.7.0 的 ivar 扫描日志给出了明确答案：`命中=无`。也就是 `TBCPersonalInfoManager.cachedProfile`
（`TBCUserProfileItem`）里当时**连 `user` 子对象都是空的**，字段名没问题，是对象没数据。

本版从**网络侧**取：`/c/u/user/profile` 的 JSON 响应在我们改写流程里本来就会经过，
新增 `BTBProfileCapture()` 递归扫这份 JSON 的数字字段（键名含 follow/concern、fans、forum 归类），
缓存到内存并 `postNotification:`（主线程）通知页面刷新。
页面侧：挂载后 0.8s / 2.0s 各重试一次读管理器，收到通知立刻刷新三个 label。
日志：
```
[prof] 抓到数字：{follow = 97; fans = 12; forum = 154} follow_num=97,fans_num=12,...
[my] 统计数据 关注=97 粉丝=12 吧=154（profile=…；接口={...}）
```

### 3. 消息页屏蔽两个都没生效

日志里 5 条 `[msg] swizzle 失败 viewDidAppear:`。原因是一个低级错误：
替换方法 `btbmsg_viewDidAppear:` 写在了 **UIView 的分类**里，而 `UIViewController` 不是 `UIView` 的子类，
`class_getInstanceMethod(cls, 替换选择子)` 自然找不到。
本版把分类挪到 `UIViewController` 上。

另外消息 cell 的文本控件不一定是 `UILabel`（宿主有自绘富文本），文本取值加了 KVC 兜底
（`valueForKey:@"text"`，同时兼容 `NSAttributedString`），并新增文本打样日志：
```
[msg] 消息页文本样本：贴吧活动君v1 | 回复 | 赞 | …
```
下次若还没屏蔽掉，看这一行就知道真实文案长什么样。

### 4. 统计项字体挤

三项间距 24pt → 30pt，每项最小宽度 26pt，控件比文字上下各多 6pt（好点、不重叠）。

产物：`BaiduTBad_1.7.1_RootHide.deb`。

## 1.7.2 (2026-12-31) —— 统计数字改由原生模型钩子提供、我的帖子按分段标题定位

### 1. 关注/粉丝/吧 还是「-」：这条路根本不是网络栈

1.7.1 的日志给出了两个硬事实：
```
[my] 统计数据 关注=? 粉丝=? 吧=?（profile=TBCUserProfileItem；命中=无；接口=无）
```
- `接口=无`：`/c/u/user/profile` 的响应**从来没有经过我们的 NSURLProtocol**（整份日志只有 `rule=8` 的 pb 页请求）。
  也就是说「我的」页的档案数据是 **Flutter 侧 Dart 的 HTTP 客户端**直接拉的，绕过了 NSURLSession ——
  1.7.1 里加的 `BTBProfileCapture()` 抓不到任何东西。
- `命中=无`：`TBCPersonalInfoManager.cachedProfile` 里连 `user` 子对象都是空的（磁盘缓存没有这份数据）。

本版换成**原生模型钩子**（不依赖我们自己去发请求）：
- swizzle `TBCPersonalInfoModel -setProfile:`、`TBCPersonalInfoManager -setPersonalInfoModel:`、`-setCachedProfile:`；
  一头数据落地就把该对象（含 `user` / `profile` / `*InfoItem` 子对象）的**数字型 ivar 全挖出来**，
  按名字含 forum/bar、fans、follow/concern 归类，缓存并 `postNotification:` 通知页面刷新。
- 我的页挂载时如果还没有数字，就**静默建一个 `TBCRebornPersonalTabController`、强制加载它的 view**，
  让宿主自己用原生网络栈拉一次个人信息（不显示、只取数），拿到后同一套钩子把数字送回来。
  日志：`[my] 已静默拉起个人信息请求（容器 TBCRebornPersonalTabController）`。
- 首次落地还会打一条对象结构诊断：`[my] profile 结构：TBCUserProfileItem.user=TBC…(对象),…`，
  万一字段名不在预期里，这一行能直接看出真名。

### 2. 我的帖子显示成主页

1.7.1 用固定 `tab=2` 拨页，实测 `[my] 分页已拨到 tab=2` 之后看到的还是主页 feed ——
说明这台机器上这个分段数组不是「主页/时间线/帖子」三页，索引 2 落在主页上。

本版改成**按分段标题定位**：读容器的 `segmentArray`，把每项标题打出来
```
[my] 分段：主页/帖子（想去的 tab=2）
```
然后在标题里找含「帖子」或「主贴」的那一项再 `gotoTabPageWithIndex:`；找不到才退回最后一项。

### 3. 消息页漏扫

1.7.1 的样本日志只有 `@我的 | 点赞 | 回复 | 粉丝` —— 那只是顶部分段标题，
各分类的实际列表在子 VC 的 UITableView 里，我们的扫描没继续往下走。本版：
- 扫描节点上限 600 → 1500，样本 14 → 24 条；
- 额外接管 `UITableView -layoutSubviews`（**只在祖先类名带 Message 时**才扫），这样滚动出来的新 cell 也会被处理。

产物：`BaiduTBad_1.7.2_RootHide.deb`。

## 1.7.3 (2026-12-31) —— 修 1.7.2 启动崩溃（SIGTRAP）

崩溃栈（用户回传）：
```
0 libobjc  objc_opt_respondsToSelector     ← SIGTRAP
1 Foundation _NSDescriptionWithStringProxyFunc
5 Foundation +[NSString stringWithFormat:]
6 BaiduTBad  BTBMyDumpIvars
7 BaiduTBad  BTBMyCaptureProfileObject
8 BaiduTBad  btb_pim_setProfile
```

根因：1.7.2 为了诊断，在 `TBCPersonalInfoModel -setProfile:` 钩子里把对象的所有 ivar 都拿出来，
对 `@` 型 ivar 还递归取值并用 `%@` 打印子对象类名。宿主的 `@` 型 ivar 里可能放的是 block、
C 结构或悬空指针，`objc_opt_respondsToSelector` 直接触发 SIGTRAP —— 启动前几秒就崩，页面根本没机会出现。

本版三处收紧：
1. **不再遍历对象指针**：`BTBMyScanNumbers()` 只读数字型 ivar，`@` 型一律跳过；
2. 子对象只走 **KVC 白名单**（`user` / `profile` / `userInfo` / `userInfoItem` / `taUserInfoItem` / `personalInfo`），
   KVC 自身有类型检查，失败可 `@try` 兜住；
3. 删掉 `BTBMyDumpIvars` 与所有 `%@` 形式的子对象打印，日志改成
   `[my] profile 取数：命中=… 看过=类名.字段…`（只打类名和字段名，不打对象）。

功能与 1.7.2 一致（关注/粉丝/吧走原生模型钩子 + 静默拉取；我的帖子按分段标题定位；消息页扫描扩到子列表）。

产物：`BaiduTBad_1.7.3_RootHide.deb`。

## 1.7.4 (2026-12-31) —— 「贴子」不是「帖子」、模型取数补字典形态、消息样本带 cell 类型

### 1. 我的帖子还是落到「动态」

日志：
```
[my] 分段：主页/贴子/动态（想去的 tab=2）
[my] 分页已拨到 tab=2
```
宿主的分段标题写的是 **「贴子」**（贴），我按「帖子 / 主贴」匹配，一个都没对上，
于是走了「找不到就用最后一项」的兜底 → 落到「动态」。
本版匹配改成含「贴」或「帖」即命中，「主页/贴子/动态」会正确选到第 2 项。

### 2. 关注/粉丝/吧：模型里「看了但没数字」

日志：
```
[my] profile 取数：命中=无 看过=TBCUserProfileItem,TBCUserProfileItem.user,TBCUserProfileItem.taUserInfoItem
```
`user` / `taUserInfoItem` 这两个子对象**都取到了**（KVC 白名单生效），但它们身上没有
名字含 follow/fans/forum 的数字 ivar —— 很可能是 `NSDictionary` / JSON 模型（没有 ivar），
或字段名完全不是这几个词。

本版补两件事：
1. 子对象若是 `NSDictionary` / `NSArray`，按 key 递归走一遍（和 JSON 抓取同一套归类规则，
   `concernedForumList` 这类先判 forum 再判 follow 的歧义也处理了）；
2. 还是没命中时，把对象上**所有数字型 ivar 的名字+值**打出来：
```
[my] 数字字段清单（TBCUserProfileItem）：prof.xxx=12,user.yyy=97,...
```
下一版照真名取，不再猜。

### 3. 消息页样本

`[msg] 消息页文本样本：@我的 | 点赞 | 回复 | 粉丝` 说明只扫到了顶部分段标题。
本版文本取值再兜 `attributedText / string / title / content / message` 与 `titleLabel`，
并在样本行后面带上 `cell类型：…`，用来判断这些列表到底用哪几个 cell（下一版按类名兜底）。

产物：`BaiduTBad_1.7.4_RootHide.deb`。

## 1.7.5 (2026-12-31) —— 进入主页后右滑返回失效

现象：点用户卡进入个人主页（`TBCRebornPersonalTabController`）后，屏幕左缘右滑退不回去。

根因：贴吧的导航条是自绘的 `TBCNavigationController`，这类页面通常会把
`interactivePopGestureRecognizer` 关掉，或把它的 `delegate` 换成只认自家页面的实现；
我们 push 进去的页面就继承了这个「不许右滑」的状态。

做法（`BTBMyEnableSwipeBack()`）：
1. push 之后把 `nav.interactivePopGestureRecognizer.enabled = YES`；
2. 把 `delegate` 换成自建的 `BTBPopGestureDelegate`，`gestureRecognizerShouldBegin:` 只在
   「栈深 ≥ 2、没有进行中的转场、顶页在窗口上」时返回 YES —— 比一律 YES 安全，不会在根页卡死；
3. 不参与与其他手势的并发（避免和页面里横向分页/视频手势打架）；
4. 0.7s 后再确认一次（`btb_reenableSwipe:`）：宿主常在 `viewDidAppear:` 里把 delegate 抢回去，
   这一步发现被换就重新接管，并打日志：
```
[my] 右滑返回：原 enabled=0 delegate=TBCNavigationController 栈深=2
[my] 右滑返回：delegate 被宿主换回（TBCNavigationController），已重新接管
```

产物：`BaiduTBad_1.7.5_RootHide.deb`。

## 1.7.6 (2026-12-31) —— 右滑返回锁死 / 关注·粉丝·吧 数字 / 我的帖子二级页

### 1) 右滑退出后整条导航栈被锁死（返回键也点不动）
1.7.5 的日志给出了现场：
```
[my] 右滑返回：原 enabled=0 delegate=_UINavigationInteractiveTransition 栈深=2
```
宿主的做法很简单：push 时把 `interactivePopGestureRecognizer.enabled` 关成 0，**delegate 仍是我指
系统自己的 `_UINavigationInteractiveTransition`**。1.7.5 却把这个 delegate 换成了自建对象 ——
系统交互式返回的过渡状态离不开它原本那个 delegate，一次手势中途没滑成，过渡就收不了尾，
`transitionCoordinator` 一直挂着，于是整条栈被锁死：右滑没反应、左上角返回键也失效。

1.7.6 改成：**只把 enabled 从 0 打开，delegate 一个字节都不动**；0.7s 后只补一次 enabled（不碰 delegate）。
```
[my] 右滑返回：enabled 0→1（delegate 保持 _UINavigationInteractiveTransition 栈深=2）
```

### 2) 关注 / 粉丝 / 吧 一直显示「-」
从 `TiebaAnalysis/dump/TBClient_objc.json` 的 `TBCUserItem` 方法表拿到真名：
`uConcernNum`（关注）、`uFansNum`（粉丝）、`uLikeForumNum`（关注的吧）。
这三个字段是**字符串型**，而 1.7.3 为避开 SIGTRAP 定的策略是「只读数字型 ivar、对象 ivar 一律跳过」，
所以它们整批被跳过了 —— 这就是日志里「数字字段清单」只列出 `_isMemberSelected/_clickLock/_hotLevel` 的原因。

1.7.6：
- 新增 `BTBMyCountByRealName()`，在 profile 及其 `user` / `taUserInfoItem` 子对象上按真名直取；
- `BTBMyScanNumbers` 放开「名字命中 fans/follow/concern/forum/bar 且不是 array/list/nick/name」的对象 ivar，
  只接受 `CFString` / `CFNumber`（仍不做 `%@` 打印，SIGTRAP 那条红线不动）；
- 统计重试补一次 3.5s，等静默拉起的个人信息到位。

### 3) 我的帖子二级页内容不对
之前「我的帖子」被接到个人页分页容器的「贴子」页（那是主页里的贴子 tab，不是我的帖子）。
现在直接打开宿主自己的 `TBCMyPostAndReplyViewController`（`主贴/回贴` 分段 + 右上删除，即截图那一页），
并 `setUserID:` + `setUserName:`（昵称取自 `SAPIMainManager.currentLoginModel`）；类缺失时才回退容器。

产物：`BaiduTBad_1.7.6_RootHide.deb`。

## 1.7.7 (2026-12-31) —— 右滑彻底不锁死 / 关注页文字重叠 / 进吧页刷新卡顿

### 1) 右滑一次没滑成，整条栈又锁死
1.7.5（换 delegate）和 1.7.6（只开 enabled、保留系统 delegate）都锁死，两轮真机已证明：
**贴吧这套自绘导航条 + Flutter 容器的组合，系统那套交互式返回只要「起了又没完成」就收不了尾**
（`transitionCoordinator` 挂着 → 右滑没反应、左上角返回键一起废）。既然不能让 UIKit 中途取消，
就不用它：

- `nav.interactivePopGestureRecognizer.enabled = NO` —— 关掉系统那套，杜绝半截交互式过渡；
- 在 `nav.view` 上装自建 `UIScreenEdgePanGestureRecognizer`（左缘）：
  `shouldBegin` 只在栈深 ≥ 2 且无进行中转场时为真；`ended` 时判定
  「横向位移 ≥ 60pt 或速度 ≥ 450」才 `popViewControllerAnimated:`（**非交互式**）。
  没滑够就什么都不做 —— 这是关键：失败的手势不再留下任何状态；
- 全局钩 `UIViewController -viewDidAppear:`，宿主的帖子页/个人主页也会被装上这套手势。

日志：`[my] 右滑：已关掉系统 interactivePop，改自建「滑完才 pop」手势`，成功时
`[my] 右滑 → 非交互 pop（dx=… vx=… 栈深=…）`，没滑够时 `[my] 右滑未达阈值，忽略`。

### 2) 「我关注的人 / 我的粉丝」按钮文字重叠
宿主在 cell 刷新时会再 add 一个同文案标签，两个「已关注」叠在一起。
新增 `BTBMyDedupeLabels()`：在同一页面内找**完全同文本且相互重叠**的标签，只留先出现的那个；
按钮内部的 `titleLabel` 天生与按钮重叠，明确跳过（否则按钮字会被清空）。
打开关注/粉丝页后 0.6s、1.5s 各跑一次，日志 `[my] 去重：隐藏 N 个重复文案标签`。

### 3) 进吧页下拉刷新卡顿
两处「每次布局都全量干活」的热路径被干掉：
- `BTBMsg` 的 `UITableView -layoutSubviews` 钩子原来每次都往上走 8 层父视图、拼 8 个类名字符串做
  `rangeOfString:@"Message"`。改成 O(1)：用一个「消息页是否在前台」的开关（在
  `UIViewController -viewDidAppear:` 里更新），非消息页的表格一次都不扫；
- `BTBPersonal` 那批按类名匹配（Personal/Profile/Mine/Lego）的 **`layoutSubviews` 全类 swizzle 整段移除** ——
  它是最重的一层，而「我的」页已经换成自建原生页，这些视图整形钩子只剩开销、没有产出。保留 viewDidAppear / viewDidLayoutSubviews。

产物：`BaiduTBad_1.7.7_RootHide.deb`。

## 1.7.8 (2026-12-31) —— 右滑：抢在页面自身横向手势之前 / 去抖 / 死锁自愈；关注按钮双层字

### 1) 右滑仍会「锁死」
1.7.7 的日志证明自建手势本身是生效的（`[my] 右滑 → 非交互 pop（dx=104 vx=1130 栈深=2）` 多次成功），
所以剩下的锁死不是「pop 起不来」，而是**从屏幕左缘横向拖时先被页面自己的横向翻页/滚动吃掉**：
个人主页的分页容器（`TBCRebornPersonalTabController` 的 pageCollectionView）把这次拖动接过去，
拖到一半松手 → 分页停在半截、宿主状态机不复位，之后右滑和返回键一起失灵。

1.7.8 三件事：
1. **绑定手势优先级**：给导航栈里所有 `UIScrollView` 的 `panGestureRecognizer` 都挂
   `requireGestureRecognizerToFail:` 我们的左缘手势 —— 左缘拖动先归我们，页面翻页不许抢；
   新出现的滚动视图（切页、cell 复用、下拉刷新头）通过 `UIScrollView -didMoveToWindow` 钩子补绑。
2. **去抖**：同一 nav 0.9s 内只允许一次 pop（连续两次 pop 叠在一起会把底栏/转场搞乱）。
3. **死锁自愈**：`shouldBegin` 发现 `transitionCoordinator` 还挂着 → 0.8s 后仍在就
   `setViewControllers:@[根页] animated:NO` 硬复位（不动画，不会再产生半截转场），日志
   `[my] 右滑：转场死锁 → 硬复位导航栈`。

新增诊断日志：`[my] 右滑：手势开始` / `[my] 右滑：被转场挡住…` / `[my] 右滑未达阈值，忽略`。

### 2) 「已关注」文字重叠
截图放大后看清了：是**两层字**——一层灰、一层蓝，位置差半个字，大小也不同。
1.7.7 的去重只比较「同一段文字 + 位置重叠」，但跳过了按钮内部的 `titleLabel`，所以没命中。
1.7.8 改成把按钮也纳入候选，并按**蓝色分量**择优：同组里 `blue - red` 更高的留下（蓝色是按钮自己的字），
另一层 `hidden=YES; alpha=0`。日志 `[my] 去重：隐藏 N 个重复文案标签`。

产物：`BaiduTBad_1.7.8_RootHide.deb`。

## 1.7.9 (2026-12-31) —— 右滑改走宿主自己的返回逻辑；去重不再隐藏按钮自己的字

### 1) 右滑「锁死」：改成调用宿主自己的返回
1.7.8 日志里手势和 pop 都是成功的（`[my] 右滑 → 非交互 pop（dx=91 vx=34 栈深=2）` 连续三次），
但同一份日志里紧接着出现 **新进程启动**（`22:26:43 BaiduTBad 1.7.8 载入 pid=16832`，之前是 16820），
说明进程是**死掉重启**，不是单纯界面卡住 —— 也就是 pop 之后宿主那边崩了。

自绘导航条的页面有自己的返回收尾：`TBCRebornPersonalTabController` 有
`navigationViewDidClickBackButton:`，`TBCPersonFavouriteBarsViewController` 有 `onBack`。
直接 `popViewControllerAnimated:` 会绕过它们的清理逻辑，把容器留在半初始化状态。

1.7.9：
- 右滑时**优先调用宿主自己的返回方法**（`navigationViewDidClickBackButton:` / `onBack`），
  日志 `[my] 右滑 → 走宿主返回（类名，dx=.. vx=.. 栈深=..）`；
- 0.5s 后确认栈深有没有真的减一，没减且没有进行中的转场 → 才兜底 `popViewControllerAnimated:`
  （日志 `[my] 右滑：宿主返回没生效，兜底 pop`）；
- 去抖与死锁自愈保留。

### 2) 关注/粉丝页按钮变成空框（1.7.8 的回归）
1.7.8 的去重把「按钮自己的字」也当重复项隐藏了（`去重：隐藏 6 个` → 按钮只剩边框）。
1.7.9 立规矩：`UIButton` 本身、以及按钮内部的 `titleLabel` **永不隐藏**；
- 一条重复里有一方是控件的字 → 隐藏另一方的普通标签；
- 双方都是普通标签 → 留蓝色分量高的那层；
- 双方都是控件的字 → 不动。

产物：`BaiduTBad_1.7.9_RootHide.deb`。

## 1.8.6

**1.8.5 真机结论：让位给宿主手势是错的**

日志出现 `宿主自带全屏返回手势 UIPanGestureRecognizer（enabled=1）→ 我们的手势让位`，
随后再没有任何手势日志；第二、三次会话里那条宿主手势变成 `enabled=0`（宿主自己因为「这页不支持滑动返回」关掉了它），
于是两边都不管 —— 右滑彻底没反应。你的描述更关键：**「只要一次没有果断右滑退出，欲情故纵就锁死」**，
这正是宿主的**交互式转场**特征：滑一半松手被取消，导航栈留在中间态（`isPopping` / `isPopAnimating` 卡住），
之后 `popViewControllerAnimated:` 全部返回 nil（1.8.4 日志已实测 `pop 返回 nil，栈深=2`），页面能上下滑但退不出去。

**改法（从根上避开这个中间态）**

1. **关掉宿主那条交互式返回手势**（`host.enabled = NO` + 调它的 `disablePopGesture`，且不再调
   `configPopGesture`/`resumePopGesture`，否则又会被打开），由我们的边缘手势接管，只做**非交互 pop**：
   松手即整页滑走，不存在“取消一半”的中间态。
2. **新增 `BTBMyUnstickNavState`**：把 `isPopping` / `isPopAnimating` 清回 NO、`customInteractiveTransition` 置 nil，
   再调 `resumePopGesture` / `updateSlideBackState`。触发点三个：页面出现时、pop 前、以及一个 **1.5s 心跳看门狗**。
3. **pop 三级兜底**：`popViewControllerAnimated:` → 清标志后重试两参数版 `popViewControllerAnimated:isPopping:` →
   仍不动则走宿主自己的 `popToRootViewControllerAnimated:`（不再用会把画面留成僵尸的 `setViewControllers:`）。
4. 新增 `[my] 右滑解卡（…）` 日志，能直接看到是不是被取消的交互式转场卡住。


## 1.8.5

**1.8.4 日志的结论**

```
[nav] 手势开始：TBCNavigationController 栈=[TBCTabBarController,TBCRebornPersonalTabController] 在窗口=1 栈顶在窗口=1
[my] 右滑：pop 返回 nil，栈深=2
[my] 右滑：pop 无效，强制回根页（2 → 1）   ← setViewControllers 生效，但容器没做自己的收尾
```

栈是对的、页面也在窗口里，可是 **`popViewControllerAnimated:` 直接返回 `nil`** —— 这是宿主自己重写过的
`TBCNavigationController`：它有 `popViewControllerAnimated:isPopping:`、`isPopping`、`isPopAnimating`、
`customInteractiveTransition`，并且**本来就自带一套全屏返回手势**：
`fullscreenPopGestureRecognizer` / `handlePopGesture:` / `checkIfTopControllerSupportSlideBack` / `configPopGesture` / `resumePopGesture`。
换句话说：**贴吧原本就有右滑返回，是我们自建的边缘手势抢了触摸、又因为宿主拒绝 pop 而“卡住”**。
强制 `setViewControllers` 回根只是把栈改了，容器没走自己的销毁流程，画面留成僵尸 —— 就是这一版最后那次「锁死」。

**改法（1.8.5 交回宿主）**

- 新增 `BTBHandOverToHostGesture(nav)`：只要这摞栈 responds to `fullscreenPopGestureRecognizer`，
  就 **把我们自己的两个手势 `enabled=NO`**，把宿主手势 `enabled=YES` 并调 `configPopGesture` / `resumePopGesture`，
  然后直接 return —— 不再自建 pop、不再调 `popViewControllerAnimated:`、不再强制回根。
- 只有宿主没有这套实现的栈，才启用我们自建的手势（原逻辑保留作兜底）。
- 日志新增：`[my] 右滑：宿主自带全屏返回手势 … → 我们的手势让位，交回宿主`，
  以及 pop 前的 `isPushing / isPopping / isPopAnimating / transition` 状态。


## 1.8.4

**1.8.3 真机日志的结论**

手势终于起来了（`shouldBegin 通过（UIScreenEdgePanGestureRecognizer 栈深=2）` + `手势开始`），但两次都走到：

```
23:26:41.024 右滑 → 走 navigationViewDidClickBackButton:（TBCRebornPersonalTabController）
23:26:41.528 右滑：宿主返回没生效，兜底 pop（栈深=2）
23:26:42.008 shouldBegin 通过（栈深=2）      ← 1.4s 后又开始，栈深还是 2
```

即：宿主返回方法没效果、我们自己 `popViewControllerAnimated:` **也没效果**，栈深永远停在 2 —— 页面不动，
用户感受到的就是「右滑锁死」。栈深度没变，说明我们动的那摞栈**很可能不是屏幕上这一摞**（贴吧同时存在多个并行导航栈，
`BTBTopMostVC()` 摸到的是别处的一摞，pop 它等于白按）。

**改法**

1. **从手势自己的视图定位导航栈**：手势装在某个 `UILayoutContainerView` 上，它的 `nextResponder` 就是这个
   `UINavigationController`。用 `navOfGesture:` 取代 `currentNav`（`shouldBegin` / `Began` / `Ended` 全走它，
   找不到才回退旧路径）。
2. **分级兜底 + 全量取证**：`[nav] 手势开始：UINavigationController 栈=[根,顶] 在窗口=1 栈顶在窗口=1 呈现中=- 父=-`；
   pop 后打印返回对象与栈深；0.35s 后栈还没降，就 `setViewControllers:@[根页] animated:NO` 强制回根（视觉上就是退回上一屏）。
3. 仍保留 `navigationViewDidClickBackButton:`（宿主自绘导航条页的收尾），但不再依赖它。


## 1.8.3

**1.8.2 真机日志的结论（这次是定位到具体一行代码）**

关注页按钮已解决（`[tree]` 里 `UIButton「关注」[hidden] alpha=0`，只剩「已关注」）。剩下右滑：日志里
`[my] 右滑：收到左缘触摸` 出现了 **10 次**（x=8/9/32/35/37/40/42），但 **`[my] 右滑：手势开始` 一次都没有**，
也没有任何 `shouldBegin` 分支日志 —— 说明手势被 `gestureRecognizerShouldBegin:` 里一条**静默 `return NO`** 挡掉了：

1.8.2 为了不抢纵向滚动，在 shouldBegin 里用 `translationInView` 做阈值（`|dx|≥8`）。
但**屏幕边缘手势被问到 shouldBegin 时 translation 往往还是 0**，于是每一次都在这里返回 NO 且不留日志，
表现就是「右滑完全没反应、像锁死」。进程没崩（日志持续到 23:11:38），与你描述一致。

**改法**

1. **删掉 shouldBegin 里的 translation 阈值**，只在「兜底 pan」上按起手点判位置；方向判定挪到
   `Began`（`|dy| > |dx|*1.6` 记为竖向会话）与 `Ended`（竖向会话直接返回，不 pop）。
2. 新增**兜底手势**：`UIPanGestureRecognizer`，`shouldReceiveTouch` 记起手 x，只有起手 `x ≤ 28pt`
   才在 `shouldBegin` 放行。边缘手势万一被系统拦下，兜底 pan 仍能完成右滑。
3. `shouldBegin` 的每个分支、`Began`、`pop` 调用前后都留日志（`shouldBegin 通过（类名 栈深=N）`）。


## 1.8.2

**1.8.1 真机日志给出的直接证据**（这版全部按证据改，不再猜）

1. **按钮重叠的真身找到了。** `[tree]` dump 显示每个 cell 里是
   `TBCFollowContainer 57x28` 里**同时叠了两个按钮**：`UIButton「已关注」57x28@0,0` 与 `UIButton「关注」57x28@0,0`。
   「我的粉丝」页宿主正确地把「已关注」`hidden=1` 只留「关注」；而**「我关注的人」页两个都 `hidden=0`**，
   于是字叠在一起、边框是上层那个的蓝色 —— 这正是你说的「两个状态的按钮重叠」和「边框颜色不正常」。
   而且手指点到的是上层「关注」，**取消关注变成又关注一次，行自然不消失**（第 2 个问题的真因）。
   → 1.8.2 接管 `TBCFollowContainer -layoutSubviews`：在「我关注的人」页每次布局后
   `hidden+alpha` 掉「关注」按钮、恢复并 `bringSubviewToFront` 掉「已关注」按钮（只动显隐，不碰 frame）。
   粉丝页不打标（`objc_setAssociatedObject` 标记只打在关注页），交回宿主自己管。
2. **右滑「锁死」的嫌疑犯：`requireGestureRecognizerToFail` 的全窗手术。**
   1.7.8 起为了让左缘拖拽不被页面横向 pan 吃掉，对整窗最多 1500 个 `UIScrollView.panGestureRecognizer`
   做了 `requireGestureRecognizerToFail:`，而且每进一页就更一次图 —— UIKit 的手势依赖图会互相等待，
   表现就是手指彻底收不到触摸（1.8.1 日志里 22:55:54 之后一条手势日志都没有，随后进程重启 pid 17047→17061）。
   → 1.8.2 **整段删除**，屏幕边缘手势本来就对边缘触摸有优先级；`shouldBegin` 再加横向量判据
   （`|dx|≥8` 且 `|dx|>|dy|`），纵向滚动完全不抢。
3. 右滑路径不再伪造成 `sender` 去点宿主返回按钮（`BTBInvokeBackButton` 保留但不走，NSInvocation 传假 sender 有崩溃嫌疑），
   只走 `navigationViewDidClickBackButton:` / `onBack`，都没有就 `popViewControllerAnimated:`，并给 pop 包了 @try 留痕。
4. 新增 `[crash] 未捕获异常 …` 处理器，下一次真要崩，日志里直接有异常名 + 18 帧调用栈。


## 1.8.1

**用户回传问题**：①关注/粉丝二级页还是搞反；②关注页「已关注」按钮两层字、边框颜色不对；③右滑还锁死。

**根因与改法**

1. **关注/粉丝 type 不再猜常量。** 1.7.x 用 `关注=0/粉丝=1`、1.8.0 用 `关注=1/粉丝=0`，两次都被判「反了」，说明纸上推的常量不可信。
   1.8.1 改为**运行时校准**：第一次进这两个页面之前，在后台用 `type=0` 造一个 `TBCPersonAttentionViewController`，
   `loadViewIfNeeded` + 强制 layout，读它页面里的标题文字（含「我的粉丝」→ 粉丝页；含「我关注的人」→ 关注页），
   由此反推「哪个 type 是粉丝」，结果存 static 缓存，之后所有跳转都用这个映射。日志 `[my] 关注/粉丝校准：…`。
2. **去重改为「同一 cell 内同文案」归组。** 1.8.0 的「同父容器 / 30% 重叠」两条判据实测仍未命中（日志里没有任何 `[my] 去重` 行），
   说明灰字与蓝字**不同父容器**。1.8.1 把归组范围放大到最近的 `*Cell*` 祖先，命中后按「控件字优先保留、非控件字隐藏」处理，
   双方都是控件字则按蓝色分量择优。同版新增**现场取证**：
   - `[my] 去重候选：…` 一次列出前 12 个 label/button 的 类名/文案/坐标/尺寸/hidden/alpha；
   - `[my] 页面判定=…` + 打开关注/粉丝页 1.2s 后的整棵视图树 `[tree] …`（≤90 节点）。
3. **右滑手势从 window 搬走。** 1.8.0 把 `UIScreenEdgePanGestureRecognizer` 装到 `UIWindow` 上，真机一条手势日志都没有 ——
   **窗口上有系统手势闸门（`_UISystemGestureGateGestureRecognizer`），挂在 window 上的屏幕边缘手势收不到触摸**。
   1.8.1 改为：存在导航栈时把手势搬到 `nav.view`（1.7.8 实测这条路径能收到触摸），没有栈时挂 `window.rootViewController.view`，
   每次 `viewDidAppear` 复查并自动重挂被摘掉的手势。同版加探针 `[my] 右滑：收到左缘触摸 x=…` 与
   `shouldBegin` 每个分支的日志（没栈 / 栈深不足 / 被转场挡住），下次直接看出断在哪一步。


## 1.8.0 (2026-12-31) —— 关注/粉丝页对调修正；右滑手势改挂 window + 直接点返回按钮

### 1) 关注 / 粉丝 二级页搞反了
1.7.9 日志实证：点「粉丝」时传的是 `type=1`，开出来那一页标题是**「我关注的人」**
（`22:26:48 点击 粉丝 → TBCPersonAttentionViewController(type=1)` + 同期截图）。
所以 `TBCPersonAttentionViewController initWithUserID:userSex:type:` 的语义是 **1=关注、0=粉丝**，
1.8.0 已对调：关注 → 1，粉丝 → 0。

### 2) 右滑「锁死」（1.7.9 里连手势都没起来）
1.7.9 的日志里 **一条 `[my] 右滑：手势开始` 都没有** —— 说明手势根本没收到触摸。
原因是它装在 `nav.view` 上：宿主重建/替换导航容器视图时，手势跟着旧视图一起被带走了。
1.8.0 改成**只在 window 上装一次**（`[window addGestureRecognizer:]`），导航栈每次现算
（`BTBTopMostVC().navigationController`），视图怎么重建都不影响。

退出顺序也改成最贴近“用户点返回”的：
1. 直接触发左上角返回按钮的 action（`navigationItem.leftBarButtonItem.target/action`，用 NSInvocation 传 item）；
2. 没有按钮就调宿主自己的返回方法（`navigationViewDidClickBackButton:` / `onBack`）；
3. 最后才 `popViewControllerAnimated:`；
4. 0.5s 后校验栈深，没减再兜底 pop。

日志：`[my] 右滑：左缘手势已装到 window（…）`、`[my] 右滑 → 触发宿主返回按钮 X - y`、
`[my] 右滑 → 走宿主返回…`、`[my] 右滑：宿主返回没生效，兜底 pop`。

### 3) 「已关注」两层字还在（去重阈值卡住了）
两层字只错半个字，重叠宽度往往不到较小者宽度的 60%，1.7.7/1.7.9 的判重阈值把真重复全过滤掉了。
1.8.0 判重改成两条路，命中任一即算：
- ① **同一个父容器**里的同文案（宿主最爱往按钮容器里再 add 一个标签）；
- ② 位置重叠 ≥ 较小者宽度的 **30%**（原 60%）。
隐藏规则不变：控件自己的字（UIButton 本身 / 其 titleLabel）永不隐藏，优先隐藏普通标签，
双方都是普通标签时留蓝色分量高的。

产物：`BaiduTBad_1.8.0_RootHide.deb`。

## 1.8.7
- 用户反馈 1.8.6「解卡太慢」：锁死后第一反应是立刻再滑一次，而 1.5s 心跳 + 0.9s 去抖正好把这次重试吃掉（1.8.3/1.8.4 日志里可见 `0.9s 内重复触发，忽略`）。
- 去抖 0.9s → **0.25s**；看门狗 1.5s → **0.3s**。
- 解卡时机前移到「用户一动手」：`gestureRecognizerShouldBegin` 与 `Began` 里先清残留（尝试右滑 / 手势开始），不必等心跳。
- 解卡后再次强制 `fullscreenPopGestureRecognizer.enabled = NO`，避免 `resumePopGesture`/`configPopGesture` 把宿主交互式手势放回来又造出取消中间态。
- 解卡日志限流 2s（1.8.6 日志里 isPopping 常态为 1，每 1.5s 刷一条无意义）。

## 1.8.8
- 用户反馈 1.8.7「右滑返回一点动画都没有」：1.8.7 走的是 `navigationViewDidClickBackButton:` / `popViewControllerAnimated:NO` 的**非交互 pop**，画面瞬间切换。日志证据：`右滑 → 走宿主返回（栈深=1 …）` 后无任何转场。
- 改为**自建跟手动画**（仍不碰 UIKit 交互式转场，所以不会再有取消中间态）：
  - `Began`：把栈内下一层页面的 view `loadViewIfNeeded` 后 `insertSubview:atIndex:0` 垫在导航容器最底层，当前页置顶；
  - `Changed`：当前页 `transform = translation(dx)` 跟手，下层按 0.28W 缓慢归位（原生观感）；
  - `Ended`：`dx > 0.33W` 或 `vx > 500(且 dx>30)` 判为通过 → `UIView` 0.24s easeOut 把当前页滑到 W、下层归零，动画结束后再 `popViewControllerAnimated:NO`（跳变被动画遮住）；否则 0.2s 回弹。
  - 成功后仍先走宿主的 `navigationViewDidClickBackButton:` / `onBack`（页面自己收尾），并保留 `verifyBack:` 兜底。
  - 0.25s 去抖、`BTBMyUnstickNavState`（尝试右滑/手势开始/pop 前）全部保留。

## 1.8.9
- 用户反馈 1.8.8「动画不跟手」：拖动过程中页面不跟手指走，只在松手后才动。1.8.8 真机日志证据：整段只有 `手势开始` 与 `松手 dx=… 判=…`，`translation` 从 Began 的 4 一路涨到松手的 190——手势本身在持续上报，说明 `Changed` 走了但**写上去的 transform 被宿主布局每帧抹掉**，用户看到的就是"不跟手、松手才动"。
- 修法：加 `CADisplayLink`（mainRunLoop / NSRunLoopCommonModes）每帧核对 `gAniTop.view.transform.tx` 与目标 `gAniDX`，偏差 >0.4pt 就重贴（连同下层 -0.28W 的偏移），从根本上压住宿主的 layout 覆盖；手势开始即起，松手/回弹/完成即停。
- `Changed` 增加限流跟踪日志：`右滑跟踪 dx=… 贴上=… 顶层父=…`，可直接判断"贴上了却被抹"还是"根本没贴"。
- 修正 `%s` 传中文导致的日志乱码（改用 `%@`）。

## 1.9.0
- 用户反馈 1.8.9「还是不跟手」。1.8.9 日志显示 transform 确实贴住了（`右滑跟踪 dx=72 贴上=72`），但 `顶层父=UIViewControllerWrapperView` —— 位移写在了 VC 自己的 view 上，而它被 `UIViewControllerWrapperView` 裁剪（该 wrapper 的 bounds 就等于页面尺寸），于是数值变了、画面一点没动。
- 改为位移「页面 view 在导航容器内的**直接子视图祖先**」（即 `UINavigationTransitionView` 那一层，天然不裁剪、只包含当前页），并由 ticker 每帧校验重贴；若页面直接被 nav 容器持有则跳过跟手并记日志。
- 新增一次性取证日志：`右滑：跟手层=<类>(<尺寸>) 页面层=<类>(<尺寸>) 父=<类>`，可直接确认位移层选对没有。

## 1.9.1
- 跟手已达标（1.9.0 日志 `右滑跟踪 dx=304 贴上=304 跟手层=UINavigationTransitionView`）。用户反馈两个新问题：
  1. **返回后出现两次返回页面**：我们的 0.24s 滑出动画结束后又调了宿主 `onBack` / `navigationViewDidClickBackButton:`，宿主自己再播一次 pop 转场 → 第二段动画可见。修法：调用宿主返回时 `[UIView setAnimationsEnabled:NO]` 包起来（返回瞬间完成，不再二次转场），结束后恢复。
  2. **下层页向左回弹掉帧**：动画对象是下层**真实页面**，它首次进入渲染管线，中途上屏会掉帧。修法：准备阶段对下层页 `snapshotViewAfterScreenUpdates:YES` 取快照，插在下层 page 之上、转场层之下（`insertSubview:atIndex:idx+1`），手势期间只移动**快照**；动画结束移除快照并把真实页面放回原 frame。
- 防二次 pop：pop 前比对调用前后 `viewControllers.count`，宿主已动栈就绝不再 pop（否则一次滑动退两层）。

## 1.9.2
- 用户反馈 1.9.1「当前页返回后还有一次返回动画，中间停一下再快速往右消失」。
- 根因：`BTBMySwipeCommit` 的 completion 里**先把 transform 复位成 identity**，页面瞬间弹回屏幕中央 → 紧接着宿主的返回（即便关了 UIView 动画）仍可能有一次转场/CALayer 隐式动画把它推走，于是看到"回来一次又飞走"，而且中间有停顿。
- 修法：
  1. completion 里**不复位位移**，页面保持在屏外；`gAniSnap` 移除、真实下层页归位照旧；
  2. 调用宿主返回时同时关 `[UIView setAnimationsEnabled:NO]` 与 `CATransaction disableActions`（setAnimationDuration:0），彻底掐掉二次转场；
  3. 判定 pop 改为 `dispatch_after 0.12s` 再比对栈深，避免宿主异步 pop 时"宿主退一层 + 我们再退一层"；
  4. 复位位移统一放到判定之后无条件执行（此时页面已被换掉或需要放回），并注意 `UINavigationTransitionView` 会被下一页面复用，绝不能让位移残留。

## 1.9.3
- 用户反馈 1.9.2 仍有「重复一次左往右退出动画」，并且「左半屏很快、到屏中间就慢下来」。
- 日志定位（1.9.2，`00:19:36.459 动画结束，走宿主返回` → `00:19:36.587 已完成返回`，间隔 128ms）：**宿主的返回本身是带动画的 pop**，我们关了 `UIView` 动画与当时的 `CATransaction` 也拦不住它在之后自己开一个事务播 0.25s 转场 → 第二段动画。
- 修法：
  1. 主路径改为**自己 `popViewControllerAnimated:NO`**（在滑出动画结束后、页面已在屏外时执行），宿主 `navigationViewDidClickBackButton:` / `onBack` 降级为兜底：只有当栈深没变（宿主/POP 被拦）时才调，且 `setAnimationsEnabled:NO` + `CATransaction disableActions/0` 一起关。
  2. 滑出动画时长改为**按手指速度算**：`dur = (W - dx) / max(|vx|,700…900)`，夹在 0.10~0.30s，并加 `UIViewAnimationOptionBeginFromCurrentState`；此前固定 0.24s + easeOut，从半程 202pt 一路缓到 375pt，观感就是"左半屏快、中间突然慢"。

## 1.9.4
- 用户反馈三点：①主页返回已正常（跟手/速度/无二次动画达标）；②关注、粉丝二级页"动画与手势距离不同步，比滑动更快更宽"；③其它二级页面没有右滑返回，要求全 App 覆盖。
- ②根因：这两页的 `vc.view` 是 `UIView 375x712@(19,100)`（不满屏，贴在 wrapper 里），而位移目标被选成了 `UINavigationTransitionView`。宿主自绘导航条等外层容器不跟着动，页面内部又有自己的几何，视觉上就成了"内容滑得比手指快、比手指宽"。
  修法：位移目标统一改成**整个 `nav.view`**（含自绘导航条，整页 1:1 跟手）；下层页改为插到 `nav.view.superview` 里、位于 `nav.view` 之下，并只用它的快照参与动画；手势 translation/velocity 改在 `window` 坐标系取（因为被位移的就是 gesture 的 view 本身）。
- ③根因：`BTBInstallEdgeBack` 里 `if (BTBHandOverToHostGesture(nav)) return;` 会早退，导致我们的手势永远只挂在启动时那个 nav 上，别的 nav（模态、独立容器、push 出来的新栈）完全没挂。
  修法：去掉早退，一律先"关宿主交互式手势"再把手势同步到当前 `nav.view`；新增 `UINavigationController -pushViewController:animated:` 与 `TBCNavigationController` 同名方法钩子，每次 push 后补挂 + 解卡；`viewDidAppear` 钩子补充模态/父容器为 nav 的情况。

## 2.0.1（2026-01-02）

**适配 + 全模块盘点 + 修消息页空白**

- **环境适配**：`Depends` 改为 `ellekit | mobilesubstrate, firmware (>= 15.0)`；确认 `llvm-nm -u` 无任何 substrate 符号（纯 ObjC runtime swizzle），ElleKit 1.2-3 注入器直接可用；包内路径维持 `var/jb/...` 以匹配 Dopamine RootHide 的 jbroot 重定向；`control` 描述重写为当前真实功能（原文还写着"去掉视频 Tab""日志写 /var/mobile/Library/Logs"，均已过期）。
- **修消息页空白**：去掉「通知权限」引导后留下的空白，根因是只做了视图 `hidden`、没断数据。改为在 `TBCChatMessageListViewController` 上：`isShowPushNotice` 恒 NO、`setIsShowPushNotice:`/`showPushNoticeAfterServen`/`showPushNoticeCellAfterClose`/`resetIsShowPushNotice` 空实现、`setPushNoticeCell:` 恒存 nil（宿主不再创建/延迟插入）；再用 `cellForRowAtIndexPath:` 认领该 cell、`heightForRowAtIndexPath:` 返回 0 + `beginUpdates/endUpdates` 收行（兜底，不在 layoutSubviews 写 frame）。同套钩子也挂到 `TBCChatContactsViewController`。
- **源码盘点**：新增 `docs/源码盘点-2.0.1.md`，逐模块列职责/钩子/状态；源码 5,255 行。
- 编译：`-Wall -Wextra -Wunused-function` 0 warning；deb 114,424 字节。
- 已知限制（写进盘点文档）：`程序化广告屏蔽` 行打开的是 H5（`closeDspActionControlURL`），12.0.3 无对应 VC 与本地字段，行内无法翻开关，实际拦截由网络层规则保证。

## 2.0.0（2026-01-01）正式版

**代码清点 / 冗余清除 / 日志关闭 / 质量规范**（功能与 1.9.8 一致，无行为变更）

- 删除 `BTBPersonal.m`（524 行）与 `BTBPPClass.m`（321 行）：这是 1.3.x 时代「接管宿主 Flutter 我的页」的旧方案，1.4.0 起已被自建原生页整页顶替，真机日志里 `[pp]` 命中 0 次，`[personal]` 只剩空转的 items 整形。源码移入 `archive/legacy-src/` 备查，构建与 `constructor` 里的安装调用一并去掉。
- 删除右滑返回的「自建跟手动画」整组死代码：`gAni*` 11 个全局状态、`BTBMySwipeTicker`、`BTBMySwipePrepare/Apply/Commit/Rollback/Reset/StartTicker/StopTicker`、`BTBInvokeBackButton`、空函数 `BTBBindEdgePan`、`UIScrollView -didMoveToWindow` 钩子。1.9.6 起右滑已交还宿主系统手势，这些代码不再有调用点。
- 删除无调用的工具函数与变量：`BTBCallVoid4`、`BTBMyNumString`、`BTBMyCountText`、`BTBTabRedistribute`、`BTBTabPassAllowed`、`kBTBTabPassKey`、`gBTBTabVisualLogged`、`kBTBEdgeBackKey/kBTBEdgePanKey`、`kBTBTabBadgeGapKey`。
- 配置变量归位：`BTBSlimPersonal`/`BTBHideVideoTab` 的定义从已删除文件搬回 `BTBRewrite.m`（同一份 plist 开关，语义不变）。
- **日志默认全关**：新增 `BTBLogAll`（plist `LogAll`，默认 NO）。`BTBLogAlways`/`BTBLogEvent`/`BTBLog` 全部受它约束，正式版不再往 `tmp/BaiduTBad.log` 追加内容；只保留每次启动的**一行** `BTBLogBoot`（版本/pid/开关状态），便于确认 dylib 是否载入。排障时把 `LogAll` 置 YES 即可恢复全量日志。
- 编译告警清零：`-Wall -Wextra` 下 0 warning（`-Wunused-function` 重新打开）。刻意的两处（`keyWindow/windows` 废弃、`performSelector` leak）用文件级 `#pragma clang diagnostic` 注明原因，不再是散落告警。
- 源码规模：6,298 → 5,158 行；deb 124,412 → 112,448 字节。
- `BTBMsg.m` 修掉一处类型不匹配（把 UIViewController 当 UIView 传给 sweep 函数，改为 `self.view`）。

## 1.9.8（2026-01-01）

**「超级会员去广告」改为真开关：能开、能关、状态持久化**
1.9.7 把它钉成了常量 YES，用户拨开关会被我们自己弹回 ON（日志 `[ad] 用户拨动开关` 之前全是 `(点击)：开关=ON` 4 次，回弹 4 次）。1.9.8 改成状态机：

- 新增持久化状态 `BTBCloseADOn`（写 App 自己的 `NSUserDefaults`，默认 **开**），跨启动保持。
- `TBCPersonalInfoManager -isCurrentUserCloseAD` 返回这个状态（不再是常量 YES）；`-isCloseADOpened` 仍返回 YES，只表示"这个开关可用"，不表示"已开"。
- `-configIsCurrentUserCloseAD:` 只接受 YES（宿主那一路会打会员接口、非会员就弹「立即开通」，全部不调原实现）；**关闭只由用户拨开关决定**。
- `TBCCloseADSettingCell -setObject:` / `-switchBtnPressed:`：开关按真实状态渲染，用户拨到哪就存哪，不弹窗、不弹回。
- `TBCAdSettingViewController -didSelectObject:atIndexPath:`：点这一行＝翻转开关。
- 真正联动：`BTBCloseADRuleAllowed()` 在 `canInitWithRequest:` 处做闸门 —— 关掉这个开关后，广告类规则（frs/page、getFeedAd、adBid、pb/page、personalized、threadlist、generalTab、frsBottom、sidebar/home 及几条整接口拦截）**整条放行**，不再改写也不再拦；打开则全部生效。做到"关了就真有广告、开了就干净"。

## 1.9.7（2026-01-01）

**新功能：接管「设置 → 广告设置」两个开关**
真机日志确认该页是原生 UITableView：`TBCCloseADSettingAutoCell / TBCCloseADSettingCell / TBCCloseDSPADSettingCell`，
文案「超级会员去广告」「程序化广告屏蔽」，状态源 `TBCPersonalInfoManager -isCurrentUserCloseAD/-isCloseADOpened/-configIsCurrentUserCloseAD:`。

- 状态源钉死 YES：宿主自己的去广告链路（帖子页/楼层广告位）随之全部生效，不再只靠我们逐个接口删字段。
- `TBCCloseADSettingCell/ AutoCell -setObject:` 后强制开关 ON、`closeModel.closeAdIsOpen=YES`、`closeAdVipClose=NO`（这一位是"需要开通会员"）。
- 干掉「立即开通 / 开通超级会员」字样（`vipLabel` + 文本扫描），`switchBtnPressed:` 与 `closeModelFail` 改为纯开关、不弹开通窗。
- `TBCAdSettingViewController -didSelectObject:atIndexPath:` 拦截「超级会员去广告」行：不再跳会员中心，整行点击＝开开关。
- `TBCCloseDSPADSettingCell -setObject:` 后同法强制 ON（字段名未知，用候选白名单试探 + 日志记录实际对象类，下一版按日志收紧）。

## 1.9.6（2026-01-01）

**根因（决定性一步）**：1.9.5 日志证明「我的」这条栈的形状和我们原来的假设完全相反——
`[nav] 手势开始：TBCNavigationController 栈=[TBCTabBarController, TBCPersonAttentionViewController]`
`跟手层=UILayoutContainerView(375x812) 下层=TBCTabBarController 快照=是`
也就是说**栈底就是 `TBCTabBarController`，所谓"下层页"其实是 `nav.view` 自己的后代**。
自绘方案（把下层页垫到 `nav.view` 外面、再位移 `nav.view`）在这种栈上必然出错：
下层是祖先容器 → 垫进去就是黑底；位移过程中 nav 的触摸层被搬走 → 松手后触摸漏给列表项 → 「弹进帖子/选项再逐级返回」；跨级覆盖也只能覆盖到我们挂过手势的那一个 nav → 进吧/吧内帖子没有返回。

**改法**：不再自绘。宿主 `TBCNavigationController` 本来就有一整套系统级全屏返回
（`fullscreenPopGestureRecognizer` + `handlePopGesture:` + `resumePopGesture`/`updateSlideBackState`），
下层页面、视差、触摸吞噬、多级返回全部由 UIKit 保证正确。1.8.6 起我们把它关掉换成自己那条，等于把关掉的东西重新实现一遍还实现错了。

- `BTBHandOverToHostGesture`：改为**恢复** 宿主手势 `enabled=YES`，调用 `resumePopGesture`/`updateSlideBackState`；宿主可用时我们那条边缘手势让位（`enabled=NO`），两边不再抢触摸。
- 新增宿主手势状态观察 `hostPopChanged:`：`Cancelled/Failed` 时**同一时刻**解卡（并 0.12s 复查、清 `isPopping`/`isPopAnimating`）——这是宿主手势唯一的坑，也是当年「滑一半锁死」的真身。
- `handleEdgePan:` 只做判定，通过后走 **`popViewControllerAnimated:YES`**（系统转场），下层内容天然正确；返回 nil 就清标志再 `pop(NO)`。彻底删除自绘位移的调用（代码保留但不再进入）。
- 我们的手势补 `cancelsTouchesInView = YES`：起手位置落在帖子/选项上时不再把点击漏给列表。
- 心跳里加兜底：栈深 ≥2 而宿主又把返回手势关了，就重新 `enabled=YES` —— 覆盖「进吧→关注的吧→吧内帖子」这类三级以上页面。

**覆盖**：宿主手势本来就装在每一个 `TBCNavigationController` 上，恢复它之后全 App 所有层级的二级/三级页都有右滑返回，不再依赖我们逐个 nav 挂。

## 1.9.5（回滚 push 钩子，修首页白屏）
- 1.9.4 出包后首页白屏。真机日志里窗口出现**两层 `UITransitionView`**，其中一层只有空的 `UIDropShadowView`（没有 `UILayoutContainerView`），说明多出一个内容为空的模态/转场容器把首页盖住了；同时日志显示 `UINavigationController -pushViewController:animated:` 与 `TBCNavigationController -pushViewController:animated:` 两个钩子都装成功。
- 根因：两次 `BTBSwizzleImp` 都作用在同一条选择子上。第二次（子类 `TBCNavigationController`）取到的"原方法"其实是第一次交换后的**我们自己的 IMP**，交换完成后 `btb_edge_pushViewController:animated:` 指向自己 → push 递归/导航栈被搞坏，多出空容器。
- 处置：**移除**两处 push 钩子与对应空实现（二级页覆盖改由 `viewDidAppear` 钩子完成，它本来就会为每个出现的页面补挂）；同时加两道白屏兜底：`viewDidAppear` 与 0.3s 心跳里，若不在手势期却发现 `nav.view.transform.tx != 0` 就强制复位。
