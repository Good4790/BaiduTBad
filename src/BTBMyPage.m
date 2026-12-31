/*
 * BTBMyPage.m —— 用自建原生页顶替「我的」页
 *
 * 贴吧 12.0.3 的「我的」页整页由 Flutter(Dart) 绘制（FlutterView），ObjC 钩子碰不到它，
 * 所以这里不碰 Flutter：直接在他所在 host 视图上盖一层不透明原生页。
 *
 * 页面结构：
 *   左上角 扫一扫   ····   右上角 设置
 *   头像 58pt + 昵称 / 副标题
 *   关注 xx    粉丝 xx    吧 xx      ← 三个独立 label，间距固定 24pt，数字再长也不会挤
 *   [ 我的帖子 | 我的收藏 | 浏览历史 ]   ← 原创作中心胶囊位置，彩色图标
 *
 * 入口跳转走 App 自己的 Flutter→原生 路由 key（二进制里已确认存在）：
 *   kNativePageKeyMyPostAndReply / kNativePageKeyMyCollection / kNativePageKeyViewHistory
 *   kNativePageKeyQRCodeScanner / kNativePageKeySetting
 * 路由不可用（或 0.9s 内没有新页面被压栈）时，退回原生 VC 类。
 * 1.4.x 的教训：`TBCFavoriteForumViewController` 是「吧广场」页（initBarSquareModel /
 * gotoRecommendForumTabIfNeed），拿它当收藏入口，用户看到的就是进吧。
 *
 * 整页放在 UIScrollView 里，alwaysBounceVertical=YES —— 内容很少也能上下拖，有触顶/触底的 Q 弹。
 *
 * 120Hz：静态控件 + 一个 UIScrollView，无毛玻璃 / 无阴影光栅化 / 无定时器轮询。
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

static void BTBCallBool1(id obj, NSString *selName, BOOL v) {
    if (!obj) return;
    SEL s = NSSelectorFromString(selName);
    if (![obj respondsToSelector:s]) return;
    NSMethodSignature *sig = [obj methodSignatureForSelector:s];
    if (!sig) return;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = obj;
    inv.selector = s;
    [inv setArgument:&v atIndex:2];
    [inv invoke];
}

static void BTBCallInt1(id obj, NSString *selName, NSInteger v) {
    if (!obj) return;
    SEL s = NSSelectorFromString(selName);
    if (![obj respondsToSelector:s]) return;
    NSMethodSignature *sig = [obj methodSignatureForSelector:s];
    if (!sig) return;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = obj;
    inv.selector = s;
    [inv setArgument:&v atIndex:2];
    [inv invoke];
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

static void BTBCallVoid4(id obj, NSString *selName, id a1, id a2, id a3, id a4) {
    if (!obj) return;
    SEL s = NSSelectorFromString(selName);
    if (![obj respondsToSelector:s]) return;
    NSMethodSignature *sig = [obj methodSignatureForSelector:s];
    if (!sig || sig.numberOfArguments < 6) return;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = obj;
    inv.selector = s;
    [inv setArgument:&a1 atIndex:2];
    [inv setArgument:&a2 atIndex:3];
    [inv setArgument:&a3 atIndex:4];
    [inv setArgument:&a4 atIndex:5];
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

typedef NS_ENUM(NSInteger, BTBMyStatKind) {
    BTBMyStatFollow = 0,
    BTBMyStatFans,
    BTBMyStatForum,
};

/* 前置声明 */
static UIImage *BTBMySymbol(NSString *name, CGFloat pt);
static NSDictionary *BTBMyResolveUser(void);
static NSDictionary *BTBMyResolveCounts(void);
static void BTBMyCaptureProfileObject(id prof);
static id BTBMyKVC(id obj, NSString *key);
static void BTBMyScanContainer(id node, int depth, NSMutableDictionary *out, NSMutableArray *trace);
static NSArray *BTBMyChildKeys(void);
static BOOL BTBMyNumFromIvar(id obj, Ivar iv, long long *out);
static NSString *BTBMyNumTextFromIvar(id obj, Ivar iv);
static NSString *BTBMyCountByRealName(id obj);
static void BTBMyScanNumbers(id obj, int depth, NSMutableDictionary *out, NSMutableArray *trace);
static NSAttributedString *BTBMyCountPairText(NSString *key, NSString *value);
static void BTBMyOpenEntry(BTBMyEntryKind kind, NSString *uid, UIView *from);
static BOOL BTBMyOpenClass(NSString *clsName, NSString *initSel);
static void BTBMyClassFallback(BTBMyEntryKind kind, NSString *uid);
static UIViewController *BTBTopMostVC(void);
static void BTBMyPush(UIViewController *vc);
static void BTBMyOpenStats(BTBMyStatKind kind, NSString *uid);
static void BTBMyOpenProfileTab(NSString *uid, NSInteger tabIndex);
static NSInteger BTBMyAttentionFansType(void);
static UITabBarController *BTBFindTabController(void);
extern char kBTBConcernPageKey;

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
    CGFloat icon = 27.0, gap = 7.0, textH = 16.0;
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
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIView *content;
@property (nonatomic, strong) UIButton *scanButton;
@property (nonatomic, strong) UIButton *settingButton;
@property (nonatomic, strong) UIImageView *avatarView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *subLabel;
@property (nonatomic, strong) UIView *userCard;
@property (nonatomic, strong) UIControl *followCtl;
@property (nonatomic, strong) UIControl *fansCtl;
@property (nonatomic, strong) UIControl *forumCtl;
@property (nonatomic, strong) UILabel *followLabel;
@property (nonatomic, strong) UILabel *fansLabel;
@property (nonatomic, strong) UILabel *forumLabel;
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

        /* 整页可滚动：内容很少也允许上下拖，触顶/触底有 Q 弹 */
        _scroll = [[UIScrollView alloc] initWithFrame:self.bounds];
        _scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _scroll.alwaysBounceVertical = YES;
        _scroll.showsVerticalScrollIndicator = NO;
        _scroll.backgroundColor = [UIColor clearColor];
        if ([_scroll respondsToSelector:@selector(setContentInsetAdjustmentBehavior:)]) {
            _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        }
        [self addSubview:_scroll];

        _content = [[UIView alloc] initWithFrame:self.bounds];
        [_scroll addSubview:_content];

        _scanButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_scanButton setImage:BTBMySymbol(@"qrcode.viewfinder", 19.0) forState:UIControlStateNormal];
        _scanButton.tintColor = [UIColor labelColor];
        [_scanButton addTarget:self action:@selector(tapScan) forControlEvents:UIControlEventTouchUpInside];
        [_content addSubview:_scanButton];

        _settingButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_settingButton setImage:BTBMySymbol(@"gearshape", 19.0) forState:UIControlStateNormal];
        _settingButton.tintColor = [UIColor labelColor];
        [_settingButton addTarget:self action:@selector(tapSetting) forControlEvents:UIControlEventTouchUpInside];
        [_content addSubview:_settingButton];

        /* 用户卡（头像+昵称+ID）整块可点 → 自己的主页；先加，统计控件后加，命中优先级自然正确 */
        _userCard = [[UIView alloc] initWithFrame:CGRectZero];
        _userCard.userInteractionEnabled = YES;
        UITapGestureRecognizer *cardTap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                                 action:@selector(openSelfHome)];
        [_userCard addGestureRecognizer:cardTap];
        [_content addSubview:_userCard];

        _avatarView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _avatarView.backgroundColor = [UIColor tertiarySystemFillColor];
        _avatarView.layer.cornerRadius = 29.0;
        _avatarView.layer.masksToBounds = YES;
        _avatarView.contentMode = UIViewContentModeScaleAspectFill;
        [_content addSubview:_avatarView];

        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightSemibold];
        _nameLabel.textColor = [UIColor labelColor];
        [_content addSubview:_nameLabel];

        _subLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
        _subLabel.textColor = [UIColor secondaryLabelColor];
        [_content addSubview:_subLabel];

        /* 关注 / 粉丝 / 吧：每个都是独立 UIControl + 独立 label，间距由布局给，都能点 */
        _followLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _fansLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _forumLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _followCtl = [[UIControl alloc] initWithFrame:CGRectZero];
        _fansCtl = [[UIControl alloc] initWithFrame:CGRectZero];
        _forumCtl = [[UIControl alloc] initWithFrame:CGRectZero];
        NSArray *ctls0 = @[ _followCtl, _fansCtl, _forumCtl ];
        NSArray *labs0 = @[ _followLabel, _fansLabel, _forumLabel ];
        for (NSUInteger i = 0; i < 3; i++) {
            UIControl *c0 = [ctls0 objectAtIndex:i];
            UILabel *l0 = [labs0 objectAtIndex:i];
            c0.tag = (NSInteger)i;
            [c0 addTarget:self action:@selector(statTapped:) forControlEvents:UIControlEventTouchUpInside];
            [l0 setAttributedText:BTBMyCountPairText(@"", nil)];
            [c0 addSubview:l0];
            [_content addSubview:c0];
        }

        _rowBox = [[UIView alloc] initWithFrame:CGRectZero];
        _rowBox.backgroundColor = [UIColor secondarySystemBackgroundColor];
        _rowBox.layer.cornerRadius = 16.0;
        [_content addSubview:_rowBox];

        NSArray *titles = @[ @"我的帖子", @"我的收藏", @"浏览历史" ];
        /* 彩色图标：实心字形 + 各自的品牌色（原页图标是服务端下发的图片，离线取不到，
           这里用同一套线性/实心字形的彩色版本保持观感一致） */
        NSArray *symbols = @[ @"doc.text.fill", @"star.fill", @"clock.fill" ];
        NSArray *colors = @[ [UIColor colorWithRed:0.20 green:0.48 blue:0.96 alpha:1.0],   /* 蓝 */
                             [UIColor colorWithRed:1.00 green:0.58 blue:0.00 alpha:1.0],   /* 橙 */
                             [UIColor colorWithRed:0.19 green:0.69 blue:0.78 alpha:1.0] ]; /* 青 */
        NSMutableArray *arr = [NSMutableArray array];
        for (NSUInteger i = 0; i < 3; i++) {
            BTBMyEntryView *e = [[BTBMyEntryView alloc] initWithFrame:CGRectZero];
            e.kind = (BTBMyEntryKind)i;
            e.titleLabel.text = [titles objectAtIndex:i];
            e.iconView.image = [BTBMySymbol([symbols objectAtIndex:i], 21.0)
                                imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
            e.iconView.tintColor = [colors objectAtIndex:i];
            [e addTarget:self action:@selector(entryTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_rowBox addSubview:e];
            [arr addObject:e];
        }
        _entries = arr;

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(refreshCounts)
                                                     name:BTBProfileCountsReadyNotification
                                                   object:nil];
    }
    return self;
}

- (void)refreshCounts {
    NSDictionary *counts = BTBMyResolveCounts();
    if (!counts) return;
    if (counts[@"follow"]) self.followLabel.attributedText = BTBMyCountPairText(@"关注", counts[@"follow"]);
    if (counts[@"fans"]) self.fansLabel.attributedText = BTBMyCountPairText(@"粉丝", counts[@"fans"]);
    if (counts[@"forum"]) self.forumLabel.attributedText = BTBMyCountPairText(@"吧", counts[@"forum"]);
    [self setNeedsLayout];
}

/* SF Symbols：矢量、自动深色模式 */
static UIImage *BTBMySymbol(NSString *name, CGFloat pt) {
    Class imgCls = [UIImage class];
    if (![imgCls respondsToSelector:NSSelectorFromString(@"systemImageNamed:")]) return nil;
    UIImage *base = ((id (*)(id, SEL, id))objc_msgSend)(imgCls, NSSelectorFromString(@"systemImageNamed:"), name);
    if (!base) return nil;
    Class cfgCls = objc_getClass("UIImageSymbolConfiguration");
    SEL s = NSSelectorFromString(@"configurationWithPointSize:weight:");
    if (cfgCls && [(id)cfgCls respondsToSelector:s]) {
        id cfg = ((id (*)(id, SEL, CGFloat, NSInteger))objc_msgSend)((id)cfgCls, s, pt, 5 /* medium */);
        if (cfg && [base respondsToSelector:NSSelectorFromString(@"imageWithConfiguration:")]) {
            return ((id (*)(id, SEL, id))objc_msgSend)(base, NSSelectorFromString(@"imageWithConfiguration:"), cfg);
        }
    }
    return base;
}

/* 「关注 12」：标签 11pt 灰 + 数字 14pt 半粗。三个各自成 label，间距由布局给，数字再长也不会挤 */
static NSAttributedString *BTBMyCountText(NSString *value) {
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"关注" attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:11.0],
        NSForegroundColorAttributeName: [UIColor secondaryLabelColor] }]];
    return out;
}

static NSAttributedString *BTBMyCountPairText(NSString *key, NSString *value) {
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:key attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:11.0],
        NSForegroundColorAttributeName: [UIColor secondaryLabelColor] }]];
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:@" "]]; 
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:(value.length ? value : @"-") attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [UIColor labelColor] }]];
    return out;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    self.scroll.frame = self.bounds;

    CGFloat top = self.safeAreaInsets.top;
    if (top <= 0) top = 44.0;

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

    /* 关注 / 粉丝 / 吧：各自按内容宽度排，项间距固定 24pt */
    CGFloat cy = cardY + 40.0;
    CGFloat cx = textX;
    CGFloat maxX = w - pad;
    NSArray *ctls = @[ self.followCtl, self.fansCtl, self.forumCtl ];
    NSArray *labs = @[ self.followLabel, self.fansLabel, self.forumLabel ];
    for (NSUInteger i = 0; i < 3; i++) {
        UIControl *c = [ctls objectAtIndex:i];
        UILabel *l = [labs objectAtIndex:i];
        CGSize fit = [l sizeThatFits:CGSizeMake(maxX - cx, 18.0)];
        CGFloat lw = ceil(fit.width);
        if (cx + lw > maxX) lw = maxX - cx;
        if (lw < 26.0) lw = 26.0;
        c.frame = CGRectMake(cx - 2.0, cy - 6.0, lw + 4.0, 30.0);   /* 上下各多 6pt，好点 */
        l.frame = CGRectMake(2.0, 6.0, lw, 18.0);
        cx += lw + 30.0;
    }
    self.userCard.frame = CGRectMake(pad, cardY, w - pad * 2.0, avatar);

    CGFloat rowY = cardY + avatar + 14.0;
    CGFloat rowH = 66.0;
    self.rowBox.frame = CGRectMake(pad, rowY, w - pad * 2.0, rowH);

    CGFloat cw = floor((w - pad * 2.0) / 3.0);
    for (NSUInteger i = 0; i < self.entries.count; i++) {
        BTBMyEntryView *e = [self.entries objectAtIndex:i];
        e.frame = CGRectMake(cw * i, 0, cw, rowH);
    }

    /* 内容高度少于屏高时也留 1pt，配合 alwaysBounceVertical 就能上下拖动 */
    CGFloat contentH = rowY + rowH + 24.0;
    if (contentH < h + 1.0) contentH = h + 1.0;
    self.content.frame = CGRectMake(0, 0, w, contentH);
    self.scroll.contentSize = CGSizeMake(w, contentH);
}

- (void)statTapped:(UIControl *)sender {
    BTBLogAlways(@"[my] 点击 统计项 %ld", (long)sender.tag);
    BTBMyOpenStats((BTBMyStatKind)sender.tag, self.uid);
}

- (void)openSelfHome {
    BTBLogAlways(@"[my] 点击 用户卡 → 自己的主页");
    BTBMyOpenProfileTab(self.uid, 0);
}

- (void)entryTapped:(BTBMyEntryView *)sender {
    BTBMyOpenEntry(sender.kind, self.uid, self);
}

- (void)tapScan {
    BTBLogAlways(@"[my] 点击 扫一扫");
    if (!BTBMyOpenClass(@"TBCQRCodeScannerViewController", nil)) BTBLogAlways(@"[my] 扫一扫类缺失");
}

- (void)tapSetting {
    BTBLogAlways(@"[my] 点击 设置");
    if (!BTBMyOpenClass(@"TBCSettingViewController", nil)) BTBLogAlways(@"[my] 设置类缺失");
}

- (void)fillWithUser:(NSDictionary *)user {
    self.nameLabel.text = user[@"name"] ?: @"贴吧用户";
    self.subLabel.text = user[@"sub"];
    self.uid = user[@"uid"];
    self.followLabel.attributedText = BTBMyCountPairText(@"关注", user[@"follow"]);
    self.fansLabel.attributedText = BTBMyCountPairText(@"粉丝", user[@"fans"]);
    self.forumLabel.attributedText = BTBMyCountPairText(@"吧", user[@"forum"]);
    [self setNeedsLayout];
    NSString *url = user[@"url"];
    if (url.length) [self performSelectorInBackground:@selector(loadAvatarInBackground:) withObject:url];
    [self performSelector:@selector(refreshCounts) withObject:nil afterDelay:0.8];
    [self performSelector:@selector(refreshCounts) withObject:nil afterDelay:2.0];
    /* 1.7.6：个人信息是静默拉起容器后才到的，补一次晚一点的兜底 */
    [self performSelector:@selector(refreshCounts) withObject:nil afterDelay:3.5];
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

/* 页面建好后再把分页拨到指定 tab（performSelector:afterDelay: 的目标） */
@interface UIViewController (BTBMyTab)
@end
@implementation UIViewController (BTBMyTab)
- (void)btbJumpToTab:(NSNumber *)idx {
    NSInteger want = idx.integerValue;
    @try {
        NSArray *segs = nil;
        @try { segs = [self valueForKey:@"segmentArray"]; } @catch (NSException *e) { segs = nil; }
        NSMutableArray *titles = [NSMutableArray array];
        if ([segs isKindOfClass:[NSArray class]]) {
            for (id o in segs) {
                NSString *t = nil;
                if ([o isKindOfClass:[NSString class]]) t = o;
                else if ([o respondsToSelector:NSSelectorFromString(@"title")]) {
                    @try { t = [o valueForKey:@"title"]; } @catch (NSException *e) { t = nil; }
                }
                [titles addObject:(t ?: [o description])];
            }
        }
        BTBLogAlways(@"[my] 分段：%@（想去的 tab=%ld）", titles.count ? [titles componentsJoinedByString:@"/"] : @"(空)", (long)want);

        NSInteger target = -1;
        if (want == 2) {           /* 帖子页：按文案找 */
            for (NSUInteger i = 0; i < titles.count; i++) {
                NSString *t = [titles objectAtIndex:i];
                if ([t rangeOfString:@"贴"].location != NSNotFound ||
                    [t rangeOfString:@"帖"].location != NSNotFound) { target = (NSInteger)i; break; }
            }
            if (target < 0 && titles.count >= 2) target = (NSInteger)titles.count - 1;
        } else {
            target = want;
        }
        if (target < 0 || (titles.count && target >= (NSInteger)titles.count)) target = 0;
        if ([self respondsToSelector:NSSelectorFromString(@"gotoTabPageWithIndex:")]) {
            BTBCallInt1(self, @"gotoTabPageWithIndex:", target);
            BTBLogAlways(@"[my] 分页已拨到 tab=%ld（%@）", (long)target, NSStringFromClass([self class]));
        }
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] 拨页异常：%@", e.reason);
    }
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

/* ============ 右滑返回（1.7.7 重做） ============
 * 真机两轮实测结论：
 *   1.7.5 换掉 delegate → 系统交互式返回收不了尾，栈被锁死；
 *   1.7.6 只打开 enabled（delegate 保持系统那个）→ 手势能起，但「滑到一半没成」照样锁死。
 * 也就是说贴吧这套自绘导航条 + Flutter 容器的组合，**系统那套交互式返回本来就不能中途取消**：
 * 一旦 interactive transition 起了又没完成，transitionCoordinator 挂住，右滑和返回键一起废。
 * 所以彻底不用系统那套：关掉 interactivePopGestureRecognizer，自己装一个屏幕左缘手势，
 * 只有「滑完了」才 pop（非交互式）。中途松手＝什么都不做，绝不会留下半截状态。 */
/* 最像用户操作的退出：直接触发导航条左上角返回按钮的 action */
static BOOL __attribute__((unused)) BTBInvokeBackButton(UIViewController *top) {
    if (!top) return NO;
    UIBarButtonItem *item = top.navigationItem.leftBarButtonItem;
    if (!item && top.navigationItem.leftBarButtonItems.count) {
        item = [top.navigationItem.leftBarButtonItems objectAtIndex:0];
    }
    id target = item.target;
    SEL action = item.action;
    if (!target || !action) return NO;
    @try {
        NSMethodSignature *sig = [target methodSignatureForSelector:action];
        if (!sig) return NO;
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = target;
        inv.selector = action;
        if (sig.numberOfArguments > 2) {
            UIBarButtonItem *a = item;
            [inv setArgument:&a atIndex:2];
        }
        [inv invoke];
        BTBLogAlways(@"[my] 右滑 → 触发宿主返回按钮 %@ - %@", NSStringFromClass([target class]), NSStringFromSelector(action));
        return YES;
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] 右滑：触发返回按钮异常 %@", e.reason);
        return NO;
    }
}

/* ---------- 自建跟手返回动画 ----------
 * 位移目标是**整个 nav.view**（宿主自绘导航条也在里面），整页含导航条 1:1 跟手，
 * 不会出现"内容在动、导航条不动"或"位移比手指宽"的错位。
 * 下层页面插到 nav.view 的父视图里、位于 nav.view 之下，并只用它的**快照**参与动画。 */
static __unsafe_unretained UINavigationController *gAniNav = nil;
static __unsafe_unretained UIViewController *gAniTop = nil;
static __unsafe_unretained UIViewController *gAniBelow = nil;
static __unsafe_unretained UIView *gAniTarget = nil;      /* nav.view */
static __unsafe_unretained UIView *gAniHost = nil;        /* nav.view.superview */
static __unsafe_unretained UIView *gAniShown = nil;       /* 参与动画的下层视图（快照或真实页面） */
static BOOL gAniOwnShown = NO;
static CGRect gAniBelowFrame = {0};
static BOOL gAniReady = NO;
static CGFloat gAniW = 375.0;
static CGFloat gAniDX = 0;
static CADisplayLink *gAniLink = nil;

@interface BTBMySwipeTicker : NSObject
- (void)tick:(CADisplayLink *)l;
@end
@implementation BTBMySwipeTicker
- (void)tick:(CADisplayLink *)l {
    if (!gAniReady || !gAniTarget) { [l invalidate]; gAniLink = nil; return; }
    @try {
        if (fabs(gAniTarget.transform.tx - gAniDX) > 0.4)
            gAniTarget.transform = CGAffineTransformMakeTranslation(gAniDX, 0);
        CGFloat bx = gAniDX * 0.28 - 0.28 * gAniW;
        if (gAniShown && fabs(gAniShown.transform.tx - bx) > 0.8)
            gAniShown.transform = CGAffineTransformMakeTranslation(bx, 0);
    } @catch (NSException *e) { }
}
@end

@interface BTBEdgeBackHandler : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UINavigationController *nav;
@property (nonatomic, weak) UINavigationController *pendingNav;
@property (nonatomic, assign) NSInteger pendingDepth;
@property (nonatomic, assign) CGFloat touchStartX;
@property (nonatomic, assign) BOOL verticalSession;
@end

@implementation BTBEdgeBackHandler

- (void)forceToRoot:(UINavigationController *)n {
    if (!n) return;
    if (n.viewControllers.count < 2) {
        BTBLogAlways(@"[my] 右滑：栈已回到根页（%lu）", (unsigned long)n.viewControllers.count);
        return;
    }
    UIViewController *root = n.viewControllers.firstObject;
    BTBLogAlways(@"[my] 右滑：pop 无效，强制回根页（%lu → 1）", (unsigned long)n.viewControllers.count);
    BTBMyLogNav(n, @"强制回根前");
    @try {
        [n setViewControllers:@[root] animated:NO];
        BTBLogAlways(@"[my] 右滑：强制回根后栈深=%lu", (unsigned long)n.viewControllers.count);
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] 右滑：强制回根抛异常 %@ %@", e.name, e.reason);
    }
}

static BOOL BTBMyBool(id obj, NSString *key) {
    @try {
        SEL sel = NSSelectorFromString(key);
        if (!obj || ![obj respondsToSelector:sel]) return NO;
        NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
        if (!sig || sig.methodReturnLength != sizeof(BOOL)) return NO;
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = obj; inv.selector = sel;
        [inv invoke];
        BOOL v = NO;
        [inv getReturnValue:&v];
        return v;
    } @catch (NSException *e) { return NO; }
}

static void BTBMySetBool(id obj, NSString *key, BOOL v) {
    @try {
        SEL sel = NSSelectorFromString(key);
        if (!obj || ![obj respondsToSelector:sel]) return;
        NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
        if (!sig || sig.numberOfArguments < 3) return;
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = obj; inv.selector = sel;
        [inv setArgument:&v atIndex:2];
        [inv invoke];
    } @catch (NSException *e) { }
}

/* 宿主的「全屏返回」是交互式转场：滑一半松手被取消后，它会把自己锁在
 * isPopping=YES / isPopAnimating=YES（或 customInteractiveTransition 不收尾）的状态里，
 * 之后 popViewControllerAnimated: 全部返回 nil —— 表现就是「欲情故纵一次就再也退不出去，
 * 但上下还能滑」。这里把这些残留标志清掉并让宿主重新评估滑动返回。 */
static BOOL BTBMyUnstickNavState(UINavigationController *n, NSString *why) {
    if (!n) return NO;
    BOOL popping = BTBMyBool(n, @"isPopping");
    BOOL animating = BTBMyBool(n, @"isPopAnimating");
    BOOL busy = (n.transitionCoordinator != nil) || BTBMyBool(n, @"isPushing");
    if (busy) return NO;                       /* 真在转场就别动 */
    if (!popping && !animating) return NO;
    BTBMySetBool(n, @"setIsPopping:", NO);
    BTBMySetBool(n, @"setIsPopAnimating:", NO);
    @try { if ([n respondsToSelector:NSSelectorFromString(@"setCustomInteractiveTransition:")])
        [n performSelector:NSSelectorFromString(@"setCustomInteractiveTransition:") withObject:nil]; } @catch (NSException *e) { }
    @try {
        if ([n respondsToSelector:NSSelectorFromString(@"resumePopGesture")])
            [n performSelector:NSSelectorFromString(@"resumePopGesture")];
        if ([n respondsToSelector:NSSelectorFromString(@"updateSlideBackState")])
            [n performSelector:NSSelectorFromString(@"updateSlideBackState")];
        if ([n respondsToSelector:NSSelectorFromString(@"configPopGesture")])
            [n performSelector:NSSelectorFromString(@"configPopGesture")];
    } @catch (NSException *e) { }
    /* 解卡后别把宿主的交互式手势一起放回来：它一被取消就又锁栈，我们只走非交互 pop */
    @try {
        UIGestureRecognizer *hg = nil;
        if ([n respondsToSelector:NSSelectorFromString(@"fullscreenPopGestureRecognizer")])
            hg = [n valueForKey:@"fullscreenPopGestureRecognizer"];
        if (hg && hg.enabled) hg.enabled = NO;
    } @catch (__unused NSException *e) {}

    static CFAbsoluteTime sLastLog = 0;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - sLastLog > 2.0 || animating) {
        sLastLog = now;
        BTBLogAlways(@"[my] 右滑解卡（%@）：清掉 isPopping=%d isPopAnimating=%d 并让宿主重新评估滑动返回",
                     why, (int)popping, (int)animating);
    }
    return YES;
}

static void BTBMyLogNav(UINavigationController *n, NSString *tag) {
    if (!n) { BTBLogAlways(@"[nav] %@：空", tag); return; }
    NSMutableArray *names = [NSMutableArray array];
    for (UIViewController *v in n.viewControllers) [names addObject:NSStringFromClass([v class])];
    UIViewController *top = n.topViewController;
    BTBLogAlways(@"[nav] %@：%@ 栈=[%@] 在窗口=%d 栈顶在窗口=%d 呈现中=%@ 父=%@",
                 tag, NSStringFromClass([n class]), [names componentsJoinedByString:@","],
                 n.view.window != nil, top.view.window != nil,
                 top.presentedViewController ? NSStringFromClass([top.presentedViewController class]) : @"-",
                 top.parentViewController ? NSStringFromClass([top.parentViewController class]) : @"-");
}

/* 宿主返回没生效（栈没变）就兜底 pop 一次 */

/* ---------- 自建跟手返回动画（不依赖 UIKit 交互式转场，不会有取消中间态） ---------- */
static void BTBMySwipeStopTicker(void);
static void BTBMySwipeStartTicker(void);

static void BTBMySwipeStopTicker(void) {
    if (gAniLink) { [gAniLink invalidate]; gAniLink = nil; }
}
static void BTBMySwipeStartTicker(void) {
    if (gAniLink) return;
    static BTBMySwipeTicker *tk = nil;
    if (!tk) tk = [BTBMySwipeTicker new];
    gAniLink = [CADisplayLink displayLinkWithTarget:tk selector:@selector(tick:)];
    [gAniLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

static void BTBMySwipeReset(void) {
    BTBMySwipeStopTicker();
    @try {
        if (gAniShown && gAniOwnShown) [gAniShown removeFromSuperview];
        if (gAniBelow && gAniOwnShown) {
            gAniBelow.view.transform = CGAffineTransformIdentity;
            gAniBelow.view.frame = gAniBelowFrame;
        }
        if (gAniTarget) gAniTarget.transform = CGAffineTransformIdentity;
    } @catch (NSException *e) { }
    gAniDX = 0;
    gAniNav = nil; gAniTop = nil; gAniBelow = nil;
    gAniTarget = nil; gAniHost = nil; gAniShown = nil;
    gAniReady = NO; gAniOwnShown = NO;
}

/* 准备：把下层页垫在 nav.view 下面（父视图里），并取它的快照参与动画 */
static BOOL BTBMySwipePrepare(UINavigationController *n) {
    if (!n || n.viewControllers.count < 2) return NO;
    if (gAniReady && gAniNav == n) return YES;
    if (gAniReady) BTBMySwipeReset();
    UIViewController *top = n.topViewController;
    UIViewController *below = n.viewControllers[n.viewControllers.count - 2];
    UIView *navView = n.view;
    UIView *host = navView.superview;
    if (!top || !below || top == below || !host || !navView.window) return NO;
    @try {
        [below loadViewIfNeeded];
        UIView *bv = below.view;
        if (!bv) return NO;
        gAniW = navView.bounds.size.width > 1 ? navView.bounds.size.width : 375.0;
        gAniNav = n; gAniTop = top; gAniBelow = below;
        gAniTarget = navView; gAniHost = host;
        gAniBelowFrame = bv.frame;

        NSUInteger idx = [host.subviews indexOfObject:navView];
        if (idx == NSNotFound) idx = host.subviews.count;
        if (bv.superview) [bv removeFromSuperview];
        bv.frame = navView.frame;
        [host insertSubview:bv atIndex:idx];
        [host layoutIfNeeded];
        UIView *snap = [bv snapshotViewAfterScreenUpdates:YES];
        if (snap) {
            snap.frame = bv.frame;
            [host insertSubview:snap aboveSubview:bv];
            [bv removeFromSuperview];                    /* 真实页面不参与动画，避免首帧掉帧 */
            bv.frame = gAniBelowFrame;
            gAniShown = snap;
        } else {
            gAniShown = bv;
        }
        gAniOwnShown = YES;
        if (gAniShown) gAniShown.transform = CGAffineTransformMakeTranslation(-0.28 * gAniW, 0);
        gAniReady = YES;
        BTBLogAlways(@"[my] 右滑：跟手层=%@(%.0fx%.0f) 下层=%@ 快照=%@ 手势视图=%@",
                     NSStringFromClass([navView class]), navView.bounds.size.width, navView.bounds.size.height,
                     NSStringFromClass([below class]), snap ? @"是" : @"否", NSStringFromClass([host class]));
        return YES;
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] 右滑动画准备异常 %@", e.reason);
        BTBMySwipeReset();
        return NO;
    }
}

static void BTBMySwipeApply(CGFloat dx) {
    if (!gAniReady || !gAniTarget) return;
    if (dx < 0) dx = 0;
    if (dx > gAniW) dx = gAniW;
    gAniDX = dx;
    BTBMySwipeStartTicker();
    @try {
        gAniTarget.transform = CGAffineTransformMakeTranslation(dx, 0);
        if (gAniShown) gAniShown.transform = CGAffineTransformMakeTranslation(dx * 0.28 - 0.28 * gAniW, 0);
    } @catch (NSException *e) { }
}

/* 完成：自己把整页滑出去，动画结束再 pop(NO)；全程没有交互式转场 */
static void BTBMySwipeCommit(UINavigationController *n, CGFloat dur, void (^done)(void)) {
    if (!gAniReady || gAniNav != n) { if (done) done(); return; }
    UIView *target = gAniTarget;
    UIView *shown = gAniShown;
    CGFloat w = gAniW;
    BTBMySwipeStopTicker();
    gAniDX = w;
    [UIView animateWithDuration:dur delay:0
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        @try {
            target.transform = CGAffineTransformMakeTranslation(w, 0);
            if (shown) shown.transform = CGAffineTransformIdentity;
        } @catch (NSException *e) { }
    } completion:^(BOOL finished) {
        @try {
            /* 不复位 target：页面留在屏外，复位会"弹回中间再被推走" */
            if (shown && gAniOwnShown) [shown removeFromSuperview];
            if (gAniBelow) { gAniBelow.view.transform = CGAffineTransformIdentity; gAniBelow.view.frame = gAniBelowFrame; }
        } @catch (NSException *e) { }
        gAniShown = nil; gAniOwnShown = NO;
        if (done) done();
    }];
}

static void BTBMySwipeRollback(void) {
    if (!gAniReady) return;
    BTBMySwipeStopTicker();
    gAniDX = 0;
    UIView *target = gAniTarget;
    UIView *shown = gAniShown;
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        @try {
            target.transform = CGAffineTransformIdentity;
            if (shown) shown.transform = CGAffineTransformMakeTranslation(-0.28 * gAniW, 0);
        } @catch (NSException *e) { }
    } completion:^(BOOL finished) { BTBMySwipeReset(); }];
}

- (void)verifyBack:(id)unused {
    UINavigationController *n = self.pendingNav;
    if (!n) return;
    if ((NSInteger)n.viewControllers.count < self.pendingDepth) return;   /* 宿主自己走了 */
    if (n.transitionCoordinator) return;
    BTBLogAlways(@"[my] 右滑：宿主返回没生效，兜底 pop（栈深=%lu）", (unsigned long)n.viewControllers.count);
    BTBMyLogNav(n, @"兜底前");
    BTBLogAlways(@"[my] 右滑：宿主状态 isPushing=%d isPopping=%d isPopAnimating=%d transition=%d",
                 (int)BTBMyBool(n, @"isPushing"), (int)BTBMyBool(n, @"isPopping"),
                 (int)BTBMyBool(n, @"isPopAnimating"), n.transitionCoordinator != nil);
    @try {
        id popped = [n popViewControllerAnimated:YES];
        BTBLogAlways(@"[my] 右滑：pop 返回 %@，栈深=%lu",
                     popped ? NSStringFromClass([popped class]) : @"nil", (unsigned long)n.viewControllers.count);
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] 右滑：pop 抛异常 %@ %@", e.name, e.reason);
    }
    /* pop 还是没动栈 → 直接把这摞栈压回根页（对用户就是“退回上一屏”） */
    [self performSelector:@selector(forceToRoot:) withObject:n afterDelay:0.35];
}
/* 手势装在那个 nav 的 UILayoutContainerView 上，它的 nextResponder 就是那个 UINavigationController —— 
 * 这比从 keyWindow 一路找栈顶可靠得多（贴吧有多个并行导航栈，找错的栈 pop 了等于没反应）。 */
- (UINavigationController *)navOfGesture:(UIGestureRecognizer *)g {
    UIResponder *r = g.view.nextResponder;
    int guard = 0;
    while (r && guard++ < 6) {
        if ([r isKindOfClass:[UINavigationController class]]) return (UINavigationController *)r;
        if ([r isKindOfClass:[UIViewController class]]) {
            UINavigationController *n = ((UIViewController *)r).navigationController;
            if (n) return n;
        }
        r = r.nextResponder;
    }
    return nil;
}

- (UINavigationController *)currentNav {
    UIViewController *top = BTBTopMostVC();
    UINavigationController *n = top.navigationController;
    if (!n && [top isKindOfClass:[UINavigationController class]]) n = (UINavigationController *)top;
    return n;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    UINavigationController *n = [self navOfGesture:g] ?: [self currentNav];
    if (!n) {
        BTBLogAlways(@"[my] 右滑：当前没有导航栈，忽略");
        return NO;
    }
    if (n.viewControllers.count < 2) {
        BTBLogAlways(@"[my] 右滑：栈深 %lu，没有上一页", (unsigned long)n.viewControllers.count);
        return NO;
    }
    /* 注意：不要在 shouldBegin 里用 translation 做阈值 —— 边缘手势被问到 shouldBegin 时
     * translation 往往还是 0，一条都会失败（1.8.2 实测：收到触摸 10 次，0 次进入 Began）。
     * 方向判定放到 Began / Ended 里做。 */
    if (![g isKindOfClass:[UIScreenEdgePanGestureRecognizer class]] && self.touchStartX > 28.0) return NO;   /* 兜底 pan：只认靠左缘起手 */
    if (n.transitionCoordinator) {
        BTBLogAlways(@"[my] 右滑：被转场挡住（transitionCoordinator 还在 → 上一段转场没收尾）");
        /* 卡住就自愈：0.8s 后仍然有转场挂者，说明真的死锁了，硬复位到根页（不动画，不会再产生转场） */
        [n performSelector:NSSelectorFromString(@"btb_unstickNav") withObject:nil afterDelay:0.8];
        return NO;
    }
    BTBMyUnstickNavState(n, @"尝试右滑");              /* 用户一动手就先清残留，别让他等 */
    BTBLogAlways(@"[my] 右滑：shouldBegin 通过（%@ 栈深=%lu）", NSStringFromClass([g class]), (unsigned long)n.viewControllers.count);
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t {
    static int sProbe = 0;
    CGPoint p = [t locationInView:g.view];
    if (![g isKindOfClass:[UIScreenEdgePanGestureRecognizer class]]) self.touchStartX = p.x;
    if (sProbe < 12 && p.x < 60) {
        sProbe++;
        BTBLogAlways(@"[my] 右滑：收到左缘触摸 x=%.0f view=%@", p.x, NSStringFromClass([g.view class]));
    }
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}
- (void)handleEdgePan:(UIScreenEdgePanGestureRecognizer *)g {
    UIGestureRecognizerState st = g.state;
    if (st == UIGestureRecognizerStateBegan) {
        CGPoint t0 = [g translationInView:(g.view.window ?: g.view)];
        self.verticalSession = (fabs(t0.y) > fabs(t0.x) * 1.6);
        UINavigationController *bn = [self navOfGesture:g] ?: [self currentNav];
        BTBMyUnstickNavState(bn, @"手势开始");
        BTBMyLogNav(bn, @"手势开始");
        BOOL prep = (!self.verticalSession && bn && bn.viewControllers.count >= 2) ? BTBMySwipePrepare(bn) : NO;
        BTBLogAlways(@"[my] 右滑：手势开始（%@ dx=%.0f dy=%.0f 竖向=%@ 跟手=%@）",
                     NSStringFromClass([g class]), t0.x, t0.y,
                     self.verticalSession ? @"是" : @"否", prep ? @"就绪" : @"无");
        return;
    }
    if (st == UIGestureRecognizerStateChanged) {
        if (self.verticalSession) return;
        UINavigationController *cn = gAniReady ? gAniNav : ([self navOfGesture:g] ?: [self currentNav]);
        if (!cn || cn.viewControllers.count < 2) return;
        if (!gAniReady || gAniNav != cn) {
            if (!BTBMySwipePrepare(cn)) return;
            BTBLogAlways(@"[my] 右滑：跟手延迟就绪（%@）", NSStringFromClass([cn class]));
        }
        static int sTrack = 0;
        sTrack++;
        CGFloat ddx = [g translationInView:(g.view.window ?: g.view)].x;
        BTBMySwipeApply(ddx);
        if (sTrack % 8 == 1 || ddx > 200)
            BTBLogAlways(@"[my] 右滑跟踪 dx=%.0f 贴上=%.0f 跟手层=%@",
                         ddx, gAniTarget ? gAniTarget.transform.tx : -1,
                         gAniTarget ? NSStringFromClass([gAniTarget class]) : @"-");
        return;
    }
    if (st == UIGestureRecognizerStateCancelled || st == UIGestureRecognizerStateFailed) {
        BTBMySwipeRollback();
        return;
    }
    if (st != UIGestureRecognizerStateEnded) return;
    if (self.verticalSession) { BTBMySwipeRollback(); return; }
    UINavigationController *n = [self navOfGesture:g] ?: [self currentNav];
    if (!n || n.viewControllers.count < 2) { BTBMySwipeRollback(); return; }
    CGPoint t = [g translationInView:(g.view.window ?: g.view)];
    CGPoint v = [g velocityInView:(g.view.window ?: g.view)];
    CGFloat w = n.view.bounds.size.width > 1 ? n.view.bounds.size.width : 375.0;
    BOOL complete = (t.x > w * 0.33) || (v.x > 500.0 && t.x > 30.0);
    BTBLogAlways(@"[my] 右滑：松手 dx=%.0f vx=%.0f 判=%@", t.x, v.x, complete ? @"通过" : @"回弹");

    static CFAbsoluteTime gLastPop = 0;
    static __unsafe_unretained UINavigationController *gLastNav = nil;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (n == gLastNav && now - gLastPop < 0.25) {
        BTBLogAlways(@"[my] 右滑：0.25s 内重复触发，忽略");
        BTBMySwipeRollback();
        return;
    }
    if (!complete) { BTBMySwipeRollback(); return; }

    gLastPop = now; gLastNav = n;
    self.pendingDepth = (NSInteger)n.viewControllers.count;
    self.pendingNav = n;
    BTBMyUnstickNavState(n, @"pop 前");

    UIViewController *top = n.topViewController;
    BOOL hostBack = NO;
    SEL backSel = NULL;
    if ([top respondsToSelector:NSSelectorFromString(@"navigationViewDidClickBackButton:")]) {
        hostBack = YES; backSel = NSSelectorFromString(@"navigationViewDidClickBackButton:");
    } else if ([top respondsToSelector:NSSelectorFromString(@"onBack")]) {
        hostBack = YES; backSel = NSSelectorFromString(@"onBack");
    }

    /* 先自己滑出去（这就是动画），动画结束后再让宿主/系统完成 pop(NO) */
    __unsafe_unretained id selfRef = self;
    __unsafe_unretained UIView *tgt = gAniTarget ?: n.topViewController.view;
    NSUInteger depthBefore = n.viewControllers.count;
    /* 时长跟着手指速度走：剩下的距离 / 当前速度，避免"起步快、到中间突然变慢" */
    CGFloat remain = w - t.x;
    if (remain < 1) remain = 1;
    CGFloat speed = fabs(v.x) > 700 ? fabs(v.x) : 900;
    CGFloat dur = remain / speed;
    if (dur < 0.10) dur = 0.10;
    if (dur > 0.30) dur = 0.30;
    BTBMySwipeCommit(n, dur, ^{
        NSUInteger before = n.viewControllers.count;
        /* 一律由自己做「非交互 pop」：宿主的返回会自己播一次转场动画，
         * 那正是"又退一次"的来源，所以宿主返回只作为兜底，绝不先调。 */
        if (n.viewControllers.count >= 2) {
            @try {
                id popped = [n popViewControllerAnimated:NO];
                BTBLogAlways(@"[my] 右滑：非交互 pop 完成 %@（%lu → %lu dur=%.2f）",
                             popped ? NSStringFromClass([popped class]) : @"nil",
                             (unsigned long)before, (unsigned long)n.viewControllers.count, dur);
            } @catch (NSException *e) {
                BTBLogAlways(@"[my] 右滑：pop 异常 %@", e.reason);
            }
        }
        /* pop 已落地，复位没人看得见；UINavigationTransitionView 会被下一页面复用，绝不能留位移 */
        if (tgt) tgt.transform = CGAffineTransformIdentity;
        top.view.transform = CGAffineTransformIdentity;

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            /* 宿主拦住了 pop（栈没动）才轮到它自己的返回，且必须把动画全关掉 */
            if (n.viewControllers.count == before && n.viewControllers.count >= 2) {
                if (hostBack) {
                    BTBLogAlways(@"[my] 右滑：宿主拦住 pop → 兜底调 %@（%@）", NSStringFromSelector(backSel), NSStringFromClass(top.class));
                    BOOL anims = [UIView areAnimationsEnabled];
                    [UIView setAnimationsEnabled:NO];
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    [CATransaction setAnimationDuration:0];
                    @try { ((void (*)(id, SEL, id))objc_msgSend)(top, backSel, nil); } @catch (NSException *e) { }
                    [CATransaction commit];
                    [UIView setAnimationsEnabled:anims];
                }
                if (n.viewControllers.count == before) {
                    @try { [n popToRootViewControllerAnimated:NO]; } @catch (NSException *e) { }
                    BTBLogAlways(@"[my] 右滑：仍卡住，压回根页（栈深=%lu）", (unsigned long)n.viewControllers.count);
                }
            } else {
                BTBLogAlways(@"[my] 右滑：已完成返回（%lu → %lu）", (unsigned long)depthBefore, (unsigned long)n.viewControllers.count);
            }
            [selfRef performSelector:@selector(verifyBack:) withObject:nil afterDelay:0.6];
        });
    });
}
@end

static char kBTBEdgeBackKey;
static char kBTBEdgePanKey;

static UIGestureRecognizer *gBTBEdgeGesture = nil;      /* 全局左缘手势 */
static UIGestureRecognizer *gBTBEdgePan2 = nil;         /* 兜底：靠左缘起手的普通 pan */
static BTBEdgeBackHandler *gBTBEdgeHandler = nil;

/* 1.8.2：删掉「让所有 UIScrollView 的 pan 等左缘手势先失败」这段。
 * 它对整窗最多 1500 个 scrollView 做 requireGestureRecognizerToFail，
 * 每进一个页面就更一次图，UIKit 会因此互相等待 —— 表现就是手势彻底收不到触摸、
 * 页面像锁死一样。屏幕边缘手势本身在边缘区域就有优先级，不需要这种手术。 */
static void BTBBindEdgePan(UIGestureRecognizer *edge) { (void)edge; }

static void BTBInstallEdgeBackGlobal(UIWindow *window) {
    if (!window) return;
    /* 已有手势但被摘掉（宿主重建视图）→ 重新挂到当前根视图上 */
    if (gBTBEdgeGesture) {
        if (gBTBEdgeGesture.view == nil) {
            UIView *host = window.rootViewController.view ?: window;
            [host addGestureRecognizer:gBTBEdgeGesture];
            if (gBTBEdgePan2 && gBTBEdgePan2.view == nil) [host addGestureRecognizer:gBTBEdgePan2];
            BTBLogAlways(@"[my] 右滑：手势被摘掉，已重新挂到 %@", NSStringFromClass([host class]));
            BTBBindEdgePan(gBTBEdgeGesture);
        }
        return;
    }
    BTBEdgeBackHandler *h = [[BTBEdgeBackHandler alloc] init];
    UIScreenEdgePanGestureRecognizer *p =
        [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:h action:@selector(handleEdgePan:)];
    p.edges = UIRectEdgeLeft;
    p.delegate = h;
    p.maximumNumberOfTouches = 1;
    p.cancelsTouchesInView = NO;
    p.delaysTouchesBegan = NO;
    /* 注意：不要挂到 UIWindow 上 —— 窗口上有系统的手势闸门（_UISystemGestureGate），
     * 屏幕边缘手势挂在 window 上收不到触摸（1.8.0 实测一条手势日志都没有）。
     * 挂到根视图控制器的 view 上才稳定，而且它不会被导航栈重建带走。 */
    UIView *host = window.rootViewController.view ?: window;
    [host addGestureRecognizer:p];
    /* 兜底手势：边缘手势万一系统不放行，普通 pan 只在离左缘 ≤28pt 起手时接管 */
    BTBEdgeBackHandler *h2 = [[BTBEdgeBackHandler alloc] init];
    UIPanGestureRecognizer *p2 = [[UIPanGestureRecognizer alloc] initWithTarget:h2 action:@selector(handleEdgePan:)];
    p2.delegate = h2;
    p2.maximumNumberOfTouches = 1;
    p2.cancelsTouchesInView = NO;
    p2.delaysTouchesBegan = NO;
    [host addGestureRecognizer:p2];
    gBTBEdgePan2 = p2;
    gBTBEdgeHandler = h;
    gBTBEdgeGesture = p;
    BTBLogAlways(@"[my] 右滑：自建左缘手势已装到 %@（%.0fx%.0f）",
                 NSStringFromClass([host class]), host.bounds.size.width, host.bounds.size.height);
    BTBBindEdgePan(p);
}

/* 宿主 TBCNavigationController 自带一整套全屏返回手势（fullscreenPopGestureRecognizer /
 * handlePopGesture: / checkIfTopControllerSupportSlideBack / configPopGesture / resumePopGesture），
 * 而且它重写过 popViewControllerAnimated:（我们直接调会返回 nil、栈不动）。
 * 所以：只要这摞栈自带全屏返回手势，就把我们自己的两个手势关掉、把宿主的手势恢复，交给宿主自己做。
 * 我们的手势只在宿主没这套实现时才上场。 */
static BOOL BTBHandOverToHostGesture(UINavigationController *nav) {
    if (!nav) return NO;
    SEL sel = NSSelectorFromString(@"fullscreenPopGestureRecognizer");
    if (![nav respondsToSelector:sel]) return NO;
    UIGestureRecognizer *host = nil;
    @try { host = [nav performSelector:sel]; } @catch (NSException *e) { return NO; }
    if (![host isKindOfClass:[UIGestureRecognizer class]]) return NO;

    /* 宿主自己会因为「这一页不支持滑动返回」把它的手势 enabled=0（实测 TBCRebornPersonalTabController 就是这样），
     * 那种情况必须由我们上场，否则两边都没人管，右滑彻底没反应。 */
    /* 关键取舍：宿主的全屏返回是**交互式转场**，手指滑一半松手被取消后，
     * 它会把导航栈留在 isPopping=YES 之类的中间态 —— 之后 pop 全部返回 nil，
     * 页面「能上下滑、退不出去」，只能杀进程（真机实测就是这样）。
     * 所以把宿主这个手势关掉，改由我们的边缘手势 + 非交互 pop：
     * 我们的手势只会「松手即整页滑走」，不会产生取消一半的中间态，从根上没有这个坑。 */
    host.enabled = NO;
    if (gBTBEdgeGesture) gBTBEdgeGesture.enabled = YES;
    if (gBTBEdgePan2) gBTBEdgePan2.enabled = YES;
    @try {
        /* 只关不开：configPopGesture / resumePopGesture 会把它重新打开 */
        if ([nav respondsToSelector:NSSelectorFromString(@"disablePopGesture")])
            [nav performSelector:NSSelectorFromString(@"disablePopGesture")];
    } @catch (NSException *e) { }
    host.enabled = NO;
    static __unsafe_unretained UINavigationController *sLogged = nil;
    if (sLogged != nav) {
        sLogged = nav;
        BTBLogAlways(@"[my] 右滑：关掉宿主交互式返回手势 %@（它滑一半取消会锁死导航栈），改由我们的边缘手势 + 非交互 pop",
                     NSStringFromClass([host class]));
    }
    return YES;
}

static void BTBInstallEdgeBack(UINavigationController *nav) {
    if (!nav) return;
    BTBHandOverToHostGesture(nav);        /* 先关掉宿主那条交互式手势（不再早退） */
    if (gBTBEdgeGesture && nav.view.window && gBTBEdgeGesture.view != nav.view) {
        UIView *old = gBTBEdgeGesture.view;
        if (old) {
            [old removeGestureRecognizer:gBTBEdgeGesture];
            if (gBTBEdgePan2) [old removeGestureRecognizer:gBTBEdgePan2];
        }
        [nav.view addGestureRecognizer:gBTBEdgeGesture];
        if (gBTBEdgePan2) [nav.view addGestureRecognizer:gBTBEdgePan2];
        BTBLogAlways(@"[my] 右滑：手势搬到 %@ 的 view（1.7.8 实测这条路径能收到触摸）",
                     NSStringFromClass([nav class]));
        BTBBindEdgePan(gBTBEdgeGesture);
    }
    if (!gBTBEdgeGesture) {
        UIWindow *w = nav.view.window;
        if (!w) w = [UIApplication sharedApplication].keyWindow;
        if (w) BTBInstallEdgeBackGlobal(w);
    }
    if (gBTBEdgeGesture) gBTBEdgeGesture.enabled = YES;
    if (gBTBEdgePan2) gBTBEdgePan2.enabled = YES;
    UIGestureRecognizer *sys = nav.interactivePopGestureRecognizer;
    if (sys && sys.enabled) {
        sys.enabled = NO;
        BTBLogAlways(@"[my] 右滑：关掉 %@ 的系统 interactivePop（它中途取消会锁死整条栈）",
                     NSStringFromClass([nav class]));
    }
}

static void BTBMyEnableSwipeBack(UINavigationController *nav) {
    BTBInstallEdgeBack(nav);
}

static void BTBMyPush(UIViewController *vc) {
    UIViewController *top = BTBTopMostVC();
    UINavigationController *nav = top.navigationController;
    if (!nav && [top isKindOfClass:[UINavigationController class]]) nav = (UINavigationController *)top;
    if (nav) {
        @try { vc.hidesBottomBarWhenPushed = YES; } @catch (NSException *e) { }
        [nav pushViewController:vc animated:YES];
        BTBMyEnableSwipeBack(nav);
        [nav performSelector:NSSelectorFromString(@"btb_reenableSwipe:") withObject:nil afterDelay:0.7];
    } else {
        vc.modalPresentationStyle = UIModalPresentationFullScreen;
        [top presentViewController:vc animated:YES completion:nil];
    }
}

/* 每个页面出现时再确认一次（宿主新起的 nav 也要装上自建手势） */
@interface UINavigationController (BTBMySwipe)
@end
@implementation UINavigationController (BTBMySwipe)
- (void)btb_edge_pushViewController:(UIViewController *)vc animated:(BOOL)animated { }
- (void)btb_reenableSwipe:(id)unused {
    BTBInstallEdgeBack(self);
}

/* 死锁自愈：转场协调器挂着超过 0.8s 就硬复位到根页（animated:NO，不再产生新的转场） */
- (void)btb_unstickNav {
    if (!self.transitionCoordinator) return;
    UIViewController *root = self.viewControllers.firstObject;
    if (!root) return;
    BTBLogAlways(@"[my] 右滑：转场死锁 → 硬复位导航栈（栈深=%lu，只留根页）",
                 (unsigned long)self.viewControllers.count);
    @try { [self setViewControllers:@[ root ] animated:NO]; } @catch (NSException *e) {
        BTBLogAlways(@"[my] 硬复位异常：%@", e.reason);
    }
    self.interactivePopGestureRecognizer.enabled = NO;
}
@end

/* 关注/粉丝页的「已关注」是**两层字**：一层灰、一层蓝，位置只差半个字（截图放大一目了然）。
 * 宿主在 cell 刷新/复用时会在按钮背后多留一个标签。这里把「同文本且位置重叠」的归成一组，
 * 每组只留一个，优先留蓝色那层（按钮自己的 titleLabel），把灰的那层隐掉。 */
static CGFloat BTBMyBlueScore(UIView *v) {
    UIColor *c = nil;
    if ([v isKindOfClass:[UILabel class]]) c = ((UILabel *)v).textColor;
    else if ([v isKindOfClass:[UIButton class]]) {
        @try { c = [(UIButton *)v titleColorForState:UIControlStateNormal]; } @catch (NSException *e) { }
    }
    if (!c) return 0.5;
    CGFloat r = 0, g = 0, bl = 0, al = 0;
    if (![c getRed:&r green:&g blue:&bl alpha:&al]) {
        CGColorRef cg = c.CGColor;
        const CGFloat *comp = cg ? CGColorGetComponents(cg) : NULL;
        if (!comp) return 0.5;
        if (CGColorGetNumberOfComponents(cg) >= 3) { r = comp[0]; g = comp[1]; bl = comp[2]; }
        else { r = g = bl = comp[0]; }
    }
    return bl - r;
}

static NSString *BTBMyTextOfView(UIView *v) {
    NSString *t = nil;
    if ([v isKindOfClass:[UILabel class]]) t = ((UILabel *)v).text;
    else if ([v isKindOfClass:[UIButton class]]) {
        @try { t = [(UIButton *)v titleForState:UIControlStateNormal]; } @catch (NSException *e) { }
    }
    return [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static UIView *BTBMyCellAncestor(UIView *v) {
    UIView *p = v;
    int g = 0;
    while (p && g++ < 10) {
        if ([NSStringFromClass([p class]) rangeOfString:@"Cell" options:NSCaseInsensitiveSearch].location != NSNotFound) return p;
        p = p.superview;
    }
    return nil;
}

static void BTBMyDedupeLabels(UIView *root) {
    if (!root) return;
    NSMutableArray *cands = [NSMutableArray array];
    NSMutableArray *stack = [NSMutableArray arrayWithObject:root];
    int guard = 0;
    while (stack.count && guard++ < 4000) {
        UIView *v = [stack lastObject];
        [stack removeLastObject];
        if ([v isKindOfClass:[UILabel class]] || [v isKindOfClass:[UIButton class]]) [cands addObject:v];
        for (UIView *s in v.subviews) [stack addObject:s];
    }

    /* 一次性把候选写进日志：下次真有重影，看这行就知道是哪两个对象 */
    {
        NSMutableArray *dump = [NSMutableArray array];
        for (UIView *v in cands) {
            NSString *t = BTBMyTextOfView(v);
            if (!t.length) continue;
            CGRect f = [v convertRect:v.bounds toView:root];
            if (f.size.width < 6 || f.size.height < 6) continue;
            [dump addObject:[NSString stringWithFormat:@"%@「%@」%.0f,%.0f %.0fx%.0f hid=%d a=%.2f",
                             NSStringFromClass([v class]), t,
                             f.origin.x, f.origin.y, f.size.width, f.size.height,
                             (int)v.hidden, (double)v.alpha]];
            if (dump.count >= 12) break;
        }
        if (dump.count) BTBLogAlways(@"[my] 去重候选：%@", [dump componentsJoinedByString:@" ｜ "]);
    }

    #define BTB_MY_IS_CONTROL_TEXT(x) \
        (([x isKindOfClass:[UIButton class]]) || \
         ([x isKindOfClass:[UILabel class]] && [((UIView *)x).superview isKindOfClass:[UIControl class]]))

    NSMutableArray *kept = [NSMutableArray array];
    NSInteger hidden = 0;
    for (UIView *v in cands) {
        if (v.hidden || v.alpha < 0.05) continue;
        NSString *t = BTBMyTextOfView(v);
        if (!t.length) continue;
        CGRect f = [v convertRect:v.bounds toView:root];
        if (f.size.width < 6 || f.size.height < 6) continue;

        UIView *cellV = BTBMyCellAncestor(v);
        UIView *same = nil;
        for (UIView *k in kept) {
            NSString *kt = BTBMyTextOfView(k);
            if (!kt.length || ![kt isEqualToString:t]) continue;
            UIView *cellK = BTBMyCellAncestor(k);
            BOOL sameCell = (cellV && cellV == cellK);
            CGRect kf = [k convertRect:k.bounds toView:root];
            BOOL overlap = CGRectIntersectsRect(kf, f) &&
                           CGRectIntersection(kf, f).size.width >= MIN(kf.size.width, f.size.width) * 0.3;
            BOOL sameParent = (k.superview && k.superview == v.superview);
            if (!sameCell && !overlap && !sameParent) continue;
            same = k;
            break;
        }
        if (!same) { [kept addObject:v]; continue; }
        if (BTB_MY_IS_CONTROL_TEXT(v) && !BTB_MY_IS_CONTROL_TEXT(same)) same.hidden = YES, same.alpha = 0.0, [kept removeObjectIdenticalTo:same], [kept addObject:v], hidden++;
        else if (!BTB_MY_IS_CONTROL_TEXT(v) && BTB_MY_IS_CONTROL_TEXT(same)) v.hidden = YES, v.alpha = 0.0, hidden++;
        else if (!BTB_MY_IS_CONTROL_TEXT(v) && !BTB_MY_IS_CONTROL_TEXT(same)) {
            UIView *keep = (BTBMyBlueScore(v) > BTBMyBlueScore(same) + 0.05) ? v : same;
            UIView *drop = (keep == v) ? same : v;
            drop.hidden = YES;
            drop.alpha = 0.0;
            if (drop == same) { [kept removeObjectIdenticalTo:same]; [kept addObject:keep]; }
            hidden++;
        }
        /* 双方都是控件的字：不动 */
    }
    #undef BTB_MY_IS_CONTROL_TEXT
    if (hidden) BTBLogAlways(@"[my] 去重：隐藏 %ld 个重复文案标签（%@）", (long)hidden, NSStringFromClass([root class]));
}

static BOOL BTBMyOpenClass(NSString *clsName, NSString *initSel) {
    Class c = NSClassFromString(clsName);
    if (!c) return NO;
    id vc = nil;
    if (initSel.length) vc = BTBCall0([c alloc], initSel);
    if (!vc) vc = BTBCall0([c alloc], @"init");
    if (!vc) return NO;
    BTBLogAlways(@"[my] 类兜底打开 %@", clsName);
    BTBMyPush(vc);
    return YES;
}

#pragma mark - 入口点击（只用原生 VC 类）

/* 1.6.0 用 TBCFlutterRouter -open: 传 kNativePageKey*，真机开出来的是 FLBFlutterViewContainer（空 Flutter 容器），
 * 所以路由这条路作废：入口一律直接 alloc 原生 VC。 */
/* 登录用户的昵称（只读登录模型，不触发统计解析） */
static NSString *BTBMyCurrentNickname(void) {
    Class c = NSClassFromString(@"SAPIMainManager");
    id mgr = c ? BTBCall0([c class], @"sharedManager") : nil;
    id model = BTBCall0(mgr, @"currentLoginModel");
    NSString *n = BTBCall0(model, @"displayname");
    if (![n isKindOfClass:[NSString class]] || !n.length) n = BTBCall0(model, @"uname");
    return [n isKindOfClass:[NSString class]] ? n : nil;
}

static void BTBMyClassFallback(BTBMyEntryKind kind, NSString *uid) {
    if (kind == BTBMyEntryPost) {
        /* 「我的帖子」二级页 = 宿主自己的 TBCMyPostAndReplyViewController（主贴/回贴 分段 + 右上删除），
           就是用户在截图里看到的那一页。1.7.5 之前误接到个人页分页容器的「贴子」页，内容对不上。 */
        Class mp = NSClassFromString(@"TBCMyPostAndReplyViewController");
        if (mp) {
            id vc = BTBCall0([mp alloc], @"init");
            if (vc) {
                if (uid.length) BTBCallVoid1(vc, @"setUserID:", uid);
                NSString *nick = BTBMyCurrentNickname();
                if (nick.length) BTBCallVoid1(vc, @"setUserName:", nick);
                BTBLogAlways(@"[my] 入口 帖子 → TBCMyPostAndReplyViewController（我的帖子）uid=%@ 昵称=%@", uid, nick);
                BTBMyPush(vc);
                return;
            }
        }
        /* 兜底：个人页分页容器的「贴子」页（容器负责 canScroll / 上下拉 / 点击回调） */
        if (NSClassFromString(@"TBCRebornPersonalTabController")) {
            BTBLogAlways(@"[my] 入口 帖子 → 个人页分页容器(帖子页)");
            BTBMyOpenProfileTab(uid, 2);
            return;
        }
        Class c = NSClassFromString(@"TBCRebornPersonalPostViewController");
        id vc = c ? BTBCallIN2([c alloc], @"initWithUserID:isHost:", (uid.length ? uid : @""), NO) : nil;
        if (vc) { BTBLogAlways(@"[my] 入口 帖子 → RebornPersonalPost"); BTBMyPush(vc); return; }
        if (BTBMyOpenClass(@"TBCMyPostAndReplyViewController", nil)) return;
    } else if (kind == BTBMyEntryFavorite) {
        /* marks=收藏（TBCPersonMarksViewController 有 marksModel / updateMarks / favoritePostId 全套收藏列表逻辑）。
           TBCFavoriteForumViewController 是吧广场、TBCFavoriteForumCategoryTabViewController 是分类信息流，都不是收藏。 */
        if (BTBMyOpenClass(@"TBCPersonMarksViewController", nil)) return;
        if (BTBMyOpenClass(@"TBCFavoriteForumCategoryTabViewController", nil)) return;
    } else {
        if (BTBMyOpenClass(@"TBCUserHistoryViewController", nil)) return;
    }
    BTBLogAlways(@"[my] 入口 %ld 所有候选都不可用", (long)kind);
}

static void BTBMyOpenEntry(BTBMyEntryKind kind, NSString *uid, UIView *from) {
    @try {
        BTBMyClassFallback(kind, uid);
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] 入口异常：%@", e.reason);
    }
}

/* 个人主页 / 我的帖子：宿主真正的容器是 TBCRebornPersonalTabController（头部 + 分页：
   主页 feed / 时间线 / 帖子，自己管滚动与点击回调）。单推子页会「显示正常但滑不动、点不开」。 */
static void BTBMyOpenProfileTab(NSString *uid, NSInteger tabIndex) {
    NSString *u = uid.length ? uid : @"";
    Class c = NSClassFromString(@"TBCRebornPersonalTabController");
    id vc = nil;
    if (c) {
        vc = BTBCall0([c alloc], @"init");
        if (vc) {
            BTBCallVoid1(vc, @"setUserID:", u);
            BTBCallBool1(vc, @"setIsHost:", YES);
            BTBCallInt1(vc, @"setCurrentTabIndex:", tabIndex);
            UIViewController *top = BTBTopMostVC();
            if (top.navigationController) BTBCallVoid1(vc, @"setNavigationVC:", top.navigationController);
        }
    }
    if (!vc) {
        Class h = NSClassFromString(@"TBCRebornPersonalHomeViewController");
        vc = h ? BTBCallIN2([h alloc], @"initWithUserID:isHost:", u, YES) : nil;
        if (vc) BTBLogAlways(@"[my] 分页容器缺失，退主页单页");
    }
    if (!vc) { BTBLogAlways(@"[my] 个人主页打不开"); return; }
    BTBLogAlways(@"[my] 打开个人页容器 tab=%ld uid=%@", (long)tabIndex, u);
    BTBMyPush(vc);
    if (tabIndex > 0) {
        /* 分页控件建好后再校正一次到指定页（有些版本 viewDidLoad 里会重置 currentTabIndex） */
        [vc performSelector:NSSelectorFromString(@"btbJumpToTab:") withObject:@(tabIndex) afterDelay:0.6];
    }
}

/* 关注/粉丝 → TBCPersonAttentionViewController initWithUserID:userSex:type:（type 0=关注 1=粉丝）
   吧 → TBCPersonFavouriteBarsViewController initWithNibName:bundle:userId:userSex:showCommonTab: */
static void BTBMyOpenStats(BTBMyStatKind kind, NSString *uid) {
    NSString *u = uid.length ? uid : @"";
    if (kind == BTBMyStatForum) {
        Class c = NSClassFromString(@"TBCPersonFavouriteBarsViewController");
        SEL sel = NSSelectorFromString(@"initWithNibName:bundle:userId:userSex:showCommonTab:");
        if (c && [c instancesRespondToSelector:sel]) {
            NSMethodSignature *sig = [c instanceMethodSignatureForSelector:sel];
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
            id obj = [c alloc], a1 = nil, a2 = nil, a3 = u;
            NSInteger sex = 0; BOOL common = YES;
            inv.target = obj; inv.selector = sel;
            [inv setArgument:&a1 atIndex:2];
            [inv setArgument:&a2 atIndex:3];
            [inv setArgument:&a3 atIndex:4];
            [inv setArgument:&sex atIndex:5];
            [inv setArgument:&common atIndex:6];
            [inv invoke];
            void *ret = NULL; [inv getReturnValue:&ret];
            id out = (__bridge id)ret;
            if (out) {
                BTBLogAlways(@"[my] 点击 吧 → 吧列表 %@", NSStringFromClass([out class]));
                BTBMyPush(out);
                [out performSelector:NSSelectorFromString(@"btb_dedupeNow") withObject:nil afterDelay:0.6];
                [out performSelector:NSSelectorFromString(@"btb_dedupeNow") withObject:nil afterDelay:1.5];
                return;
            }
        }
        BTBLogAlways(@"[my] 吧列表页打不开");
        return;
    }
    Class c = NSClassFromString(@"TBCPersonAttentionViewController");
    SEL sel = NSSelectorFromString(@"initWithUserID:userSex:type:");
    if (c && [c instancesRespondToSelector:sel]) {
        NSMethodSignature *sig = [c instanceMethodSignatureForSelector:sel];
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        id obj = [c alloc], a1 = u;
        NSInteger sex = 0;
        NSInteger fansType = BTBMyAttentionFansType();
        NSInteger type = (kind == BTBMyStatFans) ? fansType : (1 - fansType);
        inv.target = obj; inv.selector = sel;
        [inv setArgument:&a1 atIndex:2];
        [inv setArgument:&sex atIndex:3];
        [inv setArgument:&type atIndex:4];
        [inv invoke];
        void *ret = NULL; [inv getReturnValue:&ret];
        id out = (__bridge id)ret;
        if (out) {
            objc_setAssociatedObject(out, &kBTBConcernPageKey,
                                     @((kind == BTBMyStatFans) ? 0 : 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            BTBLogAlways(@"[my] 点击 %@ → %@(type=%ld)",
                         kind == BTBMyStatFans ? @"粉丝" : @"关注",
                         NSStringFromClass([out class]), (long)type);
            BTBMyPush(out);
            [out performSelector:NSSelectorFromString(@"btb_dumpTreeNow") withObject:nil afterDelay:1.2];
            /* 宿主会在 cell 刷新时再 add 一个同文案标签，按钮文字就叠在一起 —— 两次去重收尾 */
            [out performSelector:NSSelectorFromString(@"btb_dedupeNow") withObject:nil afterDelay:0.6];
            [out performSelector:NSSelectorFromString(@"btb_dedupeNow") withObject:nil afterDelay:1.5];
            return;
        }
    }
    BTBLogAlways(@"[my] 关注/粉丝列表页打不开");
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

/* 统计数字：不猜字段名，把 profile 及 user/profile/userInfo 子对象的数字型 ivar 全扫一遍按名字归类。
 * 1.6.0 实测 profile 是 TBCUserProfileItem（本身没有 followNum/fansNum/forumNum），数字在它的 user 子对象里。 */
static BOOL BTBMyNumFromIvar(id obj, Ivar iv, long long *out) {
    const char *enc = ivar_getTypeEncoding(iv);
    if (!enc) return NO;
    const char *base = (const char *)(__bridge void *)obj;
    ptrdiff_t off = ivar_getOffset(iv);
    switch (enc[0]) {
        case 'i': *out = *(int *)(base + off); return YES;
        case 'I': *out = *(unsigned int *)(base + off); return YES;
        case 'q': *out = *(long long *)(base + off); return YES;
        case 'Q': *out = (long long)*(unsigned long long *)(base + off); return YES;
        case 'l': *out = *(long *)(base + off); return YES;
        case 'L': *out = (long long)*(unsigned long *)(base + off); return YES;
        case 's': *out = *(short *)(base + off); return YES;
        case 'S': *out = *(unsigned short *)(base + off); return YES;
        case 'c': case 'B': *out = *(char *)(base + off); return YES;
        case 'f': *out = (long long)*(float *)(base + off); return YES;
        case 'd': *out = (long long)*(double *)(base + off); return YES;
        default: return NO;
    }
}

/* 读对象型 ivar 的数字文本：只接受 CFString / CFNumber，其它一律放弃（不做 %@ 打印，避免 SIGTRAP） */
static NSString *BTBMyNumTextFromIvar(id obj, Ivar iv) {
    @try {
        id val = object_getIvar(obj, iv);
        if (!val) return nil;
        CFTypeID tid = CFGetTypeID((__bridge CFTypeRef)val);
        if (tid == CFStringGetTypeID()) {
            NSString *t = (NSString *)val;
            return t.length ? [t copy] : nil;
        }
        if (tid == CFNumberGetTypeID()) {
            NSNumber *n = (NSNumber *)val;
            return [n stringValue];
        }
    } @catch (NSException *e) { }
    return nil;
}

/* 真名直取（TiebaAnalysis 里 TBCUserItem 的方法表：uConcernNum / uFansNum / uLikeForumNum）
 * 这些字段是字符串型，1.7.4「只读数字 ivar」的策略把它们整批跳过了，所以关注/粉丝/吧一直显示「-」。 */
static NSString *BTBMyCountByRealName(id obj) {
    if (!obj) return nil;
    static NSArray *byKind = nil;
    if (!byKind) byKind = @[ @[ @"uConcernNum", @"uConcernCount", @"followNum", @"concernNum", @"followCount" ],
                             @[ @"uFansNum", @"fansNum", @"fansCount", @"uFansCount" ],
                             @[ @"uLikeForumNum", @"likeForumNum", @"forumNum", @"barNum", @"concernedForumNum" ] ];
    NSMutableString *buf = [NSMutableString string];
    for (NSArray *keys in byKind) {
        NSString *got = nil;
        for (NSString *k in keys) {
            id v = BTBMyKVC(obj, k);
            if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) { got = v; break; }
            if ([v isKindOfClass:[NSNumber class]]) { got = [(NSNumber *)v stringValue]; break; }
        }
        [buf appendFormat:@"%@,", got ?: @"-"];
    }
    return buf;
}

static int BTBMyClassifyIvar(NSString *low) {
    if ([low rangeOfString:@"forum"].location != NSNotFound ||
        [low rangeOfString:@"bar"].location != NSNotFound) return 3;   /* 吧 */
    if ([low rangeOfString:@"fans"].location != NSNotFound) return 2;  /* 粉丝 */
    if ([low rangeOfString:@"follow"].location != NSNotFound ||
        [low rangeOfString:@"concern"].location != NSNotFound) return 1; /* 关注 */
    return 0;
}

static void BTBMyScanNumbers(id obj, int depth, NSMutableDictionary *out, NSMutableArray *trace) {
    if (!obj || depth > 3) return;
    unsigned int cnt = 0;
    Ivar *ivs = class_copyIvarList(object_getClass(obj), &cnt);
    if (!ivs) return;
    NSString *owner = NSStringFromClass([obj class]);
    for (unsigned int k = 0; k < cnt; k++) {
        Ivar iv = ivs[k];
        const char *cn = ivar_getName(iv);
        if (!cn) continue;
        NSString *low = [[NSString stringWithUTF8String:cn] lowercaseString];
        const char *enc = ivar_getTypeEncoding(iv);
        int kind = BTBMyClassifyIvar(low);
        if (enc && enc[0] == '@') {
            /* 只碰「名字命中统计词」的对象 ivar，且必须真是 NSString/NSNumber（likeForumArray 这类排除） */
            if (!kind) continue;
            if ([low rangeOfString:@"array"].location != NSNotFound ||
                [low rangeOfString:@"list"].location != NSNotFound ||
                [low rangeOfString:@"nick"].location != NSNotFound ||
                [low rangeOfString:@"name"].location != NSNotFound) continue;
            NSString *txt = BTBMyNumTextFromIvar(obj, iv);
            if (!txt.length) continue;
            NSString *key = kind == 1 ? @"follow" : (kind == 2 ? @"fans" : @"forum");
            if (!out[key]) {
                out[key] = txt;
                [trace addObject:[NSString stringWithFormat:@"%@.%s=%@(str)", owner, cn, txt]];
            }
            continue;
        }
        if (!kind) continue;
        long long v = 0;
        if (!BTBMyNumFromIvar(obj, iv, &v)) continue;
        NSString *key = kind == 1 ? @"follow" : (kind == 2 ? @"fans" : @"forum");
        if (!out[key]) {
            out[key] = [NSString stringWithFormat:@"%lld", v];
            [trace addObject:[NSString stringWithFormat:@"%@.%s=%lld", owner, cn, v]];
        }
    }
    free(ivs);
}

static NSDictionary *BTBMyResolveCounts(void) {
    id mgr = nil;
    Class c = NSClassFromString(@"TBCPersonalInfoManager");
    NSArray *accs = @[ @"sharedInstance", @"sharedManager", @"defaultManager", @"manager", @"instance" ];
    for (NSString *a in accs) {
        mgr = c ? BTBCall0([c class], a) : nil;
        if (mgr) break;
    }
    id prof = BTBCall0(mgr, @"cachedProfile");
    if (!prof) prof = BTBMyKVC(BTBMyKVC(mgr, @"personalInfoModel"), @"profile");
    if (!prof) prof = BTBMyKVC(BTBMyKVC(mgr, @"personalInfoModel"), @"user");

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    NSMutableArray *trace = [NSMutableArray array];
    if (prof) {
        BTBMyScanNumbers(prof, 0, d, trace);
        BTBMyScanContainer(prof, 0, d, trace);
        for (NSString *key in BTBMyChildKeys()) {
            id child = BTBMyKVC(prof, key);
            if (child) { BTBMyScanNumbers(child, 1, d, trace); BTBMyScanContainer(child, 0, d, trace); }
        }
    }

    /* 1.7.6：真名直取（优先，命中率最高）——profile 及其 user/taUserInfoItem 等子对象 */
    if (prof) {
        NSMutableArray *objs = [NSMutableArray arrayWithObject:prof];
        for (NSString *key in BTBMyChildKeys()) {
            id child = BTBMyKVC(prof, key);
            if (child) [objs addObject:child];
        }
        NSArray *names = @[ @"follow", @"fans", @"forum" ];
        for (id o in objs) {
            NSString *line = BTBMyCountByRealName(o);
            if (!line.length) continue;
            NSArray *parts = [line componentsSeparatedByString:@","];
            for (NSUInteger i = 0; i < names.count && i < parts.count; i++) {
                NSString *v = [parts objectAtIndex:i];
                if ([v isEqualToString:@"-"] || !v.length) continue;
                NSString *k = [names objectAtIndex:i];
                if (!d[k]) {
                    d[k] = v;
                    [trace addObject:[NSString stringWithFormat:@"真实字段 %@.%@=%@",
                                      NSStringFromClass([o class]), names[i], v]];
                }
            }
        }
        BTBLogAlways(@"[my] 真名取数：%@ = %@ / %@ = %@ / %@ = %@",
                     names[0], (prof ? BTBMyCountByRealName(prof) : @"-"),
                     @"user", (BTBMyKVC(prof, @"user") ? BTBMyCountByRealName(BTBMyKVC(prof, @"user")) : @"-"),
                     @"taUserInfoItem", (BTBMyKVC(prof, @"taUserInfoItem") ? BTBMyCountByRealName(BTBMyKVC(prof, @"taUserInfoItem")) : @"-"));
    }

    /* 「吧」= 关注的吧条数 */
    if (!d[@"forum"]) {
        id list = BTBMyKVC(prof, @"concernedForumList");
        if (list && [list respondsToSelector:NSSelectorFromString(@"count")]) {
            NSUInteger n = ((NSUInteger (*)(id, SEL))objc_msgSend)(list, NSSelectorFromString(@"count"));
            if (n) d[@"forum"] = [NSString stringWithFormat:@"%lu", (unsigned long)n];
        }
    }

    /* 管理器里拿不到时，用 profile 接口响应里抓到的数字（Flutter 页请求时顺手截下） */
    NSDictionary *web = BTBProfileCountsCached();
    if (web.count) {
        for (NSString *k in @[ @"follow", @"fans", @"forum" ]) {
            if (!d[k] && web[k]) d[k] = web[k];
        }
    }

    BTBLogAlways(@"[my] 统计数据 关注=%@ 粉丝=%@ 吧=%@（profile=%@；命中=%@；接口=%@）",
                 d[@"follow"] ?: @"?", d[@"fans"] ?: @"?", d[@"forum"] ?: @"?",
                 prof ? NSStringFromClass([prof class]) : @"缺失",
                 trace.count ? [trace componentsJoinedByString:@","] : @"无",
                 web.count ? web : @"无");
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
        UITabBarController *tab = BTBFindTabController();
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

/* 我的页自己不会发个人信息请求（Flutter 那份走 Dart 的 HTTP，我们看不到），
   所以挂载时若没有数字，就静默建一个个人页容器、强制加载它的 view，让它用原生网络栈拉一次；
   拉到后由 TBCPersonalInfoModel -setProfile: 的钩子把数字抽出来并通知页面刷新。 */
static id gBTBMyProbeVC = nil;

static void BTBMyProbeProfileLoad(NSString *uid) {
    if (gBTBMyProbeVC) return;
    Class c = NSClassFromString(@"TBCRebornPersonalTabController");
    if (!c) return;
    id vc = BTBCall0([c alloc], @"init");
    if (!vc) return;
    BTBCallVoid1(vc, @"setUserID:", uid.length ? uid : @"");
    BTBCallBool1(vc, @"setIsHost:", YES);
    gBTBMyProbeVC = vc;
    @try {
        UIView *v = [vc view];      /* 触发 viewDidLoad：setupModel / setupPersonalInfoModel */
        (void)v;
        BTBLogAlways(@"[my] 已静默拉起个人信息请求（容器 %@）", NSStringFromClass([vc class]));
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] 静默探测异常：%@", e.reason);
    }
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

void BTBMyEnsureForTab(void) {
    if (!BTBMyIsMyTabSelected()) return;

    UITabBarController *tab = BTBFindTabController();
    UIViewController *last = [tab.viewControllers lastObject];
    UIView *host = last.view;
    if (!host) return;

    BTBMyPageView *page = objc_getAssociatedObject(host, kBTBMyPageKey);
    if (!page) {
        page = [[BTBMyPageView alloc] initWithFrame:host.bounds];
        [host addSubview:page];
        objc_setAssociatedObject(host, kBTBMyPageKey, page, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSDictionary *u = BTBMyResolveUser();
        [page fillWithUser:u];
        if (!u[@"follow"] || !u[@"fans"] || !u[@"forum"]) {
            BTBMyProbeProfileLoad(u[@"uid"]);
        }
        BTBLogAlways(@"[my] 页面自检：子视图=%lu 昵称=%@ 关注=%@ 粉丝=%@ 吧=%@ 入口数=%lu",
                     (unsigned long)page.content.subviews.count, page.nameLabel.text ?: @"(空)",
                     u[@"follow"] ?: @"-", u[@"fans"] ?: @"-", u[@"forum"] ?: @"-",
                     (unsigned long)page.entries.count);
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
        BTBLogAlways(@"[my] 布局：顶栏 40 + 用户卡 58 + 统计行(间距24) + 三入口 66；整页可滚动带回弹");
    }
}

#pragma mark - 钩子

static void btb_fv_didMove(void *self, SEL _cmd) {
    /* 交换后 _cmd 指向本函数，调它 = 无限递归（1.4.0 崩溃）；原实现在替换选择子上 */
    static int depth = 0;
    if (depth > 0) return;
    depth++;
    ((void (*)(void *, SEL))objc_msgSend)(self, NSSelectorFromString(@"btb_fv_didMoveToWindow"));
    @try {
        BTBMyEnsureForTab();
        UITabBarController *tab = BTBFindTabController();
        UIView *host = tab.viewControllers.lastObject.view;
        BTBMyPageView *page = objc_getAssociatedObject(host, kBTBMyPageKey);
        if (page && page.superview) [page.superview bringSubviewToFront:page];
    } @catch (NSException *e) {
        BTBLogAlways(@"[my] attach 异常：%@", e.reason);
    }
    depth--;
}

static void btb_pim_setProfile(id self, SEL _cmd, id prof) {
    ((void (*)(id, SEL, id))objc_msgSend)(self, NSSelectorFromString(@"btb_pim_setProfile:"), prof);
    BTBMyCaptureProfileObject(prof);
}

static void btb_pinfo_setModel(id self, SEL _cmd, id model) {
    ((void (*)(id, SEL, id))objc_msgSend)(self, NSSelectorFromString(@"btb_pinfo_setModel:"), model);
    if (!model) return;
    id prof = BTBMyKVC(model, @"profile");
    if (prof) BTBMyCaptureProfileObject(prof);
    else BTBMyCaptureProfileObject(model);
}

static void btb_pmgr_setCached(id self, SEL _cmd, id prof) {
    ((void (*)(id, SEL, id))objc_msgSend)(self, NSSelectorFromString(@"btb_pmgr_setCached:"), prof);
    BTBMyCaptureProfileObject(prof);
}

static void BTBMyInstallCountHooks(void) {
    Class m = NSClassFromString(@"TBCPersonalInfoModel");
    if (m) {
        BOOL ok = BTBSwizzleImp(m, NSSelectorFromString(@"setProfile:"),
                                NSSelectorFromString(@"btb_pim_setProfile:"), (IMP)btb_pim_setProfile);
        BTBLogAlways(@"[my] 统计钩子 TBCPersonalInfoModel -setProfile: =%s", ok ? "ok" : "fail");
    }
    Class pm = NSClassFromString(@"TBCPersonalInfoManager");
    if (pm) {
        BOOL ok1 = BTBSwizzleImp(pm, NSSelectorFromString(@"setPersonalInfoModel:"),
                                 NSSelectorFromString(@"btb_pinfo_setModel:"), (IMP)btb_pinfo_setModel);
        BOOL ok2 = BTBSwizzleImp(pm, NSSelectorFromString(@"setCachedProfile:"),
                                 NSSelectorFromString(@"btb_pmgr_setCached:"), (IMP)btb_pmgr_setCached);
        BTBLogAlways(@"[my] 统计钩子 manager setPersonalInfoModel=%s setCachedProfile=%s",
                     ok1 ? "ok" : "fail", ok2 ? "ok" : "fail");
    }
}

/* 把 profile 里的数字挖出来：**只读数字型 ivar，绝不拿对象指针乱爬**
 * 1.7.2 就崩在这里：@ 型 ivar 里可能是 block / 悬空指针，用 %@ 打印会走 objc_opt_respondsToSelector → SIGTRAP。
 * 子对象只走 KVC 白名单（KVC 自己做类型检查，且能 @try 兜住）。 */
static NSArray *BTBMyChildKeys(void) {
    return @[ @"user", @"profile", @"userInfo", @"userInfoItem", @"taUserInfoItem", @"personalInfo" ];
}

/* 字典/数组形态的容器（宿主的 user 很可能是 NSDictionary 或 JSON 模型）：按 key 归类 */
static void BTBMyScanContainer(id node, int depth, NSMutableDictionary *out, NSMutableArray *trace) {
    if (!node || depth > 4) return;
    if ([node isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)node;
        for (id k in dict) {
            if (![k isKindOfClass:[NSString class]]) continue;
            id v = [dict objectForKey:k];
            NSString *low = [(NSString *)k lowercaseString];
            if ([v isKindOfClass:[NSNumber class]]) {
                int kind = BTBMyClassifyIvar(low);
                if (kind) {
                    NSString *key = kind == 1 ? @"follow" : (kind == 2 ? @"fans" : @"forum");
                    if (!out[key]) {
                        out[key] = [NSString stringWithFormat:@"%lld", [(NSNumber *)v longLongValue]];
                        [trace addObject:[NSString stringWithFormat:@"%@=%@", k, v]];
                    }
                }
            } else {
                BTBMyScanContainer(v, depth + 1, out, trace);
            }
        }
    } else if ([node isKindOfClass:[NSArray class]]) {
        for (id v in (NSArray *)node) BTBMyScanContainer(v, depth + 1, out, trace);
    }
}

/* 把对象上所有数字型 ivar 的名字+值打出来（只读数字，安全），用于定位真实字段名 */
static void BTBMyTraceNumbers(id obj, NSString *tag, NSMutableArray *trace) {
    if (!obj) return;
    unsigned int cnt = 0;
    Ivar *ivs = class_copyIvarList(object_getClass(obj), &cnt);
    if (!ivs) return;
    NSUInteger added = 0;
    for (unsigned int k = 0; k < cnt && added < 24; k++) {
        const char *cn = ivar_getName(ivs[k]);
        if (!cn) continue;
        long long v = 0;
        if (!BTBMyNumFromIvar(obj, ivs[k], &v)) continue;
        [trace addObject:[NSString stringWithFormat:@"%@.%s=%lld", tag, cn, v]];
        added++;
    }
    free(ivs);
}

static void BTBMyCaptureProfileObject(id prof) {
    if (!prof) return;
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    NSMutableArray *trace = [NSMutableArray array];
    NSMutableArray *seen = [NSMutableArray arrayWithObject:NSStringFromClass([prof class])];
    BTBMyScanNumbers(prof, 0, d, trace);
    BTBMyScanContainer(prof, 0, d, trace);
    for (NSString *key in BTBMyChildKeys()) {
        id child = BTBMyKVC(prof, key);
        if (!child) continue;
        [seen addObject:[NSString stringWithFormat:@"%@.%@=%@", NSStringFromClass([prof class]), key,
                         NSStringFromClass([child class])]];
        BTBMyScanNumbers(child, 1, d, trace);
        BTBMyScanContainer(child, 0, d, trace);
    }
    if (d.count) BTBProfileCountsMerge(d);
    BTBLogAlways(@"[my] profile 取数：命中=%@ 看过=%@",
                 trace.count ? [trace componentsJoinedByString:@","] : @"无",
                 [seen componentsJoinedByString:@","]);
    if (!d.count) {
        /* 还是没命中：把数字字段名全打出来，下次照真名取 */
        NSMutableArray *names = [NSMutableArray array];
        BTBMyTraceNumbers(prof, @"prof", names);
        for (NSString *key in @[ @"user", @"taUserInfoItem" ]) {
            id child = BTBMyKVC(prof, key);
            if (child) BTBMyTraceNumbers(child, key, names);
        }
        BTBLogAlways(@"[my] 数字字段清单（%@）：%@", NSStringFromClass([prof class]),
                     names.count ? [names componentsJoinedByString:@","] : @"(没有数字型 ivar)");
    }
}

/* 新出现的滚动视图（切页/复用/下拉刷新头）也要绑 */
@interface UIScrollView (BTBEdgeBindDecl)
- (void)btb_uv_didMoveToWindow;
@end

static void btb_uv_didMove_imp(id self, SEL _cmd) {
    [(UIScrollView *)self btb_uv_didMoveToWindow];   /* 替换选择子 = 原实现 */
    UINavigationController *nav = nil;
    UIView *p = ((UIView *)self).superview;
    int guard = 0;
    while (p && guard++ < 8) {
        UIResponder *r = p;
        while (r && ![r isKindOfClass:[UIViewController class]]) r = r.nextResponder;
        if ([r isKindOfClass:[UIViewController class]] && ((UIViewController *)r).navigationController) {
            nav = ((UIViewController *)r).navigationController;
            break;
        }
        p = p.superview;
    }
    if (!nav) return;
    (void)nav;
    if (gBTBEdgeGesture) BTBBindEdgePan(gBTBEdgeGesture);
}

/* 任何页面出现 → 给它的 nav 装自建右滑手势（宿主的帖子页/个人主页都走这条路） */
@interface UIViewController (BTBMyEdgeDecl)
- (void)btb_edge_viewDidAppear:(BOOL)animated;
@end

/* 任意页面 push 上来都补挂一次：覆盖全 App 的二级页 */
static void btb_nav_push_imp(id self, SEL _cmd, UIViewController *vc, BOOL animated) {
    [(UINavigationController *)self btb_edge_pushViewController:vc animated:animated];  /* 替换选择子 = 原实现 */
    BTBInstallEdgeBack((UINavigationController *)self);
    BTBMyUnstickNavState((UINavigationController *)self, @"push 完成");
}

static void btb_edge_appear_imp(id self, SEL _cmd, BOOL animated) {
    [(UIViewController *)self btb_edge_viewDidAppear:animated];   /* 替换选择子 = 原实现 */
    UIWindow *w = ((UIViewController *)self).view.window;
    if (!w) w = [UIApplication sharedApplication].keyWindow;
    if (w) BTBInstallEdgeBackGlobal(w);
    UINavigationController *nav = [(UIViewController *)self navigationController];
    if ([self isKindOfClass:[UINavigationController class]]) nav = (UINavigationController *)self;
    if (!nav) {
        UIViewController *p = ((UIViewController *)self).parentViewController;
        if ([p isKindOfClass:[UINavigationController class]]) nav = (UINavigationController *)p;
    }
    if (nav && nav.view.window) {
        BTBMyUnstickNavState(nav, @"页面出现");
        BTBInstallEdgeBack(nav);            /* 有二级页就挂；栈深 1 也挂上，pop 时才用得到 */
    }
}

/* 关注/粉丝页去重（宿主会在 cell 刷新时再 add 一个同文案标签，字就叠在一起） */
@interface UIViewController (BTBMyDedupe)
@end
@implementation UIViewController (BTBMyDedupe)
- (void)btb_dedupeNow {
    BTBMyDedupeLabels(self.view);
}
@end

/* ============ 关注页：TBCFollowContainer 两个状态按钮的归位 ============ */

char kBTBConcernPageKey;

/* 宿主 TBCFollowContainer 里同时放了「关注」和「已关注」两个按钮（57x28 同一位置），
 * 正常应由 bindUserItem: 只显示一个；在「我关注的人」页两个都露出来了（实测 hid 全 0）。
 * 结果：字叠在一起、边框颜色变成上层那个的蓝色，而且手指点到的是上层「关注」，
 * 取消关注变成了再关注一次 —— 行也就不会消失。这里在每次 layout 后按页面性质归位。 */
static UIViewController *BTBMyOwningVC(UIView *v) {
    UIView *p = v;
    int g = 0;
    while (p && g++ < 30) {
        UIResponder *r = p.nextResponder;
        if ([r isKindOfClass:[UIViewController class]]) return (UIViewController *)r;
        p = p.superview;
    }
    return nil;
}

static void BTBMyFixFollowContainer(UIView *c) {
    UIButton *followBtn = nil, *alreadyBtn = nil;
    for (UIView *s in c.subviews) {
        if (![s isKindOfClass:[UIButton class]]) continue;
        NSString *t = [(UIButton *)s titleForState:UIControlStateNormal];
        if (!t.length) continue;
        if ([t rangeOfString:@"已关注"].location != NSNotFound ||
            [t rangeOfString:@"互相关注"].location != NSNotFound) alreadyBtn = (UIButton *)s;
        else if ([t rangeOfString:@"关注"].location != NSNotFound) followBtn = (UIButton *)s;
    }
    if (!followBtn || !alreadyBtn) return;
    UIViewController *vc = BTBMyOwningVC(c);
    BOOL concern = [objc_getAssociatedObject(vc, &kBTBConcernPageKey) boolValue];
    if (!concern) return;                              /* 粉丝页交给宿主自己管 */
    if (!followBtn.hidden) {
        followBtn.hidden = YES;
        followBtn.alpha = 0.0;
        BTBLogAlways(@"[my] 关注页按钮归位：隐藏「关注」，只留「已关注」（%@）", NSStringFromClass([c class]));
    }
    if (alreadyBtn.hidden || alreadyBtn.alpha < 0.05) {
        alreadyBtn.hidden = NO;
        alreadyBtn.alpha = 1.0;
    }
    [c bringSubviewToFront:alreadyBtn];
}

@interface UIView (BTBFollowContainerLayout)
- (void)btb_follow_container_layout_orig;
@end

static void btb_follow_container_layout_imp(id self, SEL _cmd) {
    [(UIView *)self btb_follow_container_layout_orig];
    BTBMyFixFollowContainer((UIView *)self);
}

/* ============ 关注/粉丝页：类型自校准 + 现场取证 ============ */

static void BTBMyCollectTexts(UIView *root, NSMutableString *out, int limit) {
    if (!root || out.length > (NSUInteger)limit) return;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:root];
    int guard = 0, n = 0;
    while (stack.count && guard++ < 600 && n < 400) {
        UIView *v = [stack lastObject];
        [stack removeLastObject];
        NSString *t = nil;
        if ([v isKindOfClass:[UILabel class]]) t = ((UILabel *)v).text;
        else if ([v isKindOfClass:[UIButton class]]) t = [(UIButton *)v titleForState:UIControlStateNormal];
        else if ([v isKindOfClass:[UITextView class]]) t = ((UITextView *)v).text;
        else if ([v isKindOfClass:[UINavigationBar class]]) {
            UINavigationItem *it = ((UINavigationBar *)v).topItem;
            if (it.title.length) t = it.title;
        }
        if (t.length) { [out appendFormat:@"%@|", t]; n++; }
        for (UIView *s in v.subviews) [stack addObject:s];
    }
}

/* 返回 1=粉丝页 0=关注页 -1=判断不了 */
static NSInteger BTBMyAttentionKindOf(UIViewController *vc) {
    NSMutableString *all = [NSMutableString string];
    BTBMyCollectTexts(vc.view, all, 4000);
    if (vc.title.length) [all appendFormat:@"|title:%@", vc.title];
    UINavigationItem *item = vc.navigationItem;
    if (item.title.length) [all appendFormat:@"|nav:%@", item.title];
    if ([all containsString:@"我的粉丝"]) return 1;
    if ([all containsString:@"我关注的人"]) return 0;
    return -1;
}

static id BTBMyMakeAttention(NSInteger type, id user) {
    Class c = NSClassFromString(@"TBCPersonAttentionViewController");
    SEL sel = NSSelectorFromString(@"initWithUserID:userSex:type:");
    if (!c || ![c instancesRespondToSelector:sel] || !user) return nil;
    NSMethodSignature *sig = [c instanceMethodSignatureForSelector:sel];
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    id obj = [c alloc], a1 = user;
    NSInteger sex = 0;
    inv.target = obj; inv.selector = sel;
    [inv setArgument:&a1 atIndex:2];
    [inv setArgument:&sex atIndex:3];
    [inv setArgument:&type atIndex:4];
    [inv invoke];
    void *ret = NULL; [inv getReturnValue:&ret];
    return (__bridge id)ret;
}

/* 第一次进关注/粉丝页时，在后台造一个 type=0 的页、读它的标题，
 * 判断「type 到底哪个值对应粉丝」，结果缓存。避免再猜常量。 */
static NSInteger BTBMyAttentionFansType(void) {
    static NSInteger cached = -2;
    if (cached != -2) return cached;
    cached = 0;                                  /* 兜底沿用旧假设 */
    NSString *uid = nil;
    Class mgr = NSClassFromString(@"SAPIMainManager");
    if (mgr) {
        id m = BTBCall0([mgr performSelector:NSSelectorFromString(@"sharedManager")], @"currentLoginModel");
        uid = BTBMyKVC(m, @"uid");
        if (!uid.length) uid = BTBMyKVC(m, @"uname");
    }
    id vcObj = uid.length ? BTBMyMakeAttention(0, uid) : nil;
    if (vcObj) {
        UIViewController *vc = (UIViewController *)vcObj;
        [vc loadViewIfNeeded];
        [vc beginAppearanceTransition:YES animated:NO];
        [vc.view setNeedsLayout];
        [vc.view layoutIfNeeded];
        NSInteger k = BTBMyAttentionKindOf(vc);
        [vc endAppearanceTransition];
        if (k == 1) cached = 0;                  /* type=0 → 粉丝 */
        else if (k == 0) cached = 1;             /* type=0 → 关注，那粉丝就是 1 */
        BTBLogAlways(@"[my] 关注/粉丝校准：type=0 的页判定为 %@，所以 粉丝type=%ld 关注type=%ld",
                     k == 1 ? @"粉丝" : (k == 0 ? @"关注" : @"未知"), (long)cached, (long)(1 - cached));
    } else {
        BTBLogAlways(@"[my] 关注/粉丝校准失败（页面造不出来），沿用 粉丝type=0");
    }
    return cached;
}

/* 一次性把视图树写进日志：真机上到底谁在画那两层字，看这一行 */
static void BTBMyDumpTree(UIView *root, NSString *tag, int maxNodes) {
    if (!root) return;
    NSMutableString *sb = [NSMutableString stringWithFormat:@"\n[tree] %@ %@", tag, NSStringFromClass([root class])];
    NSMutableArray *stack = [NSMutableArray arrayWithObject:@[root, @0]];
    int n = 0;
    while (stack.count && n++ < maxNodes) {
        NSArray *pair = [stack lastObject];
        [stack removeLastObject];
        UIView *v = pair[0];
        int d = [pair[1] intValue];
        NSString *t = nil;
        if ([v isKindOfClass:[UILabel class]]) t = ((UILabel *)v).text;
        else if ([v isKindOfClass:[UIButton class]]) t = [(UIButton *)v titleForState:UIControlStateNormal];
        CGRect f = v.frame;
        [sb appendFormat:@"\n%@%@ %.0fx%.0f@%.0f,%.0f%@%@",
         [@"" stringByPaddingToLength:(NSUInteger)(d * 2) withString:@" " startingAtIndex:0],
         NSStringFromClass([v class]), f.size.width, f.size.height, f.origin.x, f.origin.y,
         v.hidden ? @" [hidden]" : @"", t.length ? [NSString stringWithFormat:@"「%@」", t] : @""];
        for (UIView *s in v.subviews) [stack addObject:@[s, @(d + 1)]];
    }
    BTBLogAlways(@"%@", sb);
}

@interface UIViewController (BTBMyProbeTree)
@end
@implementation UIViewController (BTBMyProbeTree)
- (void)btb_dumpTreeNow {
    BTBMyDumpTree(self.view, NSStringFromClass([self class]), 90);
    BTBLogAlways(@"[my] 页面判定=%@", BTBMyAttentionKindOf(self) == 1 ? @"粉丝" : (BTBMyAttentionKindOf(self) == 0 ? @"关注" : @"未知"));
}
@end

@interface BTBMyNavWatchdog : NSObject
@end
@implementation BTBMyNavWatchdog
- (void)tick:(NSTimer *)t {
    UIViewController *top = BTBTopMostVC();
    UINavigationController *n = top.navigationController;
    if (!n && [top isKindOfClass:[UINavigationController class]]) n = (UINavigationController *)top;
    if (!n || n.viewControllers.count < 2) return;
    BTBMyUnstickNavState(n, @"心跳");
}
@end

static void btb_uncaught_handler(NSException *e) {
    @try {
        BTBLogAlways(@"[crash] 未捕获异常 %@：%@\n%@",
                     e.name, e.reason,
                     [[e.callStackSymbols subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)18, e.callStackSymbols.count))]
                      componentsJoinedByString:@"\n"]);
    } @catch (NSException *x) { }
}

void BTBInstallMyPageHooks(void) {
    NSSetUncaughtExceptionHandler(&btb_uncaught_handler);
    {
        static BTBMyNavWatchdog *wd = nil;
        static NSTimer *timer = nil;
        if (!wd) {
            wd = [[BTBMyNavWatchdog alloc] init];
            timer = [NSTimer scheduledTimerWithTimeInterval:0.3 target:wd
                                                   selector:@selector(tick:)
                                                   userInfo:nil repeats:YES];
            BTBLogAlways(@"[my] 右滑：卡死看门狗已启动（每 0.3s 体检一次，用户一动手也会立刻解卡）");
        }
    }
    BTBMyInstallCountHooks();
    {
        Class fc = NSClassFromString(@"TBCFollowContainer");
        BOOL ok = fc && BTBSwizzleImp(fc, @selector(layoutSubviews),
                                      NSSelectorFromString(@"btb_follow_container_layout_orig"),
                                      (IMP)btb_follow_container_layout_imp);
        BTBLogAlways(@"[my] 关注容器 layout 钩子=%s", ok ? "ok" : "fail（该页按钮归位不可用）");
    }
    {
        BOOL ok = BTBSwizzleImp([UIViewController class], @selector(viewDidAppear:),
                                NSSelectorFromString(@"btb_edge_viewDidAppear:"),
                                (IMP)btb_edge_appear_imp);
        BTBLogAlways(@"[my] 右滑：UIViewController -viewDidAppear 钩子=%s", ok ? "ok" : "fail");
    {
        /* push 钩子：全 App 所有二级页面都补挂一次右滑 */
        BOOL ok2 = BTBSwizzleImp([UINavigationController class], @selector(pushViewController:animated:),
                                 NSSelectorFromString(@"btb_edge_pushViewController:animated:"),
                                 (IMP)btb_nav_push_imp);
        BTBLogAlways(@"[my] 右滑：UINavigationController -pushViewController:animated: 钩子=%s", ok2 ? "ok" : "fail");
        Class tbcNav = NSClassFromString(@"TBCNavigationController");
        if (tbcNav) {
            BOOL ok3 = BTBSwizzleImp(tbcNav, @selector(pushViewController:animated:),
                                     NSSelectorFromString(@"btb_edge_pushViewController:animated:"),
                                     (IMP)btb_nav_push_imp);
            BTBLogAlways(@"[my] 右滑：TBCNavigationController -pushViewController:animated: 钩子=%s", ok3 ? "ok" : "fail");
        }
    }
    }
    {
        BOOL ok = BTBSwizzleImp([UIScrollView class], @selector(didMoveToWindow),
                                NSSelectorFromString(@"btb_uv_didMoveToWindow"),
                                (IMP)btb_uv_didMove_imp);
        BTBLogAlways(@"[my] 右滑：UIScrollView -didMoveToWindow 钩子=%s", ok ? "ok" : "fail");
    }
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
