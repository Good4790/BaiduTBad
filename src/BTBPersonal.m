/*
 * BTBPersonal.m —— 「我的」页兜底整形
 *
 * 主路径在 JSON 层（/c/u/user/profile 的 custom_grid / common_func 白名单，见 BTBRewrite.m），
 * 这里只处理接口管不到的部分：
 *   1) 创作中心胶囊不是接口下发（或字段改名）时，按文案把它藏掉；
 *   2) 漏网的黑名单入口（有钱花/游戏中心/度小满/会员中心/我的礼物/卡包/直播/话题/
 *      服务中心/免流量特权/更多）按文案藏掉；
 *   3) 「我的帖子」的图标对齐「我的收藏」（同一镂空图标）。
 *
 * 只在「我的」页的几个控制器/功能视图上跑，每个实例最多 3 轮；DebugLog 打开时打印一次视图树采样。
 * 不做周期性扫描、不在主线程做大范围渲染。
 */
#import "BTBCommon.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <UIKit/UIKit.h>

BOOL BTBSlimPersonal = YES;

static char kBTBPPCountKey;
static NSMutableDictionary *gBTBPPOrig = nil;

#pragma mark - 文案与匹配

static NSArray<NSString *> *BTBPPBlacklist(void) {
    return @[@"有钱花", @"度小满", @"游戏中心", @"会员中心", @"我的礼物", @"卡包",
             @"直播", @"话题", @"服务中心", @"免流量", @"更多"];
}

static NSArray<NSString *> *BTBPPKeepTitles(void) {
    return @[@"我的帖子", @"我的贴子", @"我的收藏", @"浏览历史"];
}

static NSString *BTBPPTextOf(UIView *v) {
    if (!v) return nil;
    if ([v isKindOfClass:[UILabel class]]) return ((UILabel *)v).text;
    if ([v isKindOfClass:[UIButton class]]) {
        UIButton *b = (UIButton *)v;
        NSString *t = [b titleForState:UIControlStateNormal];
        if (!t.length) t = [b titleForState:UIControlStateSelected];
        if (!t.length) t = [b titleForState:UIControlStateHighlighted];
        return t;
    }
    if ([v respondsToSelector:@selector(text)]) {
        @try {
            id t = ((id(*)(id, SEL))objc_msgSend)(v, @selector(text));
            if ([t isKindOfClass:[NSString class]]) return t;
        } @catch (NSException *e) {}
    }
    return nil;
}

static BOOL BTBPPContains(NSString *hay, NSString *needle) {
    return hay.length && needle.length && [hay rangeOfString:needle].location != NSNotFound;
}

static BOOL BTBPPMatches(NSString *t, NSArray<NSString *> *needles) {
    for (NSString *n in needles) if (BTBPPContains(t, n)) return YES;
    return NO;
}

#pragma mark - 隐藏

static void BTBPPHideRow(UIView *v, UIView *root) {
    UIView *row = v;
    for (int i = 0; i < 3; i++) {
        UIView *p = row.superview;
        if (!p || p == root || !p.superview) break;
        if (p.bounds.size.height > 200.0) break;
        row = p;
    }
    if (row.hidden) return;
    row.hidden = YES;
    row.alpha = 0.0;
    BTBLogEvent(@"[personal] 隐藏入口「%@」 容器=%@ %.0fx%.0f",
                BTBPPTextOf(v) ?: @"?", NSStringFromClass([row class]),
                row.bounds.size.width, row.bounds.size.height);
}

static BOOL BTBPPHideCapsule(UIView *v, UIView *root) {
    UIView *capsule = v;
    for (int i = 0; i < 4; i++) {
        UIView *p = capsule.superview;
        if (!p || p == root) break;
        CGFloat w = p.bounds.size.width, h = p.bounds.size.height;
        if (w >= root.bounds.size.width * 0.6 && h >= 28.0 && h <= 140.0) { capsule = p; break; }
        capsule = p;
    }
    if (capsule.hidden) return NO;
    capsule.hidden = YES;
    capsule.alpha = 0.0;
    BTBLogEvent(@"[personal] 隐藏创作中心胶囊 %@ %.0fx%.0f",
                NSStringFromClass([capsule class]),
                capsule.bounds.size.width, capsule.bounds.size.height);
    return YES;
}

/* 「我的帖子」图标对齐「我的收藏」：把收藏那行里的第一个 UIImage 复制过来 */
static void BTBPPAlignPostIcon(UIView *root) {
    UIView *postRow = nil, *collRow = nil;
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger guard = 0;
    while (queue.count && guard++ < 800) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSString *t = BTBPPTextOf(v);
        if (t.length) {
            if (!postRow && (BTBPPContains(t, @"我的帖子") || BTBPPContains(t, @"我的贴子"))) postRow = v;
            else if (!collRow && BTBPPContains(t, @"我的收藏")) collRow = v;
        }
        if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
    }
    if (!postRow || !collRow) return;

    UIImage *icon = nil;
    UIView *holder = [collRow isKindOfClass:[UIButton class]] ? collRow : (collRow.superview ?: collRow);
    NSMutableArray *q2 = [NSMutableArray arrayWithObject:holder];
    NSUInteger g2 = 0;
    while (q2.count && g2++ < 40) {
        UIView *v = q2.firstObject;
        [q2 removeObjectAtIndex:0];
        if ([v isKindOfClass:[UIImageView class]] && ((UIImageView *)v).image) {
            icon = ((UIImageView *)v).image;
            break;
        }
        [q2 addObjectsFromArray:v.subviews];
    }
    if (!icon) return;

    UIView *ph = [postRow isKindOfClass:[UIButton class]] ? postRow : (postRow.superview ?: postRow);
    NSMutableArray *q3 = [NSMutableArray arrayWithObject:ph];
    NSUInteger g3 = 0;
    while (q3.count && g3++ < 40) {
        UIView *v = q3.firstObject;
        [q3 removeObjectAtIndex:0];
        if ([v isKindOfClass:[UIImageView class]]) {
            ((UIImageView *)v).image = icon;
            BTBLogEvent(@"[personal] 我的帖子图标已对齐我的收藏");
            break;
        }
        [q3 addObjectsFromArray:v.subviews];
    }
}

#pragma mark - 视图树采样（仅 DebugLog）

static void BTBPPDumpTree(UIView *root, int depth, NSUInteger *budget, NSMutableString *out) {
    if (!root || depth > 3 || *budget == 0) return;
    (*budget)--;
    NSString *t = BTBPPTextOf(root);
    [out appendFormat:@"%*s%@ %.0fx%.0f@%.0f,%.0f%@%@\n", depth * 2, "",
                      NSStringFromClass([root class]),
                      root.bounds.size.width, root.bounds.size.height,
                      root.frame.origin.x, root.frame.origin.y,
                      root.hidden ? @"[hidden]" : @"",
                      t.length ? [NSString stringWithFormat:@"「%@」", t] : @""];
    for (UIView *s in root.subviews) BTBPPDumpTree(s, depth + 1, budget, out);
}

#pragma mark - 主流程

static void BTBPPApply(id host, UIView *root) {
    if (!BTBSlimPersonal || !host || !root) return;

    NSNumber *n = objc_getAssociatedObject(host, &kBTBPPCountKey);
    NSInteger cnt = n ? n.integerValue : 0;
    if (cnt >= 3) return;
    objc_setAssociatedObject(host, &kBTBPPCountKey, @(cnt + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSArray *black = BTBPPBlacklist();
    NSArray *keep = BTBPPKeepTitles();
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger guard = 0;
    BOOL hidCapsule = NO;
    while (queue.count && guard++ < 900) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSString *t = BTBPPTextOf(v);
        if (t.length) {
            if (BTBPPContains(t, @"创作中心")) {
                hidCapsule = BTBPPHideCapsule(v, root) || hidCapsule;
            } else if (BTBPPMatches(t, black) && !BTBPPMatches(t, keep)) {
                /* 「更多」只认完全相等的文案，避免误伤正文 */
                BOOL more = BTBPPContains(t, @"更多") && ![t isEqualToString:@"更多"];
                if (!more) BTBPPHideRow(v, root);
            }
        }
        if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
    }

    BTBPPAlignPostIcon(root);

    if (BTBDebugLog) {
        NSUInteger budget = 160;
        NSMutableString *out = [NSMutableString stringWithFormat:@"[personal] 视图树采样 %@\n",
                                NSStringFromClass([host class])];
        BTBPPDumpTree(root, 0, &budget, out);
        BTBLogAlways(@"[personal] %@", out);
    }
    BTBLogAlways(@"[personal] 第 %ld 轮整形 host=%@ capsule=%d",
                 (long)cnt + 1, NSStringFromClass([host class]), hidCapsule);
}

#pragma mark - 钩子

static void BTBPPForward(id self, SEL _cmd, BOOL hasArg, BOOL arg) {
    NSString *key = [NSString stringWithFormat:@"%@|%@",
                     NSStringFromClass([self class]), NSStringFromSelector(_cmd)];
    NSValue *v = [gBTBPPOrig objectForKey:key];
    if (!v) return;
    if (hasArg) ((void(*)(id, SEL, BOOL))[v pointerValue])(self, _cmd, arg);
    else        ((void(*)(id, SEL))[v pointerValue])(self, _cmd);
}

static void btb_pp_layout(id self, SEL _cmd) {
    BTBPPForward(self, _cmd, NO, NO);
    UIView *root = [self isKindOfClass:[UIViewController class]] ? ((UIViewController *)self).view : self;
    BTBPPApply(self, root);
}

static void btb_pp_appear(id self, SEL _cmd, BOOL animated) {
    BTBPPForward(self, _cmd, YES, animated);
    UIView *root = [self isKindOfClass:[UIViewController class]] ? ((UIViewController *)self).view : self;
    BTBPPApply(self, root);
}

void BTBInstallPersonalHooks(void) {
    gBTBPPOrig = [NSMutableDictionary dictionary];
    NSArray *names = @[@"TBCDynamicPersonalViewController",
                       @"TBCRebornPersonalHomeViewController",
                       @"TBCRebornPersonalTabController",
                       @"TBCDynamicPersonalFunctionsView"];
    NSInteger installed = 0;
    for (NSString *name in names) {
        Class c = NSClassFromString(name);
        if (!c) { BTBLogAlways(@"[personal] 无类 %@，跳过", name); continue; }
        for (NSString *selName in @[@"viewDidLayoutSubviews", @"layoutSubviews", @"viewDidAppear:"]) {
            SEL s = NSSelectorFromString(selName);
            Method m = class_getInstanceMethod(c, s);
            if (!m) continue;
            IMP orig = method_getImplementation(m);
            if (orig == (IMP)btb_pp_layout || orig == (IMP)btb_pp_appear) continue;
            gBTBPPOrig[[NSString stringWithFormat:@"%@|%@", name, selName]] =
                [NSValue valueWithPointer:orig];
            IMP imp = [selName isEqualToString:@"viewDidAppear:"] ? (IMP)btb_pp_appear
                                                                  : (IMP)btb_pp_layout;
            /* 继承来的方法（如 UIView 的 layoutSubviews）必须在本类新增覆盖，
               否则 method_setImplementation 会改到父类，影响整个 App */
            if (!class_addMethod(c, s, imp, method_getTypeEncoding(m))) {
                method_setImplementation(m, imp);
            }
            installed++;
        }
    }
    BTBLogAlways(@"[personal] 钩子安装 %ld 个方法", (long)installed);
}
