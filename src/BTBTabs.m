/*
 * BTBTabs.m —— 去掉底栏「视频」，并把剩下的 Tab 重新平均排版（v1.2.0）
 *
 * 12.0.3 的底栏有两种可能形态，v1.1.0 只处理了第一种，导致用户实测「没生效」：
 *   A) UITabBarController 结构：viewControllers 就是底栏项（v1.1.0 的做法，保留）；
 *   B) 自绘底栏：TBCTabBar / BBAMultiTabBar / BBAMultiTabItemView 等手写视图，
 *      「视频」是其中一个 item view（甚至可能是 myTabBtn 那种独立按钮），
 *      改 viewControllers 完全无效。
 * 所以 v1.2.0 增加一条纯视觉兜底：在任何 tab-bar 形态的控制器布局完成后，
 * 在底栏区域里按「文字含视频」找到那个 item view，隐藏它，再把同级的其余 item
 * 等分重排。视觉兜底与数据层过滤互不影响，哪条命中都能让用户看到 4 个等分项。
 */
#import "BTBCommon.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <UIKit/UIKit.h>

BOOL BTBHideVideoTab = YES;

static IMP gBTBTabOrigSetVCs = NULL;
static NSMutableDictionary *gBTBTabOrig = nil;
static NSMutableArray *gBTBTabClasses = nil;
static BOOL gBTBTabNotTabBarLogged = NO;
static BOOL gBTBTabVisualLogged = NO;
static BOOL gBTBTabApplying = NO;

#pragma mark - 判定与过滤

static NSString *BTBTabTextOfVC(UIViewController *vc) {
    NSString *t = nil;
    @try { t = vc.tabBarItem.title; } @catch (NSException *e) { t = nil; }
    if (![t isKindOfClass:[NSString class]] || t.length == 0) {
        @try { t = vc.title; } @catch (NSException *e) { t = nil; }
    }
    return [t isKindOfClass:[NSString class]] ? t : nil;
}

static BOOL BTBTabVCIsVideo(UIViewController *vc) {
    if (![vc isKindOfClass:[UIViewController class]]) return NO;
    NSString *cn = NSStringFromClass([vc class]);
    if ([cn rangeOfString:@"Video"].location != NSNotFound) return YES;
    NSString *t = BTBTabTextOfVC(vc);
    if (t && [t rangeOfString:@"视频"].location != NSNotFound) return YES;
    return NO;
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

#pragma mark - 数据层：UITabBarController 形态

static void BTBTabApplyInner(id tb);

static void BTBTabApply(id tb) {
    if (!BTBHideVideoTab || !tb) return;
    if (gBTBTabApplying) return;
    gBTBTabApplying = YES;
    BTBTabApplyInner(tb);
    gBTBTabApplying = NO;
}

static void BTBTabApplyInner(id tb) {
    if (![tb respondsToSelector:@selector(viewControllers)] ||
        ![tb respondsToSelector:@selector(setViewControllers:animated:)]) {
        if (!gBTBTabNotTabBarLogged) {
            gBTBTabNotTabBarLogged = YES;
            BTBLogAlways(@"[tab] 底栏不是 UITabBarController 结构（%@），走视觉兜底",
                         NSStringFromClass([tb class]));
        }
        return;
    }

    NSArray *cur = ((NSArray *(*)(id, SEL))objc_msgSend)(tb, @selector(viewControllers));
    if (![cur isKindOfClass:[NSArray class]] || cur.count == 0) return;

    BOOL hasVideo = NO;
    for (id vc in cur) { if (BTBTabVCIsVideo(vc)) { hasVideo = YES; break; } }
    if (!hasVideo) return;

    NSUInteger sel = 0;
    if ([tb respondsToSelector:@selector(selectedIndex)]) {
        sel = ((NSUInteger(*)(id, SEL))objc_msgSend)(tb, @selector(selectedIndex));
    }
    id selVC = (sel < cur.count) ? [cur objectAtIndex:sel] : nil;

    NSArray *nv = BTBTabFilteredVCs(cur);
    if (nv.count == 0) return;

    ((void(*)(id, SEL, NSArray *, BOOL))objc_msgSend)(tb, @selector(setViewControllers:animated:), nv, NO);

    NSUInteger newSel = 0;
    if (selVC) {
        NSUInteger idx = [nv indexOfObjectIdenticalTo:selVC];
        if (idx != NSNotFound) newSel = idx;
    }
    if ([tb respondsToSelector:@selector(setSelectedIndex:)]) {
        ((void(*)(id, SEL, NSUInteger))objc_msgSend)(tb, @selector(setSelectedIndex:), newSel);
    }

    /* 让宿主的自定义底栏重新排版 */
    NSArray *relayout = @[@"layoutTabBarUI", @"relayoutAllTabsVC", @"layoutTabbar",
                          @"layoutFirstTabVC", @"layoutBadge"];
    for (NSString *name in relayout) {
        SEL s = NSSelectorFromString(name);
        if ([tb respondsToSelector:s]) {
            @try { ((void(*)(id, SEL))objc_msgSend)(tb, s); } @catch (NSException *e) {}
        }
    }
    @try {
        UITabBar *bar = ((UITabBar *(*)(id, SEL))objc_msgSend)(tb, @selector(tabBar));
        [bar setNeedsLayout];
        [bar layoutIfNeeded];
    } @catch (NSException *e) {}

    BTBLogEvent(@"[tab] 底栏重排完成：%lu -> %lu 项（选中 %lu）",
                (unsigned long)cur.count, (unsigned long)nv.count, (unsigned long)newSel);
}

#pragma mark - 视觉层：自绘底栏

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

        if (t.length && [t rangeOfString:@"视频"].location != NSNotFound) {
            UIView *bar = nil, *item = nil;
            if (BTBTabLocateItem(v, root, &bar, &item) && bar && item && !item.hidden) {
                item.hidden = YES;
                item.alpha = 0.0;
                BTBLogEvent(@"[tab] 视觉移除底栏项「%@」 %@ %.0fx%.0f bar=%@ %.0fx%.0f",
                            t, NSStringFromClass([item class]),
                            item.bounds.size.width, item.bounds.size.height,
                            NSStringFromClass([bar class]),
                            bar.bounds.size.width, bar.bounds.size.height);
                /* 同级 item 等分重排 */
                NSMutableArray *items = [NSMutableArray array];
                for (UIView *s in bar.subviews) {
                    if (s.hidden || s.alpha < 0.05) continue;
                    if (s.bounds.size.height < bar.bounds.size.height * 0.5) continue;
                    if (s.bounds.size.width < 10.0) continue;
                    [items addObject:s];
                }
                if (items.count >= 2) {
                    CGFloat w = bar.bounds.size.width / (CGFloat)items.count;
                    CGFloat h = bar.bounds.size.height;
                    for (NSUInteger i = 0; i < items.count; i++) {
                        UIView *it = [items objectAtIndex:i];
                        it.frame = CGRectMake(w * (CGFloat)i, it.frame.origin.y, w, h);
                    }
                    if ([bar isKindOfClass:[UIScrollView class]]) {
                        ((UIScrollView *)bar).contentSize = bar.bounds.size;
                        ((UIScrollView *)bar).contentOffset = CGPointZero;
                    }
                    if (!gBTBTabVisualLogged) {
                        gBTBTabVisualLogged = YES;
                        BTBLogAlways(@"[tab] 底栏视觉重排 %lu 项，单项宽 %.0f",
                                     (unsigned long)items.count, w);
                    }
                }
                return; /* 一轮只处理一个底栏 */
            }
        }
        if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
    }

    /* 兜底：底栏容器形态认不出来时，只要「视频」二字精确出现在屏幕下部，就把它所在的两层隐藏 */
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
        if (t.length && [t isEqualToString:@"视频"]) {
            CGRect r = [v convertRect:v.bounds toView:win];
            if (CGRectGetMidY(r) > win.bounds.size.height * 0.78) {
                UIView *item = v.superview ?: v;
                UIView *outer = item.superview ?: item;
                UIView *target = (outer != root && outer.bounds.size.height < win.bounds.size.height * 0.3)
                                 ? outer : item;
                if (!target.hidden) {
                    target.hidden = YES;
                    target.alpha = 0.0;
                    BTBLogEvent(@"[tab] 兜底隐藏底栏「视频」 %@ %.0fx%.0f",
                                NSStringFromClass([target class]),
                                target.bounds.size.width, target.bounds.size.height);
                }
                return;
            }
        }
        if (v.subviews.count) [q2 addObjectsFromArray:v.subviews];
    }
}

#pragma mark - 钩子

static void btb_tab_setVCs(id self, SEL _cmd, NSArray *vcs, BOOL animated) {
    NSArray *nv = BTBTabFilteredVCs(vcs);
    if (!gBTBTabOrigSetVCs) return;
    ((void(*)(id, SEL, NSArray *, BOOL))gBTBTabOrigSetVCs)(self, _cmd, nv, animated);
}

static void btb_tab_layout(id self, SEL _cmd) {
    NSValue *v = [gBTBTabOrig objectForKey:
                  [NSString stringWithFormat:@"%@|%@", NSStringFromClass([self class]),
                   NSStringFromSelector(_cmd)]];
    if (v) ((void(*)(id, SEL))[v pointerValue])(self, _cmd);

    if ([self isKindOfClass:[UIViewController class]]) {
        UIViewController *vc = (UIViewController *)self;
        BTBTabApply(self);
        BTBTabVisualApply(vc.view);
    } else if ([self isKindOfClass:[UIView class]]) {
        BTBTabVisualApply((UIView *)self);
    }
}

static void btb_tab_appear(id self, SEL _cmd, BOOL animated) {
    NSValue *v = [gBTBTabOrig objectForKey:
                  [NSString stringWithFormat:@"%@|%@", NSStringFromClass([self class]),
                   NSStringFromSelector(_cmd)]];
    if (v) ((void(*)(id, SEL, BOOL))[v pointerValue])(self, _cmd, animated);
    if ([self isKindOfClass:[UIViewController class]]) {
        BTBTabApply(self);
        BTBTabVisualApply(((UIViewController *)self).view);
    }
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
    gBTBTabOrig = [NSMutableDictionary dictionary];
    gBTBTabClasses = [NSMutableArray array];

    /* 数据层：TBCTabBarController 的 setViewControllers:animated: */
    Class tb = NSClassFromString(@"TBCTabBarController");
    if (tb) {
        SEL s = @selector(setViewControllers:animated:);
        Method m = class_getInstanceMethod(tb, s);
        if (m) {
            gBTBTabOrigSetVCs = method_getImplementation(m);
            if (class_addMethod(tb, s, (IMP)btb_tab_setVCs, method_getTypeEncoding(m))) {
                /* 继承来的，已在本类新增覆盖 */
            } else {
                method_setImplementation(m, (IMP)btb_tab_setVCs);
            }
            BTBLogAlways(@"[tab] 数据层钩子已装：TBCTabBarController setViewControllers:");
        }
    } else {
        BTBLogAlways(@"[tab] 未找到 TBCTabBarController（改走视觉兜底）");
    }

    /* 视觉层：枚举所有 TabBar 命名的控制器 */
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
        for (NSString *selName in @[@"viewDidLayoutSubviews", @"viewDidAppear:"]) {
            SEL s = NSSelectorFromString(selName);
            Method m = class_getInstanceMethod(c, s);
            if (!m) continue;
            IMP orig = method_getImplementation(m);
            BOOL isAppear = [selName isEqualToString:@"viewDidAppear:"];
            if (orig == (IMP)btb_tab_layout || orig == (IMP)btb_tab_appear) continue;
            gBTBTabOrig[[NSString stringWithFormat:@"%@|%@", name, selName]] =
                [NSValue valueWithPointer:orig];
            IMP imp = isAppear ? (IMP)btb_tab_appear : (IMP)btb_tab_layout;
            if (!class_addMethod(c, s, imp, method_getTypeEncoding(m))) {
                method_setImplementation(m, imp);
            }
            touched = YES;
            installed++;
        }
        if (touched) [gBTBTabClasses addObject:name];
    }
    free(classes);
    BTBLogAlways(@"[tab] 视觉层钩子安装 %ld 个类 / %ld 个方法：%@",
                 (long)gBTBTabClasses.count, (long)installed,
                 [gBTBTabClasses componentsJoinedByString:@","]);
}
