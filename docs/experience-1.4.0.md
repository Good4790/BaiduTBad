# 经验：宿主页面是 Flutter 渲染时，越狱插件怎么改它的界面

## 适用场景
越狱插件要改某个 App 的某个页面（去入口、改布局），但这个页面实际由 Flutter 绘制。

## 判据（先证伪再动手）
窗口树里出现 `FlutterView`（Flutter.framework 的 ObjC 类），
同时你挂的那批宿主类（如 `TBCPersonalCreateCenterView`）在视图树里一个都不出现 → 该页是 Dart 画的。
此时 `bindData:` / `setupSubviews` / 改 frame 全部无效，日志里一条命中都不会有。

中文文案在 `__TEXT,__ustring` 里存在**不能**当作「这页是原生」的证据：
文案是 Dart 侧通过通道取的，字符串表里有、但视图不是这些类画的。

## 可行方案
1. 找一个真实的 ObjC 边界面去挂：`FlutterView` 本身就是 ObjC 类，`-didMoveToWindow` 可 swizzle。
2. 在它的父视图上挂自建原生页，`frame = FlutterView.frame` + `autoresizingMask`，把 `FlutterView.alpha = 0`。
3. 数据从原生模型取（贴吧：`SAPIMainManager.currentLoginModel` 的 `displayname/uname/uid/os_headImgURLString/portrait`），
   不要试图读 Dart 侧状态。
4. 图标用 SF Symbols（线性镂空、自动深色模式、矢量），别自绘位图。
5. 操作入口用宿主原生 VC：先 `NSClassFromString` + `initWith...`，失败再兜底候选、再兜底 modal。

## 踩过的坑
- **swizzle 继承方法**：`class_getInstanceMethod` 拿到的是父类的 Method，直接 exchange 会改掉父类（UIView）
  的行为。必须先 `class_addMethod(cls, orig, 父类 IMP, types)` 把它变成「本类方法」，再在本类内 exchange。
- **只按「有 FlutterView」就盖**：App 里可能有多个 Flutter 页。必须加判定（哪个 tab、是否在目标 VC 的视图树里）。
- **objc_msgSend 强转**：某些 Theos 工具链直接报 `too few arguments`，用 `NSInvocation` 更省事且类型安全。
- **别在 layout 钩子里改 frame**：把尺寸同步交给 `autoresizingMask`，原生页自己算自己的布局。
- **120fps**：不透明纯色背景 + 静态控件 + 一次图片下载即可；避免 `UIVisualEffectView`、避免 `.shouldRasterize`。

## 补充（1.4.1 崩溃复盘）
`method_exchangeImplementations` 之后，在替换实现里调「原实现」必须调**替换选择子**，
不能调 `_cmd` —— 交换后 `_cmd` 指向的就是替换实现自己，会自我递归（1.4.0 启动即崩，栈里 100+ 帧同函数）。
