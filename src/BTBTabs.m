/*
 * BTBTabs.m —— 去掉底栏「频道」(12.0.3 实测：「视频」已改名为「频道」)，并把剩下的 Tab 重新平均排版（v1.2.1）
 *
 * 12.0.3 的底栏有两种可能形态：
 *   A) UITabBarController 结构：viewControllers 就是底栏项；
 *   B) 自绘底栏：TBCTabBar / BBAMultiTabBar / BBAMultiTabItemView 等手写视图，
 *      「视频」只是其中一个 item view，改 viewControllers 完全无效。
 * 两条路都做：数据层过滤 + 视觉层按文字移除并等分重排 + 屏幕下部兜底隐藏。
 *
 * v1.2.1 修掉 1.2.0 的致命问题：钩子里改 frame 会再触发 layout，形成
 * btb_tab_layout 无限自我递归 → 栈撑爆 SIGSEGV（用户崩溃日志已见）。
 * 现在三重保护：
 *   1) __thread 深度计数，重入时只调用原实现、不再做任何改造；
 *   2) 原始 IMP 存在「类关联对象」里，不再每次调用拼 stringWithFormat 去查字典；
 *   3) 每个控制器实例最多改造 2 轮，且 frame 相同就不写（写 frame 才触发重排）。
 */
#import "BTBCommon.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <UIKit/UIKit.h>

BOOL BTBHideVideoTab = YES;

static char kBTBTabLayoutOrigKey;
static char kBTBTabAppearOrigKey;
static char kBTBTabPassKey;
static __thread int gBTBTabDepth = 0;
static NSMutableArray *gBTBTabClasses = nil;
static BOOL gBTBTabNotTabBarLogged = NO;
static BOOL gBTBTabVisualLogged = NO;
static IMP gBTBTabOrigSetVCs = NULL;

#pragma mark - 判定与过滤

static NSString *BTBTabTextOfVC(UIViewController *vc) {
    NSString *t = nil;
    @try { t = vc.tabBarItem.title; } @catch (NSException *e) { t = nil; }
    if (![t isKindOfClass:[NSString class]] || t.length == 0) {
        @try { t = vc.title; } @catch (NSException *e) { t = nil; }
    }
    return [t isKindOfClass:[NSString class]] ? t : nil;
}

/* 12.0.3 实测底栏为：首页 / 进吧 / 频道 / 消息 / 我的 —— 要去掉的是「频道」，
   「视频」只是老版本的说法，两个都认，避免以后版本改名。 */
static NSString *BTBTabLabelIn(UIView *v, int depth) {
    if (!v || depth > 3) return nil;
    if ([v isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)v).text;
        if (t.length) return t;
    }
    if ([v isKindOfClass:[UIButton class]]) {
        NSString *t = [((UIButton *)v) titleForState:UIControlStateNormal];
        if (t.length) return t;
    }
    for (UIView *s in v.subviews) {
        NSString *r = BTBTabLabelIn(s, depth + 1);
        if (r) return r;
    }
    return nil;
}

@interface BTBTabBarVerify : NSObject
@end

static BOOL BTBTabBlockedText(NSString *t) {
    if (!t.length) return NO;
    if ([t isEqualToString:@"频道"]) return YES;
    if ([t isEqualToString:@"视频"]) return YES;
    return NO;
}

static BOOL BTBTabVCIsVideo(UIViewController *vc) {
    if (![vc isKindOfClass:[UIViewController class]]) return NO;
    NSString *cn = NSStringFromClass([vc class]);
    if ([cn rangeOfString:@"Video"].location != NSNotFound) return YES;
    if ([cn rangeOfString:@"Channel"].location != NSNotFound) return YES;
    NSString *t = BTBTabTextOfVC(vc);
    return BTBTabBlockedText(t);
}

static NSArray *BTBTabFilteredVCs(NSArray *vcs) {
    if (!BTBHideVideoTab) return vcs;
    if (![vcs isKindOfClass:[NSArray class]] || vcs.count < 2) return vcs;

    NSMutableArray *out = [NSMutableArray arrayWithCapacity:vcs.count];
    BOOL changed = NO;
    for (id vc in vcs) {
        if (BTBTabVCIsVideo(vc)) {
            changed = YES;
            BTBLogEvent(@"[tab] 移除底栏项：%@", NSStringFromClass([vc class]));
            continue;
        }
        [out addObject:vc];
    }
    return changed ? out : vcs;
}

#pragma mark - 数据层

static char kBTBTabReportKey;
static BOOL gBTBTabDataLayerEnabled = NO;
void BTBInstallSelectProbe(void);
static BOOL gBTBTabDataOffLogged = NO;

/* 每个底栏类首次进入时打一条结构日志：有多少项、每项标题是什么。
   没有这条，就只能靠猜「视频」到底叫什么、在哪一层。 */
static void BTBTabReport(id tb) {
    if (objc_getAssociatedObject(tb, &kBTBTabReportKey)) return;
    objc_setAssociatedObject(tb, &kBTBTabReportKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableArray *titles = [NSMutableArray array];
    if ([tb respondsToSelector:@selector(viewControllers)]) {
        NSArray *vcs = ((NSArray *(*)(id, SEL))objc_msgSend)(tb, @selector(viewControllers));
        for (id vc in vcs) {
            NSString *t = nil;
            @try { t = [vc tabBarItem].title; } @catch (NSException *e) {}
            NSString *cn = NSStringFromClass([vc class]);
            [titles addObject:[NSString stringWithFormat:@"%@(%@)", t ?: @"-", cn]];
        }
    }
    NSMutableArray *barTexts = [NSMutableArray array];
    UIView *v = [tb isKindOfClass:[UIViewController class]] ? ((UIViewController *)tb).view : nil;
    if (v) {
        NSMutableArray *q = [NSMutableArray arrayWithObject:v];
        NSUInteger guard = 0;
        while (q.count && guard++ < 600 && barTexts.count < 12) {
            UIView *n = q.firstObject;
            [q removeObjectAtIndex:0];
            NSString *t = nil;
            if ([n isKindOfClass:[UILabel class]]) t = ((UILabel *)n).text;
            else if ([n isKindOfClass:[UIButton class]]) t = [((UIButton *)n) titleForState:UIControlStateNormal];
            if (t.length) {
                CGRect r = [n convertRect:n.bounds toView:v];
                if (CGRectGetMidY(r) > v.bounds.size.height * 0.60)
                    [barTexts addObject:t];
            }
            if (n.subviews.count) [q addObjectsFromArray:n.subviews];
        }
    }
    BTBLogAlways(@"[tab] 结构 cls=%@ vcs=%lu [%@] 下部文字=[%@]",
                 NSStringFromClass([tb class]), (unsigned long)titles.count,
                 [titles componentsJoinedByString:@","],
                 [barTexts componentsJoinedByString:@","]);
}

static void BTBTabApply(id tb) {
    if (!BTBHideVideoTab || !tb) return;
    BTBTabReport(tb);
    if (![tb respondsToSelector:@selector(viewControllers)] ||
        ![tb respondsToSelector:@selector(setViewControllers:animated:)]) {
        if (!gBTBTabNotTabBarLogged) {
            gBTBTabNotTabBarLogged = YES;
            BTBLogAlways(@"[tab] 底栏不是 UITabBarController 结构（%@），只走视觉层",
                         NSStringFromClass([tb class]));
        }
        return;
    }

    NSArray *cur = ((NSArray *(*)(id, SEL))objc_msgSend)(tb, @selector(viewControllers));
    if (![cur isKindOfClass:[NSArray class]] || cur.count == 0) return;

    /* 1.2.5：不再删 viewControllers。TBCTabBarController 的底栏是 TBCTabBar 自绘
       （tbcTabBar / myTabBtn / jumpToVideoTab: 都按固定下标走），删掉一项会让
       下标整体左移 —— 点「我的」会跳到「消息」。所以只做视觉层：隐藏那一项 + 重排。 */
    if (!gBTBTabDataLayerEnabled) {
        if (!gBTBTabDataOffLogged) {
            gBTBTabDataOffLogged = YES;
            BTBLogAlways(@"[tab] 数据层过滤停用（自绘 TBCTabBar，删 VC 会错位下标），只走视觉层");
        }
        return;
    }

    BOOL hasVideo = NO;
    for (id vc in cur) { if (BTBTabVCIsVideo(vc)) { hasVideo = YES; break; } }
    if (!hasVideo) return;

    NSUInteger sel = 0;
    if ([tb respondsToSelector:@selector(selectedIndex)]) {
        sel = ((NSUInteger(*)(id, SEL))objc_msgSend)(tb, @selector(selectedIndex));
    }
    id selVC = (sel < cur.count) ? [cur objectAtIndex:sel] : nil;

    NSArray *nv = BTBTabFilteredVCs(cur);
    if (nv.count == 0 || nv.count == cur.count) return;

    ((void(*)(id, SEL, NSArray *, BOOL))objc_msgSend)(tb, @selector(setViewControllers:animated:), nv, NO);

    NSUInteger newSel = 0;
    if (selVC) {
        NSUInteger idx = [nv indexOfObjectIdenticalTo:selVC];
        if (idx != NSNotFound) newSel = idx;
    }
    if (newSel < nv.count && [tb respondsToSelector:@selector(setSelectedIndex:)]) {
        ((void(*)(id, SEL, NSUInteger))objc_msgSend)(tb, @selector(setSelectedIndex:), newSel);
    }
    BTBLogEvent(@"[tab] 数据层去「频道」：%lu -> %lu 项（选中 %lu）",
                (unsigned long)cur.count, (unsigned long)nv.count, (unsigned long)newSel);
}

#pragma mark - 视觉层

/* 从文字节点往上找「底栏容器」和「它下面那个 item 视图」 */
static BOOL BTBTabLocateItem(UIView *leaf, UIView *root, UIView **outBar, UIView **outItem) {
    CGFloat rootW = root.bounds.size.width, rootH = root.bounds.size.height;
    UIView *node = leaf;
    for (int i = 0; i < 8; i++) {
        UIView *p = node.superview;
        if (!p || p == root) break;
        CGRect r = [p convertRect:p.bounds toView:root];
        CGFloat h = p.bounds.size.height, w = p.bounds.size.width;
        if (h >= 28.0 && h <= 140.0 && w >= rootW * 0.66 &&
            CGRectGetMidY(r) > rootH * 0.60) {
            if (outBar) *outBar = p;
            if (outItem) *outItem = node;
            return YES;
        }
        node = p;
    }
    return NO;
}

static NSComparisonResult BTBTabByX(id a, id b, void *ctx) {
    CGFloat ax = ((UIView *)a).frame.origin.x, bx = ((UIView *)b).frame.origin.x;
    if (ax < bx) return NSOrderedAscending;
    if (ax > bx) return NSOrderedDescending;
    return NSOrderedSame;
}

static void BTBTabRedistribute(UIView *bar) {
    NSMutableArray *items = [NSMutableArray array];
    CGFloat barW = bar.bounds.size.width, barH = bar.bounds.size.height;
    for (UIView *s in bar.subviews) {
        if (s.hidden || s.alpha < 0.05) continue;
        if (s.bounds.size.height < barH * 0.5) continue;
        if (s.bounds.size.width < 10.0) continue;
        /* 只认「单项」宽度的子视图：整条背景 / 容器宽接近底栏，混进来会被切成一格 */
        if (s.frame.size.width > barW * 0.45) continue;
        [items addObject:s];
    }
    [items sortUsingFunction:BTBTabByX context:NULL];   /* 按屏幕上的左右顺序重排，不按 subviews 顺序 */
    if (items.count < 2) return;
    CGFloat w = bar.bounds.size.width / (CGFloat)items.count;
    for (NSUInteger i = 0; i < items.count; i++) {
        UIView *it = [items objectAtIndex:i];
        /* 只改横向：宽高是 UITabBar 自己给自己的（实测 71x48），
           强行改成 94x83 会让按钮变宽但图标/文字仍留在旧位置，反而更像「没排版」 */
        CGRect target = CGRectMake(w * (CGFloat)i, it.frame.origin.y, w, it.frame.size.height);
        if (CGRectEqualToRect(it.frame, target)) continue;   /* 相同就不写，避免再触发 layout */
        it.frame = target;
    }
    if ([bar isKindOfClass:[UIScrollView class]]) {
        UIScrollView *sv = (UIScrollView *)bar;
        CGSize cs = bar.bounds.size;
        if (!CGSizeEqualToSize(sv.contentSize, cs)) sv.contentSize = cs;
        if (!CGPointEqualToPoint(sv.contentOffset, CGPointZero)) sv.contentOffset = CGPointZero;
    }
    if (!gBTBTabVisualLogged) {
        gBTBTabVisualLogged = YES;
        BTBLogAlways(@"[tab] 视觉层等分重排 %lu 项，单项宽 %.0f bar=%@",
                     (unsigned long)items.count, w, NSStringFromClass([bar class]));
    }
}


/* 真正的去项：UITabBar 自己的 items 数组删一项，UIKit 会自己把 4 项等分排好。
   只隐藏 UITabBarButton 是没用的 —— UITabBar 每次 layout 都会重新摆 5 个按钮，
   洞留在原地，这正是 1.2.5 日志里"移除成功"但界面没排版的原因。 */
static BOOL BTBTabDropBarItem(UIView *bar, UIView *button) {
    if (!bar || ![bar respondsToSelector:@selector(items)]) return NO;
    NSArray *items = nil;
    @try { items = ((NSArray *(*)(id, SEL))objc_msgSend)(bar, @selector(items)); }
    @catch (NSException *e) { BTBLogAlways(@"[tab] 读 items 异常：%@", e.reason); return NO; }
    if (![items isKindOfClass:[NSArray class]]) return NO;

    NSMutableArray *btns = [NSMutableArray array];
    for (UIView *s in bar.subviews) {
        if ([NSStringFromClass([s class]) rangeOfString:@"TabBarButton"].location != NSNotFound)
            [btns addObject:s];
    }
    [btns sortUsingFunction:BTBTabByX context:NULL];

    NSMutableArray *titles = [NSMutableArray array];
    for (id it in items) {
        id t = nil;
        @try { if ([it respondsToSelector:@selector(title)]) t = ((id(*)(id, SEL))objc_msgSend)(it, @selector(title)); }
        @catch (NSException *e) {}
        [titles addObject:[t isKindOfClass:[NSString class]] ? t : @"-"];
    }
    NSUInteger idx = [btns indexOfObjectIdenticalTo:button];
    BTBLogAlways(@"[tab] items 诊断 bar=%@ items=%lu 按钮=%lu 按钮序=%ld item标题=[%@]",
                 NSStringFromClass([bar class]), (unsigned long)items.count,
                 (unsigned long)btns.count, (long)(idx == NSNotFound ? -1 : (long)idx),
                 [titles componentsJoinedByString:@","]);
    if (items.count < 2 || idx == NSNotFound || idx >= items.count) return NO;

    /* 校验：该下标上的 item 标题必须就是要删的那一项 */
    NSString *want = BTBTabLabelIn(button, 0);
    NSString *got = [titles objectAtIndex:idx];
    if (want.length && got.length && ![got isEqualToString:want] && ![got isEqualToString:@"-"]) {
        NSUInteger alt = [titles indexOfObject:want];
        if (alt == NSNotFound) return NO;
        BTBLogAlways(@"[tab] items 顺序与按钮不一致（第 %lu 项是「%@」），改删第 %lu 项「%@」",
                     (unsigned long)idx, got, (unsigned long)alt, want);
        idx = alt;
    }

    NSMutableArray *nv = [items mutableCopy];
    [nv removeObjectAtIndex:idx];

    /* 先走 TBCTabBar 自己的 setItems:；它很可能为了内部 config 校验而抛异常，
       那就直接调用 UITabBar 的实现绕过去，让 UIKit 自己重排。 */
    BOOL ok = NO;
    @try {
        ((void(*)(id, SEL, NSArray *))objc_msgSend)(bar, @selector(setItems:), nv);
        ok = YES;
    } @catch (NSException *e) {
        BTBLogAlways(@"[tab] %@ setItems: 抛异常：%@，改走 UITabBar 实现",
                     NSStringFromClass([bar class]), e.reason);
    }
    if (!ok) {
        SEL sel = @selector(setItems:);
        IMP base = class_getMethodImplementation([UITabBar class], sel);
        if (base) {
            @try {
                ((void(*)(id, SEL, NSArray *))base)(bar, sel, nv);
                ok = YES;
            } @catch (NSException *e) {
                BTBLogAlways(@"[tab] UITabBar setItems: 也异常：%@", e.reason);
            }
        }
    }
    if (!ok) return NO;

    NSArray *after = nil;
    @try { after = ((NSArray *(*)(id, SEL))objc_msgSend)(bar, @selector(items)); } @catch (NSException *e) {}
    BTBLogAlways(@"[tab] items 删除完成：%lu -> %lu 项（删「%@」，UIKit 自己等分）",
                 (unsigned long)items.count,
                 (unsigned long)([after isKindOfClass:[NSArray class]] ? after.count : 0),
                 want ?: @"?");
    [NSTimer scheduledTimerWithTimeInterval:1.0 target:[BTBTabBarVerify class]
                                   selector:@selector(fire:) userInfo:nil repeats:NO];
    return YES;
}

static void BTBTabVisualApply(UIView *root) {
    if (!BTBHideVideoTab || !root) return;

    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger guard = 0;
    while (queue.count && guard++ < 900) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSString *t = nil;
        if ([v isKindOfClass:[UILabel class]]) t = ((UILabel *)v).text;
        else if ([v isKindOfClass:[UIButton class]])
            t = [((UIButton *)v) titleForState:UIControlStateNormal];

        if (BTBTabBlockedText(t)) {
            UIView *bar = nil, *item = nil;
            if (BTBTabLocateItem(v, root, &bar, &item) && bar && item) {
                item.hidden = YES;
                item.alpha = 0.0;
                BTBLogEvent(@"[tab] 视觉层移除底栏项「%@」 %@ %.0fx%.0f bar=%@",
                            t, NSStringFromClass([item class]),
                            item.bounds.size.width, item.bounds.size.height,
                            NSStringFromClass([bar class]));
                /* 先走 items 真删（有条目数组就删，交给 UIKit 排）；
                   没有条目数组的自绘栏才退回隐藏 + 手动等分 */
                if (!BTBTabDropBarItem(bar, item)) BTBTabRedistribute(bar);
                return;
            }
        }
        if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
    }

    /* 兜底：容器形态认不出来时，只要「视频」二字精确出现在屏幕下部，就把它上面两层隐藏 */
    UIView *win = root.window ?: root;
    NSMutableArray *q2 = [NSMutableArray arrayWithObject:root];
    NSUInteger g2 = 0;
    while (q2.count && g2++ < 900) {
        UIView *v = q2.firstObject;
        [q2 removeObjectAtIndex:0];
        NSString *t = nil;
        if ([v isKindOfClass:[UILabel class]]) t = ((UILabel *)v).text;
        else if ([v isKindOfClass:[UIButton class]])
            t = [((UIButton *)v) titleForState:UIControlStateNormal];
        if (BTBTabBlockedText(t)) {
            CGRect r = [v convertRect:v.bounds toView:win];
            if (CGRectGetMidY(r) > win.bounds.size.height * 0.78) {
                UIView *item = v.superview ?: v;
                UIView *outer = item.superview ?: item;
                UIView *target = (outer != root && outer.bounds.size.height < win.bounds.size.height * 0.3)
                                 ? outer : item;
                if (!target.hidden) {
                    target.hidden = YES;
                    target.alpha = 0.0;
                    BTBLogEvent(@"[tab] 兜底隐藏底栏「%@」 %@ %.0fx%.0f", t,
                                NSStringFromClass([target class]),
                                target.bounds.size.width, target.bounds.size.height);
                }
                return;
            }
        }
        if (v.subviews.count) [q2 addObjectsFromArray:v.subviews];
    }
}

#pragma mark - 延时复查（脱离 layout 过程再改一次，避免与宿主布局互相触发）

static char kBTBTabTimerKey;

@interface BTBTabRecheck : NSObject
@property (nonatomic, weak) UIViewController *host;
@property (nonatomic, assign) NSInteger ticks;
@end

@implementation BTBTabRecheck
- (void)tick:(NSTimer *)t {
    self.ticks += 1;
    UIViewController *h = self.host;
    if (!h || self.ticks > 6) {
        /* 收尾时必须把 host 上的 timer 关联清掉，否则下一次 layout 想再排复查会被
           "已经排过" 挡住，第二次切换底栏就再也不修了（1.2.4 之前一直有这个坑）。 */
        if (h) objc_setAssociatedObject(h, &kBTBTabTimerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [t invalidate];
        return;
    }
    if (gBTBTabDepth > 0) return;
    gBTBTabDepth = 1;
    @try {
        BTBTabApply(h);
        BTBTabVisualApply(h.view);
    } @catch (NSException *e) {}
    gBTBTabDepth = 0;
}
@end

static void BTBTabScheduleRecheck(UIViewController *host) {
    if (!host) return;
    if (objc_getAssociatedObject(host, &kBTBTabTimerKey)) return;
    BTBTabRecheck *rc = [[BTBTabRecheck alloc] init];
    rc.host = host;
    rc.ticks = 0;
    NSTimer *tm = [NSTimer scheduledTimerWithTimeInterval:0.20 target:rc
                                                  selector:@selector(tick:) userInfo:nil repeats:YES];
    objc_setAssociatedObject(host, &kBTBTabTimerKey, tm, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - 钩子

static IMP BTBTabOrigIMP(Class c, char *key) {
    for (Class k = c; k; k = class_getSuperclass(k)) {
        NSValue *v = objc_getAssociatedObject(k, key);
        if (v) return (IMP)[v pointerValue];
    }
    return NULL;
}

static void btb_tab_setVCs(id self, SEL _cmd, NSArray *vcs, BOOL animated) {
    NSArray *nv = gBTBTabDataLayerEnabled ? BTBTabFilteredVCs(vcs) : vcs;
    if (!gBTBTabOrigSetVCs) return;
    ((void(*)(id, SEL, NSArray *, BOOL))gBTBTabOrigSetVCs)(self, _cmd, nv, animated);
}

/* 每个控制器最多改造 2 轮 */
static BOOL BTBTabPassAllowed(id host) {
    if (![host isKindOfClass:[UIViewController class]]) return YES;
    NSNumber *n = objc_getAssociatedObject(host, &kBTBTabPassKey);
    NSInteger cnt = n ? n.integerValue : 0;
    if (cnt >= 2) return NO;
    objc_setAssociatedObject(host, &kBTBTabPassKey, @(cnt + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}



static void btb_tab_layout(id self, SEL _cmd) {
    /* 关键：深度必须在「调用原实现之前」置位。
       1.2.1 把它放在原实现之后，宿主 viewDidLayoutSubviews 内部再触发一次布局时
       会重新进到这里，此时 depth 仍是 0 → 原实现→钩子→原实现…无限递归，栈撑爆（崩溃日志已见）。 */
    if (gBTBTabDepth > 0) return;      /* 重入：连原实现一起跳过，彻底断链 */
    gBTBTabDepth = 1;
    @try {
        IMP orig = BTBTabOrigIMP(object_getClass(self), &kBTBTabLayoutOrigKey);
        if (orig) ((void(*)(id, SEL))orig)(self, _cmd);
        /* layout 里不改任何东西：只排一次延时复查，改动全部放到 layout 之外做，
           这样即使宿主在自己的布局里再触发布局，也不存在「改 frame → 再布局 → 再改」的回路 */
        if (BTBHideVideoTab && [self isKindOfClass:[UIViewController class]]) {
            BTBTabScheduleRecheck((UIViewController *)self);
        }
    } @catch (NSException *e) {
        BTBLogAlways(@"[tab] 改造异常：%@", e.reason);
    }
    gBTBTabDepth = 0;
}

static void btb_tab_appear(id self, SEL _cmd, BOOL animated) {
    if (gBTBTabDepth > 0) return;
    gBTBTabDepth = 1;
    @try {
        IMP orig = BTBTabOrigIMP(object_getClass(self), &kBTBTabAppearOrigKey);
        if (orig) ((void(*)(id, SEL, BOOL))orig)(self, _cmd, animated);
        if (BTBHideVideoTab && [self isKindOfClass:[UIViewController class]]) {
            BTBTabApply(self);
            BTBTabVisualApply(((UIViewController *)self).view);
            BTBTabScheduleRecheck((UIViewController *)self);
        }
    } @catch (NSException *e) {
        BTBLogAlways(@"[tab] 改造异常：%@", e.reason);
    }
    gBTBTabDepth = 0;
}

static BOOL BTBTabWantedClass(Class c) {
    if (!c) return NO;
    const char *raw = class_getName(c);
    if (!raw) return NO;
    NSString *name = [NSString stringWithUTF8String:raw];
    if (![name isKindOfClass:[NSString class]]) return NO;
    if ([name hasPrefix:@"_"]) return NO;
    if (!([name rangeOfString:@"TabBar"].location != NSNotFound ||
          [name rangeOfString:@"Tabbar"].location != NSNotFound)) return NO;
    Class vc = [UIViewController class];
    for (Class k = c; k; k = class_getSuperclass(k)) if (k == vc) return YES;
    return NO;
}

void BTBInstallTabHooks(void) {
    gBTBTabClasses = [NSMutableArray array];

    /* 数据层：TBCTabBarController 的 setViewControllers:animated: */
    Class tb = NSClassFromString(@"TBCTabBarController");
    if (tb) {
        SEL s = @selector(setViewControllers:animated:);
        Method m = class_getInstanceMethod(tb, s);
        if (m && method_getImplementation(m) != (IMP)btb_tab_setVCs) {
            gBTBTabOrigSetVCs = method_getImplementation(m);
            if (!class_addMethod(tb, s, (IMP)btb_tab_setVCs, method_getTypeEncoding(m))) {
                method_setImplementation(m, (IMP)btb_tab_setVCs);
            }
            BTBLogAlways(@"[tab] 数据层钩子已装：TBCTabBarController setViewControllers:");
        }
    } else {
        BTBLogAlways(@"[tab] 未找到 TBCTabBarController，只走视觉层");
    }

    /* 视觉层：枚举所有 TabBar 命名的控制器，原始 IMP 存进类关联对象 */
    int total = objc_getClassList(NULL, 0);
    if (total <= 0) return;
    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)total);
    if (!classes) return;
    total = objc_getClassList(classes, total);

    NSInteger installed = 0;
    for (int i = 0; i < total; i++) {
        Class c = classes[i];
        if (!BTBTabWantedClass(c)) continue;
        NSString *name = [NSString stringWithUTF8String:class_getName(c)];
        BOOL touched = NO;
        SEL sl = @selector(viewDidLayoutSubviews);
        Method ml = class_getInstanceMethod(c, sl);
        if (ml) {
            IMP orig = method_getImplementation(ml);
            if (orig != (IMP)btb_tab_layout) {
                objc_setAssociatedObject(c, &kBTBTabLayoutOrigKey,
                                         [NSValue valueWithPointer:orig],
                                         OBJC_ASSOCIATION_RETAIN);
                if (!class_addMethod(c, sl, (IMP)btb_tab_layout, method_getTypeEncoding(ml))) {
                    method_setImplementation(ml, (IMP)btb_tab_layout);
                }
                touched = YES;
                installed++;
            }
        }
        SEL sa = @selector(viewDidAppear:);
        Method ma = class_getInstanceMethod(c, sa);
        if (ma) {
            IMP orig = method_getImplementation(ma);
            if (orig != (IMP)btb_tab_appear) {
                objc_setAssociatedObject(c, &kBTBTabAppearOrigKey,
                                         [NSValue valueWithPointer:orig],
                                         OBJC_ASSOCIATION_RETAIN);
                if (!class_addMethod(c, sa, (IMP)btb_tab_appear, method_getTypeEncoding(ma))) {
                    method_setImplementation(ma, (IMP)btb_tab_appear);
                }
                touched = YES;
                installed++;
            }
        }
        if (touched) [gBTBTabClasses addObject:name];
    }
    free(classes);
    BTBLogAlways(@"[tab] 视觉层钩子安装 %ld 个类 / %ld 个方法：%@",
                 (long)gBTBTabClasses.count, (long)installed,
                 [gBTBTabClasses componentsJoinedByString:@","]);
    BTBInstallSelectProbe();
}

#pragma mark - 选中即取证：把「我的」页真实视图树抓出来

/* 之前 1.2.5 的日志里，「我的」页那 131 个类一条都没触发。与其继续加钩子猜，
   不如在切 Tab 的时候直接把那一刻的窗口视图树打出来 —— 谁渲染的、叫什么类、
   是原生还是 Flutter，一眼看得到。 */

static NSString *BTBProbeText(UIView *v) {
    if ([v isKindOfClass:[UILabel class]]) return ((UILabel *)v).text;
    if ([v isKindOfClass:[UIButton class]]) {
        NSString *t = [((UIButton *)v) titleForState:UIControlStateNormal];
        return t.length ? t : nil;
    }
    if ([v respondsToSelector:@selector(text)]) {
        @try {
            id t = ((id(*)(id, SEL))objc_msgSend)(v, @selector(text));
            if ([t isKindOfClass:[NSString class]]) return t;
        } @catch (NSException *e) {}
    }
    return nil;
}

static void BTBProbeDump(UIView *v, int depth, NSUInteger *budget, NSMutableString *out) {
    if (!v || *budget == 0 || depth > 10) return;
    (*budget)--;
    NSString *t = BTBProbeText(v);
    if (t.length > 20) t = [t substringToIndex:20];
    [out appendFormat:@"%*s%@ %@%.0fx%.0f@%.0f,%.0f%@\n", depth * 2, "",
                      NSStringFromClass([v class]), v.hidden ? @"[hid]" : @"",
                      v.frame.size.width, v.frame.size.height,
                      v.frame.origin.x, v.frame.origin.y,
                      t.length ? [NSString stringWithFormat:@"「%@」", t] : @""];
    for (UIView *s in v.subviews) BTBProbeDump(s, depth + 1, budget, out);
}

@interface BTBProbeDumpOnce : NSObject
@end

@implementation BTBProbeDumpOnce
+ (void)fire:(NSTimer *)t {
    [t invalidate];
    UIWindow *win = nil;
    @try {
        id app = ((id(*)(id, SEL))objc_msgSend)(objc_getClass("UIApplication"),
                                                sel_registerName("sharedApplication"));
        NSArray *wins = ((NSArray *(*)(id, SEL))objc_msgSend)(app, sel_registerName("windows"));
        win = [wins firstObject];
    } @catch (NSException *e) {}
    if (!win) return;
    NSUInteger budget = 700;
    NSMutableString *out = [NSMutableString stringWithString:@"[probe] 窗口视图树\n"];
    BTBProbeDump(win, 0, &budget, out);
    BTBLogAlways(@"[probe] %@", out);
}
@end

static void BTBProbeScheduleDump(NSUInteger idx) {
    static NSMutableSet *done = nil;   /* 每个 index 只抓一次 */
    if (!done) done = [NSMutableSet set];
    if (done.count >= 6) return;
    [done addObject:@(idx)];
    [NSTimer scheduledTimerWithTimeInterval:0.9 target:[BTBProbeDumpOnce class]
                                   selector:@selector(fire:) userInfo:nil repeats:NO];
}

static IMP gBTBTabSelectOrig = NULL;

static void btb_tab_selectIndex(id self, SEL _cmd, NSUInteger idx) {
    if (gBTBTabSelectOrig) ((void(*)(id, SEL, NSUInteger))gBTBTabSelectOrig)(self, _cmd, idx);
    static NSUInteger last = (NSUInteger)-1;
    if (idx == last) return;                     /* 启动期同一 index 会连发几次，别把预算吃光 */
    last = idx;
    BTBLogAlways(@"[tab] 选中 index=%lu（%@）", (unsigned long)idx, NSStringFromClass([self class]));
    BTBProbeScheduleDump(idx);
}

void BTBInstallSelectProbe(void) {
    Class c = objc_getClass("TBCTabBarController");
    if (!c) return;
    SEL sel = @selector(setSelectedIndex:);
    Method m = class_getInstanceMethod(c, sel);
    if (!m || method_getImplementation(m) == (IMP)btb_tab_selectIndex) return;
    gBTBTabSelectOrig = method_getImplementation(m);
    if (!class_addMethod(c, sel, (IMP)btb_tab_selectIndex, method_getTypeEncoding(m)))
        method_setImplementation(m, (IMP)btb_tab_selectIndex);
    BTBLogAlways(@"[tab] 选中探针已装（TBCTabBarController setSelectedIndex:）");
}

#pragma mark - 删除后的自查（确认 TBCTabBar 没把项又加回来）

@implementation BTBTabBarVerify
+ (void)fire:(NSTimer *)t {
    [t invalidate];
    UIWindow *win = nil;
    @try {
        id app = ((id(*)(id, SEL))objc_msgSend)(objc_getClass("UIApplication"),
                                                sel_registerName("sharedApplication"));
        NSArray *wins = ((NSArray *(*)(id, SEL))objc_msgSend)(app, sel_registerName("windows"));
        win = [wins firstObject];
    } @catch (NSException *e) {}
    UIView *bar = nil;
    for (UIView *v in win.subviews) {
        for (UIView *d in v.subviews) {
            for (UIView *e in d.subviews) {
                for (UIView *f in e.subviews) {
                    if ([NSStringFromClass([f class]) rangeOfString:@"TabBar"].location != NSNotFound &&
                        [f respondsToSelector:@selector(items)]) { bar = f; break; }
                }
                if (bar) break;
            }
            if (bar) break;
        }
        if (bar) break;
    }
    if (!bar) return;
    NSArray *items = nil;
    @try { items = ((NSArray *(*)(id, SEL))objc_msgSend)(bar, @selector(items)); } @catch (NSException *e) {}
    NSMutableArray *btns = [NSMutableArray array];
    NSMutableArray *names = [NSMutableArray array];
    for (UIView *sv in bar.subviews) {
        if ([NSStringFromClass([sv class]) rangeOfString:@"TabBarButton"].location == NSNotFound) continue;
        [btns addObject:sv];
        NSString *t = BTBTabLabelIn(sv, 0);
        [names addObject:[NSString stringWithFormat:@"%@@%.0f%@", t ?: @"?", sv.frame.origin.x,
                          sv.hidden ? @"(hid)" : @""]];
    }
    BTBLogAlways(@"[tab] 自查 bar=%@ items=%lu 按钮=%lu [%@]",
                 NSStringFromClass([bar class]),
                 (unsigned long)([items isKindOfClass:[NSArray class]] ? items.count : 0),
                 (unsigned long)btns.count, [names componentsJoinedByString:@","]);
}
@end
