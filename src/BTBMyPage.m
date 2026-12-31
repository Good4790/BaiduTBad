/*
 * BTBMyPage.m —— 用自建原生页顶替「我的」页
 *
 * 贴吧 12.0.3 的「我的」页整页由 Flutter(Dart) 绘制（FlutterView），ObjC 钩子碰不到它，
 * 所以这里不碰 Flutter：直接在他所在 host 视图上盖一层不透明原生页。
 *
 * 页面结构：
 *   左上角 扫一扫   ····   右上角 设置
 *   头像 58pt + 昵称 / 副标题
 *   关注 xx   粉丝 xx   吧 xx
 *   [ 我的帖子 | 我的收藏 | 浏览历史 ]   ← 原创作中心胶囊位置
 *
 * 1.4.1 用户日志暴露的两个问题：
 *   · `FlutterView 0x0 已隐` —— 页面尺寸取了 FlutterView.frame（引擎刚建好时是 0x0），
 *     于是原生页 0x0 不可见，要等下一次 didMoveToWindow 才“慢慢出现”。
 *     本版：尺寸取宿主 VC 的 view.bounds，并在点中「我的」时立即挂载（不等 Flutter 起来）。
 *   · 红点 `(锚按钮)` —— 按钮里没找到图标，且回退公式漏减红点宽度，比原来更靠右。
 *
 * 120Hz：整页静态控件，无毛玻璃 / 无滚动视图 / 无阴影光栅化 / 无定时器。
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
   FlutterView 的 didMoveToWindow 继承自 UIView，class_getInstanceMethod 会拿到 UIView 的那个；
   直接 exchange 等于把 UIView 的实现换掉（全 App 视图都变），必崩。
   所以先用 class_addMethod 把原实现复制成本类自己的方法，再在「本类」范围内换。 */
static BOOL BTBSwizzleImp(Class cls, SEL orig, SEL repl, IMP newImp) {
    Method inherited = class_getInstanceMethod(cls, orig);
    if (!inherited) {
        BTBLogAlways(@"[my] swizzle 失败 %@（类 %@ 上没有原方法）",
                     NSStringFromSelector(orig), NSStringFromClass(cls));
        return NO;
    }
    class_addMethod(cls, orig, method_getImplementation(inherited), method_getTypeEncoding(inherited));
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

/* 前置声明 */
static UIImage *BTBMySymbol(NSString *name, CGFloat pt);
static NSAttributedString *BTBMyCountsText(NSString *follow, NSString *fans, NSString *forum);
static NSDictionary *BTBMyResolveUser(void);
static void BTBMyOpenEntry(BTBMyEntryKind kind, NSString *uid, UIView *from);
static BOOL BTBMyOpenClass(NSString *clsName, NSString *initSel);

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

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize s = self.bounds.size;
    CGFloat icon = 26.0, gap = 8.0, textH = 16.0;
    CGFloat total = icon + gap + textH;
    CGFloat top = floor((s.height - total) / 2.0);
    self.iconView.frame = CGRectMake(floor((s.width - icon) / 2.0), top, icon, icon);
    self.titleLabel.frame = CGRectMake(0, top + icon + gap, s.width, textH);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.alpha = 0.45;
    [super touchesBegan:touches withEvent:event];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.alpha = 1.0;
    [super touchesEnded:touches withEvent:event];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.alpha = 1.0;
    [super touchesCancelled:touches withEvent:event];
}

@end

#pragma mark - 原生「我的」页

@interface BTBMyPageView : UIView
@property (nonatomic, strong) UIButton *scanButton;
@property (nonatomic, strong) UIButton *settingButton;
@property (nonatomic, strong) UIImageView *avatarView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *subLabel;
@property (nonatomic, strong) UILabel *countsLabel;
@property (nonatomic, strong) UIView *rowBox;
@property (nonatomic, strong) NSArray<BTBMyEntryView *> *entries;
@property (nonatomic, copy) NSString *uid;
@end

@implementation BTBMyPageView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor systemBackgroundColor];
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.opaque = YES;

        _scanButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_scanButton setImage:BTBMySymbol(@"qrcode.viewfinder", 19.0) forState:UIControlStateNormal];
        _scanButton.tintColor = [UIColor labelColor];
        [_scanButton addTarget:self action:@selector(tapScan) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_scanButton];

        _settingButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_settingButton setImage:BTBMySymbol(@"gearshape", 19.0) forState:UIControlStateNormal];
        _settingButton.tintColor = [UIColor labelColor];
        [_settingButton addTarget:self action:@selector(tapSetting) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_settingButton];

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

        _countsLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _countsLabel.attributedText = BTBMyCountsText(nil, nil, nil);
        [self addSubview:_countsLabel];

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

/* SF Symbols：线性镂空、自动深色模式、矢量渲染，五个图标同一笔画风格 */
static UIImage *BTBMySymbol(NSString *name, CGFloat pt) {
    Class imgCls = [UIImage class];
    if (![imgCls respondsToSelector:NSSelectorFromString(@"systemImageNamed:")]) return nil;
    UIImage *base = ((id (*)(id, SEL, id))objc_msgSend)(imgCls, NSSelectorFromString(@"systemImageNamed:"), name);
    if (!base) return nil;
    Class cfgCls = objc_getClass("UIImageSymbolConfiguration");
    SEL s = NSSelectorFromString(@"configurationWithPointSize:weight:");
    if (cfgCls && [(id)cfgCls respondsToSelector:s]) {
        id cfg = ((id (*)(id, SEL, CGFloat, NSInteger))objc_msgSend)((id)cfgCls, s, pt, 4 /* regular */);
        if (cfg && [base respondsToSelector:NSSelectorFromString(@"imageWithConfiguration:")]) {
            return ((id (*)(id, SEL, id))objc_msgSend)(base, NSSelectorFromString(@"imageWithConfiguration:"), cfg);
        }
    }
    return base;
}

/* 「关注 12  粉丝 34  吧 56」：数字加粗、标签灰色，缺数据用 - 占位 */
static NSAttributedString *BTBMyCountsText(NSString *follow, NSString *fans, NSString *forum) {
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    NSDictionary *keyAttr = @{ NSFontAttributeName: [UIFont systemFontOfSize:11.0],
                               NSForegroundColorAttributeName: [UIColor secondaryLabelColor] };
    NSDictionary *valAttr = @{ NSFontAttributeName: [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold],
                               NSForegroundColorAttributeName: [UIColor labelColor] };
    NSArray *pairs = @[ @[ @"关注 ", follow ?: @"-" ], @[ @"粉丝 ", fans ?: @"-" ], @[ @"吧 ", forum ?: @"-" ] ];
    for (NSUInteger i = 0; i < pairs.count; i++) {
        if (i > 0) {
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"   " attributes:keyAttr]];
        }
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:[pairs[i] objectAtIndex:0] attributes:keyAttr]];
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:[pairs[i] objectAtIndex:1] attributes:valAttr]];
    }
    return out;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat top = self.safeAreaInsets.top;
    if (top <= 0) top = 44.0;

    /* 顶栏：左扫一扫、右设置 */
    CGFloat barH = 40.0;
    self.scanButton.frame = CGRectMake(8.0, top + 4.0, barH, barH);
    self.settingButton.frame = CGRectMake(w - barH - 8.0, top + 4.0, barH, barH);

    CGFloat pad = 16.0;
    CGFloat avatar = 58.0;
    CGFloat cardY = top + barH + 8.0;

    self.avatarView.frame = CGRectMake(pad, cardY, avatar, avatar);

    CGFloat textX = pad + avatar + 14.0;
    CGFloat textW = w - textX - pad;
    self.nameLabel.frame = CGRectMake(textX, cardY + 1.0, textW, 25.0);
    self.subLabel.frame = CGRectMake(textX, cardY + 24.0, textW, 15.0);
    self.countsLabel.frame = CGRectMake(textX, cardY + 40.0, textW, 18.0);

    CGFloat rowY = cardY + avatar + 14.0;
    CGFloat rowH = 66.0;
    self.rowBox.frame = CGRectMake(pad, rowY, w - pad * 2.0, rowH);

    CGFloat cw = floor((w - pad * 2.0) / 3.0);
    for (NSUInteger i = 0; i < self.entries.count; i++) {
        BTBMyEntryView *e = [self.entries objectAtIndex:i];
        e.frame = CGRectMake(cw * i, 0, cw, rowH);
    }
}

- (void)entryTapped:(BTBMyEntryView *)sender {
    BTBMyOpenEntry(sender.kind, self.uid, self);
}

- (void)tapScan {
    BTBLogAlways(@"[my] 点击 扫一扫");
    BTBMyOpenClass(@"TBCQRCodeScannerViewController", nil);
}

- (void)tapSetting {
    BTBLogAlways(@"[my] 点击 设置");
    BTBMyOpenClass(@"TBCSettingViewController", nil);
}

- (void)fillWithUser:(NSDictionary *)user {
    self.nameLabel.text = user[@"name"] ?: @"贴吧用户";
    self.subLabel.text = user[@"sub"];
    self.uid = user[@"uid"];
    self.countsLabel.attributedText = BTBMyCountsText(user[@"follow"], user[@"fans"], user[@"forum"]);
    [self setNeedsLayout];
    NSString *url = user[@"url"];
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
        [self performSelectorOnMainThread:@selector(applyAvatar:) withObject:img waitUntilDone:NO];
    }
}

- (void)applyAvatar:(UIImage *)img {
    self.avatarView.image = img;
}

@end

#pragma mark - 打开页面

static UIViewController *BTBTopMostVC(void) {
    UIWindow *key = nil;
    NSArray *wins = [UIApplication sharedApplication].windows;
    for (UIWindow *w in wins) {
        if (w.isKeyWindow) { key = w; break; }
    }
    if (!key) key = wins.firstObject;
    UIViewController *vc = key.rootViewController;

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

static BOOL BTBMyOpenClass(NSString *clsName, NSString *initSel) {
    Class c = NSClassFromString(clsName);
    if (!c) {
        BTBLogAlways(@"[my] 类缺失 %@", clsName);
        return NO;
    }
    id vc = nil;
    if (initSel.length) vc = BTBCall0([c alloc], initSel);
    if (!vc) vc = BTBCall0([c alloc], @"init");
    if (!vc) {
        BTBLogAlways(@"[my] %@ 初始化失败", clsName);
        return NO;
    }
    BTBLogAlways(@"[my] 打开 %@", clsName);
    BTBMyPush(vc);
    return YES;
}

static void BTBMyOpenEntry(BTBMyEntryKind kind, NSString *uid, UIView *from) {
    (void)from;
    @try {
        if (kind == BTBMyEntryPost) {
            Class c = NSClassFromString(@"TBCRebornPersonalPostViewController");
            id vc = c ? BTBCallIN2([c alloc], @"initWithUserID:isHost:", (uid.length ? uid : @""), NO) : nil;
            if (vc) {
                BTBLogAlways(@"[my] 入口 帖子 → TBCRebornPersonalPostViewController");
                BTBMyPush(vc);
                return;
            }
            if (BTBMyOpenClass(@"TBCMyPostViewController", nil)) {
                BTBLogAlways(@"[my] 入口 帖子 → TBCMyPostViewController（兜底）");
                return;
            }
        } else if (kind == BTBMyEntryFavorite) {
            NSArray *cands = @[ @"TBCFavoriteForumViewController", @"TBCPersonFavouriteBarsViewController" ];
            for (NSString *n in cands) {
                if (BTBMyOpenClass(n, nil)) {
                    BTBLogAlways(@"[my] 入口 收藏 → %@", n);
                    return;
                }
            }
        } else {
            Class c = NSClassFromString(@"TBCUserHistoryViewController");
            id vc = c ? BTBCallIN3([c alloc], @"initWithSourceType:forumName:dateFilter:", 0, @"", nil) : nil;
            if (vc) {
                BTBLogAlways(@"[my] 入口 历史 → TBCUserHistoryViewController");
                BTBMyPush(vc);
                return;
            }
        }
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] 入口 %ld 打开异常：%@", (long)kind, e.reason);
        return;
    }
    BTBLogAlways(@"[my] 入口 %ld 点击：候选 VC 都不可用", (long)kind);
}

#pragma mark - 用户卡数据

static NSString *BTBMyAvatarURL(NSString *portrait, NSString *osHead) {
    if ([osHead isKindOfClass:[NSString class]] && [osHead hasPrefix:@"http"]) return osHead;
    if (![portrait isKindOfClass:[NSString class]] || !portrait.length) return nil;
    if ([portrait hasPrefix:@"http"]) return portrait;
    /* 二进制里的拼接模板：https://himg.bdimg.com/sys/portrait/item/%@.jpg */
    return [NSString stringWithFormat:@"https://himg.bdimg.com/sys/portrait/item/%@.jpg", portrait];
}

static NSString *BTBMyNumString(id v) {
    if (!v) return nil;
    if ([v isKindOfClass:[NSNumber class]]) {
        long long n = [v longLongValue];
        if (n >= 10000) return [NSString stringWithFormat:@"%.1fw", n / 10000.0];
        return [NSString stringWithFormat:@"%lld", n];
    }
    if ([v isKindOfClass:[NSString class]] && [v length]) return v;
    return nil;
}

static id BTBMyKVC(id obj, NSString *key) {
    if (!obj) return nil;
    @try {
        return [obj valueForKey:key];
    } @catch (NSException *e) {
        return nil;
    }
}

/* 关注 / 粉丝 / 吧：找 TBCPersonalInfoManager 的缓存 profile，再逐字段试 */
static NSDictionary *BTBMyResolveCounts(void) {
    id mgr = nil;
    Class c = NSClassFromString(@"TBCPersonalInfoManager");
    NSArray *accs = @[ @"sharedInstance", @"sharedManager", @"defaultManager", @"manager", @"instance" ];
    for (NSString *a in accs) {
        mgr = c ? BTBCall0([c class], a) : nil;
        if (mgr) break;
    }
    id prof = BTBCall0(mgr, @"cachedProfile");
    if (!prof) prof = BTBCall0(BTBCall0(mgr, @"personalInfoModel"), @"profile");

    if (!prof) {
        BTBLogAlways(@"[my] 统计数据：无缓存 profile（manager=%@）", mgr ? NSStringFromClass([mgr class]) : @"缺失");
        return nil;
    }

    NSString *follow = BTBMyNumString(BTBMyKVC(prof, @"followNum"));
    if (!follow) follow = BTBMyNumString(BTBMyKVC(prof, @"followCount"));
    if (!follow) follow = BTBMyNumString(BTBMyKVC(prof, @"concernNum"));
    NSString *fans = BTBMyNumString(BTBMyKVC(prof, @"fansNum"));
    if (!fans) fans = BTBMyNumString(BTBMyKVC(prof, @"fansCount"));
    NSString *forum = BTBMyNumString(BTBMyKVC(prof, @"forumNum"));
    if (!forum) forum = BTBMyNumString(BTBMyKVC(prof, @"forumnum"));
    if (!forum) forum = BTBMyNumString(BTBMyKVC(prof, @"forumCount"));

    if (!follow || !fans || !forum) {
        id user = BTBMyKVC(prof, @"user");
        if (user) {
            if (!follow) follow = BTBMyNumString(BTBMyKVC(user, @"followNum"));
            if (!fans) fans = BTBMyNumString(BTBMyKVC(user, @"fansNum"));
            if (!forum) forum = BTBMyNumString(BTBMyKVC(user, @"forumNum"));
        }
    }

    BTBLogAlways(@"[my] 统计数据 关注=%@ 粉丝=%@ 吧=%@（profile=%@）",
                 follow ?: @"?", fans ?: @"?", forum ?: @"?", NSStringFromClass([prof class]));

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (follow) d[@"follow"] = follow;
    if (fans) d[@"fans"] = fans;
    if (forum) d[@"forum"] = forum;
    return d.count ? d : nil;
}

static NSDictionary *BTBMyResolveUser(void) {
    id model = nil;
    NSString *source = nil;

    NSArray *table = @[ @[ @"SAPIMainManager", @"currentLoginModel" ],
                        @[ @"BIMUserManager", @"currentLoginUser" ],
                        @[ @"ALALiveAccountManager", @"loginModel" ] ];
    NSArray *accs0 = @[ @"sharedInstance", @"sharedManager", @"defaultManager", @"instance", @"manager", @"shared" ];
    for (NSArray *row in table) {
        if (model) break;
        Class c = NSClassFromString([row objectAtIndex:0]);
        if (!c) continue;
        for (NSString *a in accs0) {
            id mgr = BTBCall0([c class], a);
            if (!mgr) continue;
            id m = BTBCall0(mgr, [row objectAtIndex:1]);
            if (m) {
                model = m;
                source = [NSString stringWithFormat:@"%@.%@ -> %@", [row objectAtIndex:0], a, [row objectAtIndex:1]];
                break;
            }
        }
    }

    NSString *uidFallback = nil;
    {
        NSArray *wins = [UIApplication sharedApplication].windows;
        UITabBarController *tab = nil;
        for (UIWindow *w in wins) {
            if ([w.rootViewController isKindOfClass:[UITabBarController class]]) { tab = (UITabBarController *)w.rootViewController; break; }
        }
        for (UIViewController *vc in tab.viewControllers) {
            id u = BTBCall0(vc, @"currentUserUID");
            if (u) { uidFallback = [u isKindOfClass:[NSString class]] ? u : [u description]; break; }
        }
    }

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (model) {
        NSString *name = BTBCall0(model, @"displayname");
        if (![name isKindOfClass:[NSString class]] || !name.length) name = BTBCall0(model, @"uname");
        NSString *uname = BTBCall0(model, @"uname");
        NSString *sub = nil;
        if ([uname isKindOfClass:[NSString class]] && uname.length && ![uname isEqualToString:name]) sub = uname;

        id u = BTBCall0(model, @"uid");
        NSString *uid = u ? ([u isKindOfClass:[NSString class]] ? u : [u description]) : nil;
        if (!uid.length) uid = uidFallback;
        if (!sub.length && uid.length) sub = [NSString stringWithFormat:@"ID %@", uid];

        NSString *url = BTBMyAvatarURL(BTBCall0(model, @"portrait"), BTBCall0(model, @"os_headImgURLString"));
        if (name) d[@"name"] = name;
        if (sub) d[@"sub"] = sub;
        if (uid) d[@"uid"] = uid;
        if (url) d[@"url"] = url;
        BTBLogAlways(@"[my] 用户卡：昵称=%@ 副标题=%@ 头像=%@（%@）", name, sub, url, source);
    } else {
        d[@"name"] = @"贴吧用户";
        if (uidFallback.length) d[@"uid"] = uidFallback;
        BTBLogAlways(@"[my] 未取到登录模型（uid 兜底=%@）", uidFallback);
    }

    NSDictionary *counts = BTBMyResolveCounts();
    if (counts) [d addEntriesFromDictionary:counts];
    return d;
}

#pragma mark - 挂载（点中「我的」立刻挂，不等 Flutter 起来）

static const void *kBTBMyPageKey = &kBTBMyPageKey;
static BOOL gBTBMyAttachLogged = NO;

static UITabBarController *BTBFindTabController(void) {
    NSArray *wins = [UIApplication sharedApplication].windows;
    for (UIWindow *w in wins) {
        UIViewController *vc = w.rootViewController;
        if ([vc isKindOfClass:[UITabBarController class]]) return (UITabBarController *)vc;
        for (UIViewController *child in vc.childViewControllers) {
            if ([child isKindOfClass:[UITabBarController class]]) return (UITabBarController *)child;
        }
    }
    return nil;
}

static BOOL BTBMyIsMyTabSelected(void) {
    UITabBarController *tab = BTBFindTabController();
    if (!tab || tab.viewControllers.count < 2) return NO;
    return (tab.selectedIndex == (NSInteger)tab.viewControllers.count - 1);
}

/* 把 host 视图树里所有 FlutterView 隐掉（Dart 侧不再出帧） */
static void BTBMyHideFlutterIn(UIView *root) {
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger guard = 0;
    while (queue.count && guard++ < 400) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSString *cn = NSStringFromClass([v class]);
        if ([cn rangeOfString:@"Flutter" options:NSCaseInsensitiveSearch].location != NSNotFound && v.alpha != 0.0) {
            v.alpha = 0.0;
        }
        if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
    }
}

/* 保证「我的」页被原生页覆盖；点中该 tab 时立即调用 */
void BTBMyEnsureForTab(void) {
    if (!BTBMyIsMyTabSelected()) return;

    UITabBarController *tab = BTBFindTabController();
    UIViewController *last = [tab.viewControllers lastObject];
    UIView *host = last.view;             /* 触发 view 加载，Flutter 也会因此更早起 */
    if (!host) return;

    BTBMyPageView *page = objc_getAssociatedObject(host, kBTBMyPageKey);
    if (!page) {
        page = [[BTBMyPageView alloc] initWithFrame:host.bounds];
        [host addSubview:page];
        objc_setAssociatedObject(host, kBTBMyPageKey, page, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [page fillWithUser:BTBMyResolveUser()];
        BTBLogAlways(@"[my] 「我的」页已挂原生页 %.0fx%.0f（host=%@）v=%s",
                     host.bounds.size.width, host.bounds.size.height,
                     NSStringFromClass([host class]), BTB_VERSION_STR);
    } else {
        [host bringSubviewToFront:page];
        if (!CGRectEqualToRect(page.frame, host.bounds)) page.frame = host.bounds;
    }

    BTBMyHideFlutterIn(host);

    if (!gBTBMyAttachLogged) {
        gBTBMyAttachLogged = YES;
        BTBLogAlways(@"[my] 布局：顶栏 40 + 用户卡 58 + 统计行 + 三入口 66");
    }
}

#pragma mark - 钩子

static void btb_fv_didMove(void *self, SEL _cmd) {
    /* 交换后 _cmd（didMoveToWindow）指向本函数，调它 = 无限递归（1.4.0 崩溃）。
       原实现在替换选择子 btb_fv_didMoveToWindow 上。 */
    static int depth = 0;
    if (depth > 0) return;
    depth++;
    ((void (*)(void *, SEL))objc_msgSend)(self, NSSelectorFromString(@"btb_fv_didMoveToWindow"));
    @try {
        BTBMyEnsureForTab();
        /* Flutter 视图后加进来会盖住原生页，这里再拿回最上层 */
        UITabBarController *tab = BTBFindTabController();
        UIView *host = tab.viewControllers.lastObject.view;
        BTBMyPageView *page = objc_getAssociatedObject(host, kBTBMyPageKey);
        if (page && page.superview) [page.superview bringSubviewToFront:page];
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] attach 异常：%@", e.reason);
    }
    depth--;
}

void BTBInstallMyPageHooks(void) {
    Class fv = NSClassFromString(@"FlutterView");
    if (!fv) {
        BTBLogAlways(@"[my] 未找到 FlutterView 类（仍可挂：点 tab 时挂载）");
    } else {
        BOOL ok = BTBSwizzleImp(fv, @selector(didMoveToWindow),
                                NSSelectorFromString(@"btb_fv_didMoveToWindow"),
                                (IMP)btb_fv_didMove);
        BTBLogAlways(@"[my] FlutterView -didMoveToWindow 钩子=%s", ok ? "ok" : "fail");
    }
}
