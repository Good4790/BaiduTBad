# 百度贴吧 12.0.3 逆向分析（BaiduTBad 插件配套）

对用户上传的 `百度贴吧.ipa` 做解包 + ObjC 结构 dump + 接口/协议/页面分析，产物用于支撑 `BaiduTBad`
（贴吧去广告 RootHide 插件）的规则维护与后续迭代。

- App：`百度贴吧` / bundle id `com.baidu.tieba` / 主二进制 `TBClient`
- 版本：`12.0.3`（build `12.0.3.1`），`MinimumOSVersion 9.0`，`DTSDKName iphoneos13.5`
- 主二进制 120 MB，`LC_ENCRYPTION_INFO_64 cryptid 0`（已解密，无需砸壳），thin arm64

## 关键结论（先看这 7 条）

1. **类规模**：13,201 个 ObjC 类 / 169,913 个选择子；其中 786 个控制器、1,825 个 `*View`、792 个 `*Model`、623 个 `*Cell`。
2. **命名即架构**：`TBC*` = 贴吧业务核心（`TBCFrsDataItem` 433 个方法就是信息流单条数据），`BBA*` = 基础 UI 框架，
   `ALA*` = 直播（AlaLive），`GDT*` = 广点通广告，`BU*`/`KS*` = 穿山甲/快手广告 SDK，`BIM*`/`RIM*` = 百度 IM。
3. **信息流仍有 protobuf**：主二进制内嵌 `.tbclient.*` 命名空间的 **741 个 PB 消息名**，含 `FrsPage.Adkiller`
   （`show_ad / hint_url / ad_left_num / ad_list`）、`FrsPage.BusinessPromot`、`FrsPage.AlaLiveInsert` 等，
   与 lpx（Loon 插件）里那份 `tieba-proto.js` schema 对得上 → `BaiduTBad` 的线格式改写方案在 12.0.3 依然成立。
4. **但接口有增减**：`/c/f/frs/page`、`/c/f/frs/threadlist`、`/c/f/pb/page`、`/c/f/frs/generalTabList`、
   `/c/s/sync`、`/c/u/user/profile`、`/c/f/forum/hotforum` 仍在；而 `getFeedAd`、`adBid`、`getForumAlbum`、
   `getInterestClassList`、`forumGuide`（已移到 Flutter 侧）**在主二进制里已消失**，广告改走
   `/c/f/frs/getadlist`、`/c/s/splashSchedule`、`/c/c/encourage/member/closeAd` 与 `frs/threadlist` 内的 `ad_list`。
5. **有 Flutter**：`Frameworks/App.framework`（15 MB AOT）挂着 `forum_detail`、`bar_entry`、`bar_broadcast`、
   `personal_center`、`new_category` 等 11 个 Dart package，自身也带 38 个 `/c/` 接口。
   **Flutter 的网络走 Dart 自己的 socket，不经过 `NSURLProtocol`**，所以这部分广告（吧详情/吧入口内部的）当前插件管不到。
6. **中文文案在 `__TEXT,__ustring`**（UTF-16LE），`strings` 抓不到；本轮已抽出 7,439 条唯一中文串，
   其中含「关闭广告」「点击屏蔽后，将减少类似广告推荐」「广告设置」「免广告」等广告相关文案，说明 App 自带
   广告关闭/个性化广告开关（`TBCAdSettingViewController` + `gotoCloseDSPVC`）。
7. **首页自带 ADV 播放器**：`TBCHomePageViewController` 上有 20 多个 `adv*` 方法（`advRequestADV`、`advShowADV`、
   `isAdValid:`、`backInsertADVController*`），即"首页视频流里插广告视频"这条链路是宿主自己实现的。

## 产物清单

| 文件 | 内容 | 规模 |
| --- | --- | --- |
| `dump/TBClient_objc.json.gz` | 全量类 + 方法清单（`{"classes":{名:{methods,swiftName}}, "selectors":[…]}`），仓库内压缩存放 | 9.6 MB（gz 2.2 MB）/ 13,201 类 |
| `dump/classes.tsv` | 同上，TSV 便于 grep（类名、方法数、是否 Swift） | 358 KB |
| `dump/viewcontrollers.txt` | 786 个控制器按前缀分组 + 全量清单 | 25 KB |
| `dump/tbc_viewcontrollers.txt` | 346 个 `TBC*` 控制器（业务页面主干） | — |
| `dump/endpoints.txt` | 468 条接口路径（`/c/*` 323 条、`/mo/q/*` 51 条、站点 URL 等） | 13 KB |
| `dump/proto_schema.txt` | 从 `__cstring` 描述符表重建的 `.tbclient` PB 消息 → 字段名（2,752 条有字段） | 299 KB |
| `dump/strings_cn.txt` | `__TEXT,__ustring` 抽出的中文串及出现次数 | 203 KB |
| `dump/source_paths.txt` | 二进制里残留的 495 条原始 `.m/.mm/.h/.swift` 源码路径 | 49 KB |
| `dump/source_modules.txt` | 上面的路径按模块聚合 | — |
| `dump/ad_classes.txt` | 688 个广告相关类（`Ad*/GDT*/Crius/Lego/Promotion/BUAd/KSAd`） | 16 KB |

文档：

- `docs/01_应用架构与源码结构.md` — 包结构、Frameworks、内嵌 SDK、Flutter 模块、源码目录还原
- `docs/02_页面地图.md` — 各个页面：控制器、数据来源、广告位
- `docs/03_网络与接口清单.md` — 网络栈、接口分组、重点接口逐个说明
- `docs/04_protobuf协议.md` — `.tbclient` schema 与插件字段号的关系
- `docs/05_广告面与插件对照.md` — 8 类广告面 × `BaiduTBad` 现有规则覆盖情况 × 12.0.3 差异
- `docs/06_类名词术语表.md` — 前缀体系 + 关键类速查

## 复现步骤

```bash
# 1) 解包
cd TiebaAnalysis && mkdir -p ipa && unzip -q -o "<百度贴吧.ipa>" -d ipa

# 2) ObjC 类/方法 dump（离线解析 Mach-O，不需越狱、不需 class-dump）
python3 tools/dump_macho_objc.py ipa/Payload/TBClient.app/TBClient -o dump/TBClient_objc.json

# 3) 结构化分析（类清单 / 控制器分组 / 接口 / 源码路径 / 广告类）
strings -a ipa/Payload/TBClient.app/TBClient > /tmp/tb_strings.txt
python3 tools/analyze.py

# 4) 中文文案（UTF-16LE __ustring 段，strings 抓不到）
python3 tools/extract_ustring.py ipa/Payload/TBClient.app/TBClient dump/strings_cn.txt

# 5) 重建 protobuf schema
python3 tools/extract_proto_schema.py dump/proto_schema.txt
```

工具都在 `tools/`，纯 Python 3，无第三方依赖。
