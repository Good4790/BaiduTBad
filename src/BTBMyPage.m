/*
 * BTBMyPage.m —— 用自建原生页顶替「我的」页
 *
 * 背景（1.3.1 已由日志确认）：
 *   贴吧 12.0.3 的「我的」页整页由 Flutter(Dart) 绘制（视图树里是 FlutterView 375x729），
 *   没有任何 TBCPersonalCreateCenterView / TBCDynamicPersonalFunctionsView 参与运行时渲染。
 *   因此所有 ObjC 钩子（bindData: / setupSubviews / 胶囊隐藏）对它是死的。
 *
 * 本文件的做法：不碰 Flutter，直接盖一层原生页上去。
 *   - 钩 FlutterView -didMoveToWindow，只有当它所在的 tab 是最后一个（「我的」）才动手；
 *   - 在 FlutterView 的父视图上挂一个不透明原生页（frame 跟随父视图，autoresizing 自动跟尺寸，
 *     不需要 layoutSubviews 钩子 —— 1.2.x 的递归崩溃就是因为往 layout 里写 frame）；
 *   - FlutterView 本身 alpha 置 0，视觉上被替换，Dart 侧也不再需要出帧；
 *   - 原生页内容：顶部用户卡（头像 + 昵称，数据取自 SAPIMainManager.currentLoginModel）
 *     + 一行三个入口（我的帖子 / 我的收藏 / 浏览历史），位置就是原创作中心胶囊的位置。
 *
 * 120Hz：整页是静态 UILabel / UIImageView / UIControl，无 UIVisualEffectView、无滚动视图、
 *       无阴影光栅化、无定时器，只有一次头像下载（后台线程同步取，回主线程赋值）。
 */

#import "BTBCommon.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <string.h>
#include <stdlib.h>

#ifndef BTB_VERSION_STR
#define BTB_VERSION_STR "0"
#endif

#pragma mark - 通用小工具（不用 block：arm64e 下自建 block 交系统会 SIGBUS）

static id BTBCall0(id obj, NSString *selName) {
    if (!obj) return nil;
    SEL s = NSSelectorFromString(selName);
    if (![obj respondsToSelector:s]) return nil;
    NSMethodSignature *sig = [obj methodSignatureForSelector:s];
    if (!sig) return nil;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = obj;
    inv.selector = s;
    [inv invoke];
    if (strcmp(sig.methodReturnType, "@") != 0) return nil;
    void *ret = NULL;
    [inv getReturnValue:&ret];
    return (__bridge id)ret;
}

static id BTBCallIN2(id obj, NSString *selName, id a1, BOOL a2) {
    if (!obj) return nil;
    SEL s = NSSelectorFromString(selName);
    if (![obj respondsToSelector:s]) return nil;
    NSMethodSignature *sig = [obj methodSignatureForSelector:s];
    if (!sig || sig.numberOfArguments < 4) return nil;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = obj;
    inv.selector = s;
    [inv setArgument:&a1 atIndex:2];
    [inv setArgument:&a2 atIndex:3];
    [inv invoke];
    void *ret = NULL;
    [inv getReturnValue:&ret];
    return (__bridge id)ret;
}

static id BTBCallIN3(id obj, NSString *selName, NSInteger a1, id a2, id a3) {
    if (!obj) return nil;
    SEL s = NSSelectorFromString(selName);
    if (![obj respondsToSelector:s]) return nil;
    NSMethodSignature *sig = [obj methodSignatureForSelector:s];
    if (!sig || sig.numberOfArguments < 5) return nil;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = obj;
    inv.selector = s;
    [inv setArgument:&a1 atIndex:2];
    [inv setArgument:&a2 atIndex:3];
    [inv setArgument:&a3 atIndex:4];
    [inv invoke];
    void *ret = NULL;
    [inv getReturnValue:&ret];
    return (__bridge id)ret;
}

static void BTBCallVoid1(id obj, NSString *selName, id a1) {
    if (!obj) return;
    SEL s = NSSelectorFromString(selName);
    if (![obj respondsToSelector:s]) return;
    NSMethodSignature *sig = [obj methodSignatureForSelector:s];
    if (!sig || sig.numberOfArguments < 3) return;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = obj;
    inv.selector = s;
    [inv setArgument:&a1 atIndex:2];
    [inv invoke];
}

/* 安全 swizzle：
   FlutterView 的 didMoveToWindow 是继承自 UIView 的，class_getInstanceMethod 会拿到 UIView 的那个；
   直接 exchange 就等于把 UIView 的实现换掉（全 App 所有视图的 didMoveToWindow 全变），必崩。
   所以先用 class_addMethod 把原实现复制成本类自己的方法，再在「本类」范围内换。 */
static BOOL BTBSwizzleImp(Class cls, SEL orig, SEL repl, IMP newImp) {
    Method inherited = class_getInstanceMethod(cls, orig);
    if (!inherited) {
        BTBLogAlways(@"[my] swizzle 失败 %@（类 %@ 上没有原方法）",
                     NSStringFromSelector(orig), NSStringFromClass(cls));
        return NO;
    }
    if (!class_addMethod(cls, orig, method_getImplementation(inherited), method_getTypeEncoding(inherited))) {
        /* 返回 NO 说明本类已经有自己的实现，直接用 */
    }
    Method m1 = class_getInstanceMethod(cls, orig);
    class_addMethod(cls, repl, method_getImplementation(m1), method_getTypeEncoding(m1));
    Method m2 = class_getInstanceMethod(cls, repl);
    if (!m2) return NO;
    method_setImplementation(m2, newImp);
    method_exchangeImplementations(m1, m2);
    return YES;
}

#pragma mark - 入口定义

typedef NS_ENUM(NSInteger, BTBMyEntryKind) {
    BTBMyEntryPost = 0,
    BTBMyEntryFavorite,
    BTBMyEntryHistory,
};

/* 前置声明（C 里定义顺序有要求） */
static UIImage *BTBMySymbol(NSString *name, CGFloat pt);
static NSDictionary *BTBMyResolveUser(void);
static void BTBMyOpenEntry(BTBMyEntryKind kind, NSString *uid, NSString *avatarURL);

#pragma mark - 单个入口（图标在上、文字在下）

@interface BTBMyEntryView : UIControl
@property (nonatomic, assign) BTBMyEntryKind kind;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@end

@implementation BTBMyEntryView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.userInteractionEnabled = NO;
        [self addSubview:_iconView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.userInteractionEnabled = NO;
        [self addSubview:_titleLabel];
    }
    return self;
}

/* 纯静态布局：只有加减和居中，不触发任何宿主 layout */
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize s = self.bounds.size;
    CGFloat icon = 26.0, gap = 8.0, textH = 16.0;
    CGFloat total = icon + gap + textH;
    CGFloat top = floor((s.height - total) / 2.0);
    self.iconView.frame = CGRectMake(floor((s.width - icon) / 2.0), top, icon, icon);
    self.titleLabel.frame = CGRectMake(0, top + icon + gap, s.width, textH);
}

- (void)touchHighlight:(BOOL)on {
    self.alpha = on ? 0.45 : 1.0;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self touchHighlight:YES];
    [super touchesBegan:touches withEvent:event];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self touchHighlight:NO];
    [super touchesEnded:touches withEvent:event];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self touchHighlight:NO];
    [super touchesCancelled:touches withEvent:event];
}

@end

#pragma mark - 原生「我的」页

@interface BTBMyPageView : UIView
@property (nonatomic, strong) UIImageView *avatarView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *subLabel;
@property (nonatomic, strong) UIView *rowBox;
@property (nonatomic, strong) NSArray<BTBMyEntryView *> *entries;
@property (nonatomic, copy) NSString *uid;
@property (nonatomic, copy) NSString *avatarURL;
@end

@implementation BTBMyPageView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor systemBackgroundColor];
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.opaque = YES;

        _avatarView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _avatarView.backgroundColor = [UIColor tertiarySystemFillColor];
        _avatarView.layer.cornerRadius = 29.0;
        _avatarView.layer.masksToBounds = YES;
        _avatarView.contentMode = UIViewContentModeScaleAspectFill;
        [self addSubview:_avatarView];

        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightSemibold];
        _nameLabel.textColor = [UIColor labelColor];
        [self addSubview:_nameLabel];

        _subLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
        _subLabel.textColor = [UIColor secondaryLabelColor];
        [self addSubview:_subLabel];

        _rowBox = [[UIView alloc] initWithFrame:CGRectZero];
        _rowBox.backgroundColor = [UIColor secondarySystemBackgroundColor];
        _rowBox.layer.cornerRadius = 16.0;
        [self addSubview:_rowBox];

        NSMutableArray *arr = [NSMutableArray array];
        NSArray *titles = @[ @"我的帖子", @"我的收藏", @"浏览历史" ];
        NSArray *symbols = @[ @"doc.text", @"star", @"clock.arrow.circlepath" ];
        for (NSUInteger i = 0; i < 3; i++) {
            BTBMyEntryView *e = [[BTBMyEntryView alloc] initWithFrame:CGRectZero];
            e.kind = (BTBMyEntryKind)i;
            e.titleLabel.text = [titles objectAtIndex:i];
            e.iconView.image = BTBMySymbol([symbols objectAtIndex:i], 22.0);
            e.iconView.tintColor = [UIColor labelColor];
            [e addTarget:self action:@selector(entryTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_rowBox addSubview:e];
            [arr addObject:e];
        }
        _entries = arr;
    }
    return self;
}

/* SF Symbols：线性镂空、自带深色模式适配、矢量渲染，三个图标同一笔画风格 */
static UIImage *BTBMySymbol(NSString *name, CGFloat pt) {
    Class imgCls = [UIImage class];
    if (![imgCls respondsToSelector:NSSelectorFromString(@"systemImageNamed:")]) return nil;
    UIImage *base = ((id (*)(id, SEL, id))objc_msgSend)(imgCls, NSSelectorFromString(@"systemImageNamed:"), name);
    if (!base) return nil;
    if ([imgCls respondsToSelector:NSSelectorFromString(@"configurationWithPointSize:weight:")]) {
        id cfgCls = objc_getClass("UIImageSymbolConfiguration");
        SEL s = NSSelectorFromString(@"configurationWithPointSize:weight:");
        if (cfgCls && [(id)cfgCls respondsToSelector:s]) {
            id cfg = ((id (*)(id, SEL, CGFloat, NSInteger))objc_msgSend)((id)cfgCls, s, pt, 4 /* regular */);
            if (cfg && [base respondsToSelector:NSSelectorFromString(@"imageWithConfiguration:")]) {
                return ((id (*)(id, SEL, id))objc_msgSend)(base, NSSelectorFromString(@"imageWithConfiguration:"), cfg);
            }
        }
    }
    return base;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat top = self.safeAreaInsets.top;
    if (top <= 0) top = 20.0;

    CGFloat pad = 16.0;
    CGFloat avatar = 58.0;
    CGFloat cardY = top + 12.0;

    self.avatarView.frame = CGRectMake(pad, cardY, avatar, avatar);

    CGFloat textX = pad + avatar + 14.0;
    CGFloat textW = w - textX - pad;
    self.nameLabel.frame = CGRectMake(textX, cardY + 6.0, textW, 26.0);
    self.subLabel.frame = CGRectMake(textX, cardY + 34.0, textW, 18.0);

    /* 三入口行：位置即原创作中心胶囊的位置（用户卡正下方），一行三个等分 */
    CGFloat rowY = cardY + avatar + 16.0;
    CGFloat rowH = 66.0;
    self.rowBox.frame = CGRectMake(pad, rowY, w - pad * 2.0, rowH);

    CGFloat cw = floor((w - pad * 2.0) / 3.0);
    for (NSUInteger i = 0; i < self.entries.count; i++) {
        BTBMyEntryView *e = [self.entries objectAtIndex:i];
        e.frame = CGRectMake(cw * i, 0, cw, rowH);
    }
}

- (void)entryTapped:(BTBMyEntryView *)sender {
    BTBMyOpenEntry(sender.kind, self.uid, self.avatarURL);
}

- (void)fillWithName:(NSString *)name sub:(NSString *)sub uid:(NSString *)uid url:(NSString *)url {
    self.nameLabel.text = name.length ? name : @"贴吧用户";
    self.subLabel.text = sub;
    self.uid = uid;
    self.avatarURL = url;
    [self setNeedsLayout];
    if (url.length) [self performSelectorInBackground:@selector(loadAvatarInBackground:) withObject:url];
}

- (void)loadAvatarInBackground:(NSString *)urlStr {
    @autoreleasepool {
        NSURL *u = [NSURL URLWithString:urlStr];
        NSData *d = u ? [NSData dataWithContentsOfURL:u] : nil;
        UIImage *img = d.length ? [UIImage imageWithData:d] : nil;
        if (!img) {
            BTBLogAlways(@"[my] 头像下载失败 %@", urlStr);
            return;
        }
        BTBLogAlways(@"[my] 头像已下载 %lu 字节", (unsigned long)d.length);
        [self performSelectorOnMainThread:@selector(applyAvatar:) withObject:img waitUntilDone:NO];
    }
}

- (void)applyAvatar:(UIImage *)img {
    self.avatarView.image = img;
}

@end

#pragma mark - 入口点击

static UIViewController *BTBTopMostVC(void) {
    UIWindow *key = nil;
    NSArray *wins = [UIApplication sharedApplication].windows;
    for (UIWindow *w in wins) {
        if (w.isKeyWindow) { key = w; break; }
    }
    if (!key) key = wins.firstObject;
    UIViewController *vc = key.rootViewController;

    /* 顺着 tab -> nav -> presented 一路钻到最上层 */
    BOOL moved = YES;
    int guard = 0;
    while (moved && guard++ < 12) {
        moved = NO;
        if ([vc isKindOfClass:[UITabBarController class]]) {
            UIViewController *sel = ((UITabBarController *)vc).selectedViewController;
            if (sel && sel != vc) { vc = sel; moved = YES; continue; }
        }
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UIViewController *top = ((UINavigationController *)vc).topViewController;
            if (top && top != vc) { vc = top; moved = YES; continue; }
        }
        if (vc.presentedViewController) { vc = vc.presentedViewController; moved = YES; }
    }
    return vc;
}

static void BTBMyPush(UIViewController *vc) {
    UIViewController *top = BTBTopMostVC();
    UINavigationController *nav = top.navigationController;
    if (!nav && [top isKindOfClass:[UINavigationController class]]) nav = (UINavigationController *)top;
    if (nav) {
        [nav pushViewController:vc animated:YES];
    } else {
        vc.modalPresentationStyle = UIModalPresentationFullScreen;
        [top presentViewController:vc animated:YES completion:nil];
    }
}

static void BTBMyOpenEntry(BTBMyEntryKind kind, NSString *uid, NSString *avatarURL) {
    NSString *used = nil;
    @try {
        if (kind == BTBMyEntryPost) {
            Class c = NSClassFromString(@"TBCRebornPersonalPostViewController");
            if (c) {
                id vc = BTBCallIN2([c alloc], @"initWithUserID:isHost:", (uid.length ? uid : @""), NO);
                if (vc) { used = @"TBCRebornPersonalPostViewController init:isHost:"; BTBMyPush(vc); }
            }
            if (!used) {
                Class c2 = NSClassFromString(@"TBCMyPostViewController");
                if (c2) {
                    id vc = BTBCall0([c2 alloc], @"init");
                    if (vc) {
                        if (uid.length) BTBCallVoid1(vc, @"setUserID:", uid);
                        used = @"TBCMyPostViewController init";
                        BTBMyPush(vc);
                    }
                }
            }
        } else if (kind == BTBMyEntryFavorite) {
            NSArray *cands = @[ @"TBCFavoriteForumViewController", @"TBCPersonFavouriteBarsViewController" ];
            for (NSString *n in cands) {
                Class c = NSClassFromString(n);
                if (!c) continue;
                id vc = BTBCall0([c alloc], @"init");
                if (!vc) continue;
                used = n;
                BTBMyPush(vc);
                break;
            }
        } else {
            Class c = NSClassFromString(@"TBCUserHistoryViewController");
            if (c) {
                id vc = BTBCallIN3([c alloc], @"initWithSourceType:forumName:dateFilter:", 0, @"", nil);
                if (vc) { used = @"TBCUserHistoryViewController"; BTBMyPush(vc); }
            }
        }
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] 入口 %ld 打开异常：%@", (long)kind, e.reason);
        return;
    }
    if (used) BTBLogAlways(@"[my] 入口 %ld 点击 → %@", (long)kind, used);
    else BTBLogAlways(@"[my] 入口 %ld 点击：候选 VC 都不可用（类缺失或 init 失 败）", (long)kind);
}

#pragma mark - 挂载

static const void *kBTBMyOverlayKey = &kBTBMyOverlayKey;
static BOOL gBTBMyAttachLogged = NO;

static UITabBarController *BTBFindTabController(void) {
    NSArray *wins = [UIApplication sharedApplication].windows;
    for (UIWindow *w in wins) {
        UIViewController *vc = w.rootViewController;
        if ([vc isKindOfClass:[UITabBarController class]]) return (UITabBarController *)vc;
        /* 常见一层包：nav -> tab 或自定义容器 */
        for (UIViewController *child in vc.childViewControllers) {
            if ([child isKindOfClass:[UITabBarController class]]) return (UITabBarController *)child;
        }
    }
    return nil;
}

/* 「我的」= 底栏最后一项。Flutter 在别的 tab 上也用，必须区分，否则会把别的 Flutter 页也盖掉。 */
static BOOL BTBMyIsMyTabForView(UIView *v) {
    UITabBarController *tab = BTBFindTabController();
    if (!tab || tab.viewControllers.count < 2) return NO;
    if (tab.selectedIndex != (NSInteger)tab.viewControllers.count - 1) return NO;

    /* 判据一：视图在最后一项 VC 的视图树里 */
    UIView *lastView = [[tab.viewControllers lastObject] view];
    if (lastView) {
        UIView *p = v;
        while (p) { if (p == lastView) return YES; p = p.superview; }
    }
    /* 判据二：VC 链能爬到同一个 tab 控制器 */
    UIResponder *r = v;
    while (r) {
        if ([r isKindOfClass:[UIViewController class]]) {
            if (((UIViewController *)r).tabBarController == tab) return YES;
        }
        r = r.nextResponder;
    }
    return NO;
}

static void BTBMyAttach(UIView *flutter) {
    UIView *host = flutter.superview;
    if (!host) return;
    if (!BTBMyIsMyTabForView(flutter)) return;

    BTBMyPageView *page = objc_getAssociatedObject(flutter, kBTBMyOverlayKey);
    if (!page) {
        page = [[BTBMyPageView alloc] initWithFrame:flutter.frame];
        [host addSubview:page];
        objc_setAssociatedObject(flutter, kBTBMyOverlayKey, page, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        /* FlutterView 整层隐掉：视觉上被原生页替换，Dart 侧也不再出帧 */
        flutter.alpha = 0.0;

        NSDictionary *user = BTBMyResolveUser();
        [page fillWithName:user[@"name"] sub:user[@"sub"] uid:user[@"uid"] url:user[@"url"]];
        BTBLogAlways(@"[my] 「我的」页已替换为原生页（FlutterView %.0fx%.0f 已隐）v=%s",
                     flutter.frame.size.width, flutter.frame.size.height, BTB_VERSION_STR);
    } else {
        [host bringSubviewToFront:page];
        if (!CGSizeEqualToSize(page.frame.size, host.bounds.size)) page.frame = host.bounds;
    }
    if (!gBTBMyAttachLogged) {
        gBTBMyAttachLogged = YES;
        BTBLogAlways(@"[my] 原生页布局：用户卡 58pt + 三入口行 66pt（原胶囊位置）");
    }
}

#pragma mark - 用户卡数据

static NSString *BTBMyAvatarURL(NSString *portrait, NSString *osHead) {
    if ([osHead isKindOfClass:[NSString class]] && [osHead hasPrefix:@"http"]) return osHead;
    if (![portrait isKindOfClass:[NSString class]] || !portrait.length) return nil;
    if ([portrait hasPrefix:@"http"]) return portrait;
    /* 二进制里的拼接模板：https://himg.bdimg.com/sys/portrait/item/%@.jpg */
    return [NSString stringWithFormat:@"https://himg.bdimg.com/sys/portrait/item/%@.jpg", portrait];
}

static NSDictionary *BTBMyResolveUser(void) {
    id model = nil;
    NSString *source = nil;

    /* 1) SAPIMainManager.currentLoginModel —— 12.0.3 里唯一确认的当前登录模型入口 */
    Class main = NSClassFromString(@"SAPIMainManager");
    if (main) {
        NSArray *accs = @[ @"sharedInstance", @"defaultManager", @"sharedManager", @"instance", @"manager" ];
        for (NSString *a in accs) {
            id mgr = BTBCall0([main class], a);
            if (mgr) BTBLogAlways(@"[my] SAPIMainManager 可访问器 %@ => %@", a, NSStringFromClass([mgr class]));
            id m = BTBCall0(mgr, @"currentLoginModel");
            if (m) { model = m; source = [NSString stringWithFormat:@"SAPIMainManager.%@ -> currentLoginModel", a]; break; }
        }
    }

    /* 2) 兜底：任何 SAPI/Login/Account 类上的 currentLoginModel / loginModel */
    if (!model) {
        int cnt = objc_getClassList(NULL, 0);
        if (cnt > 0) {
            Class *list = (Class *)malloc(sizeof(Class) * cnt);
            if (list) {
                cnt = objc_getClassList(list, cnt);
                for (int i = 0; i < cnt && !model; i++) {
                    const char *nm = class_getName(list[i]);
                    if (!nm) continue;
                    if (!(strstr(nm, "SAPI") || strstr(nm, "Login") || strstr(nm, "Account"))) continue;
                    Class c = list[i];
                    id obj = c;
                    NSArray *accs = @[ @"sharedInstance", @"defaultManager", @"sharedManager", @"instance" ];
                    for (NSString *a in accs) {
                        id mgr = BTBCall0(obj, a);
                        if (!mgr) continue;
                        id m = BTBCall0(mgr, @"currentLoginModel");
                        if (!m) m = BTBCall0(mgr, @"loginModel");
                        if (m) {
                            model = m;
                            source = [NSString stringWithFormat:@"%s.%@ -> currentLoginModel/loginModel", nm, a.UTF8String];
                            break;
                        }
                    }
                }
                free(list);
            }
        }
    }

    NSString *uidFallback = nil;
    {
        UITabBarController *tab = BTBFindTabController();
        for (UIViewController *vc in tab.viewControllers) {
            id u = BTBCall0(vc, @"currentUserUID");
            if (u) { uidFallback = [u isKindOfClass:[NSString class]] ? u : [u description]; break; }
        }
        if (uidFallback.length) BTBLogAlways(@"[my] 首页 VC 提供 uid=%@", uidFallback);
    }

    NSString *name = nil, *sub = nil, *uid = nil, *url = nil;
    if (model) {
        BTBLogAlways(@"[my] 登录模型 %@（来源 %@）", NSStringFromClass([model class]), source);

        name = BTBCall0(model, @"displayname");
        if (![name isKindOfClass:[NSString class]] || !name.length) {
            NSString *un = BTBCall0(model, @"uname");
            if ([un isKindOfClass:[NSString class]]) name = un;
        }
        NSString *uname = BTBCall0(model, @"uname");
        if ([uname isKindOfClass:[NSString class]] && [name isEqualToString:uname] == NO && uname.length) sub = uname;

        id u = BTBCall0(model, @"uid");
        if (u) uid = [u isKindOfClass:[NSString class]] ? u : [u description];
        if (!uid.length) uid = uidFallback;

        id portrait = BTBCall0(model, @"portrait");
        id osHead = BTBCall0(model, @"os_headImgURLString");
        url = BTBMyAvatarURL(portrait, osHead);
        if (!sub.length) sub = uid.length ? [NSString stringWithFormat:@"ID %@", uid] : nil;
        BTBLogAlways(@"[my] 用户卡：昵称=%@ 副标题=%@ 头像=%@", name, sub, url);
    } else {
        /* 3) 再兜底：NSUserDefaults 里找含 login 的项，只记 key 名，不猜数据结构 */
        NSDictionary *ud = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
        NSMutableArray *keys = [NSMutableArray array];
        for (NSString *k in ud) {
            NSString *lk = k.lowercaseString;
            if ([lk containsString:@"login"] || [lk containsString:@"portrait"]) {
                if (keys.count < 12) [keys addObject:k];
            }
        }
        BTBLogAlways(@"[my] 未取到登录模型；NSUserDefaults 相关 key=%s", keys.count ? [[keys componentsJoinedByString:@","] UTF8String] : "无");
        name = @"贴吧用户";
    }

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (name) d[@"name"] = name;
    if (sub) d[@"sub"] = sub;
    if (uid) d[@"uid"] = uid;
    if (url) d[@"url"] = url;
    return d;
}

#pragma mark - 钩子

static void btb_fv_didMove(void *self, SEL _cmd) {
    /* 关键：交换后 _cmd（didMoveToWindow）指向的就是本函数，调它 = 无限递归（1.4.0 崩溃原因）。
       原实现一定在替换选择子 btb_fv_didMoveToWindow 上，必须调那个。 */
    static int depth = 0;
    if (depth > 0) return;
    depth++;
    ((void (*)(void *, SEL))objc_msgSend)(self, NSSelectorFromString(@"btb_fv_didMoveToWindow"));
    @try {
        BTBMyAttach((__bridge UIView *)self);
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] attach 异常：%@", e.reason);
    }
    depth--;
}

void BTBInstallMyPageHooks(void) {
    Class fv = NSClassFromString(@"FlutterView");
    if (!fv) {
        BTBLogAlways(@"[my] 未找到 FlutterView 类，我的页替换不可用");
        return;
    }
    BOOL ok = BTBSwizzleImp(fv, @selector(didMoveToWindow),
                            NSSelectorFromString(@"btb_fv_didMoveToWindow"),
                            (IMP)btb_fv_didMove);
    BTBLogAlways(@"[my] FlutterView -didMoveToWindow 钩子=%s", ok ? "成功" : "失败");
}
