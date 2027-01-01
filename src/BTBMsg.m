/*
 * BTBMsg.m —— 消息页屏蔽两类内容
 *
 *  1) 官方号「贴吧活动君v1」发的消息（文案里带「活动君」）
 *  2) 「打开通知权限 / 开启通知」这类权限引导（宿主类名本身就叫 TBCMessageFeedHeaderPushNoticeCell）
 *
 * 做法：消息页是原生 UICollectionView（TBCMessageCollectionView），所以按视图做过滤最稳：
 *   - 每个消息 cell 里找文本，命中关键词就把整个 cell 隐藏（连同它所在的分组头）；
 *   - TBCMessageFeedHeaderPushNoticeCell 直接隐藏，不看文案。
 * 钩子只改 hidden/alpha，绝不写 frame —— 布局里写 frame 会自我递归到 watchdog（1.5.x 的教训）。
 * 另外做了 0.12s 节流，滚动时不会变成每帧全树扫描。
 */

#import "BTBCommon.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <string.h>

static const void *kBTBMsgHiddenKey = &kBTBMsgHiddenKey;
static CFAbsoluteTime gBTBMsgLastSweep = 0;
/* 消息页是否在前台：每次 VC 出现时更新一次。UITableView 的布局钩子直接用这个开关，
 * 不再每次布局都往上走 8 层、拼 8 个类名字符串（那是进吧页下拉刷新卡顿的来源之一）。 */
static BOOL gBTBMsgPageVisible = NO;

static void BTBMsgSwizzle(Class cls, SEL orig, SEL repl) {
    if (!cls) return;
    Method m = class_getInstanceMethod(cls, orig);
    Method r = class_getInstanceMethod(cls, repl);
    if (!m || !r) {
        BTBLogAlways(@"[msg] swizzle 失败 %@", NSStringFromSelector(orig));
        return;
    }
    class_addMethod(cls, orig, method_getImplementation(m), method_getTypeEncoding(m));
    class_addMethod(cls, repl, method_getImplementation(r), method_getTypeEncoding(r));
    method_exchangeImplementations(class_getInstanceMethod(cls, orig), class_getInstanceMethod(cls, repl));
}

static BOOL BTBMsgTextBlocked(NSString *t) {
    if (!t.length) return NO;
    if ([t rangeOfString:@"活动君"].location != NSNotFound) return YES;      /* 贴吧活动君v1 */
    if ([t rangeOfString:@"通知权限"].location != NSNotFound) return YES;
    if ([t rangeOfString:@"打开通知"].location != NSNotFound) return YES;
    if ([t rangeOfString:@"开启通知"].location != NSNotFound) return YES;
    if ([t rangeOfString:@"开启推送"].location != NSNotFound) return YES;
    return NO;
}

static NSString *BTBMsgTextOf(UIView *v) {
    if ([v isKindOfClass:[UILabel class]]) return ((UILabel *)v).text;
    if ([v isKindOfClass:[UITextView class]]) return ((UITextView *)v).text;
    if ([v isKindOfClass:[UITextField class]]) return ((UITextField *)v).text;
    /* 宿主自绘文本控件（TBCRichText / YYLabel 之类）不一定有 .text 属性，KVC 再兜几层 */
    for (NSString *key in @[ @"text", @"attributedText", @"string", @"title", @"content", @"message" ]) {
        if (![v respondsToSelector:NSSelectorFromString(key)]) continue;
        id t = nil;
        @try { t = [v valueForKey:key]; } @catch (NSException *e) { t = nil; }
        if ([t isKindOfClass:[NSString class]] && [(NSString *)t length]) return t;
        if ([t isKindOfClass:[NSAttributedString class]] && [(NSAttributedString *)t length]) return [(NSAttributedString *)t string];
        if ([t isKindOfClass:[UILabel class]]) return ((UILabel *)t).text;
    }
    if ([v isKindOfClass:[UIButton class]]) {
        UIButton *b = (UIButton *)v;
        NSString *t = [b titleForState:UIControlStateNormal];
        if (!t.length) t = [b attributedTitleForState:UIControlStateNormal].string;
        if (!t.length) t = b.currentAttributedTitle.string;
        return t;
    }
    return nil;
}

/* 命中后向上找「一条」：cell / 分组头，最多 8 层 */
static UIView *BTBMsgOwnerCell(UIView *v) {
    UIView *p = v;
    int guard = 0;
    while (p && guard++ < 8) {
        NSString *cn = NSStringFromClass([p class]);
        if ([cn rangeOfString:@"Cell"].location != NSNotFound ||
            [cn rangeOfString:@"Header"].location != NSNotFound ||
            [cn rangeOfString:@"Prompt"].location != NSNotFound) {
            return p;
        }
        p = p.superview;
    }
    return nil;
}

static void BTBMsgSweep(UIView *root) {
    if (!root) return;
    NSMutableArray *queue = [NSMutableArray arrayWithCapacity:32];
    [queue addObject:root];
    int guard = 0;
    NSUInteger hits = 0;
    NSMutableArray *samples = [NSMutableArray array];
    NSMutableArray *cellClasses = [NSMutableArray array];
    while (queue.count && guard++ < 1500) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];

        NSString *cn = NSStringFromClass([v class]);
        if ([cn rangeOfString:@"Cell"].location != NSNotFound && cellClasses.count < 8 && ![cellClasses containsObject:cn]) {
            [cellClasses addObject:cn];
        }
        if ([cn rangeOfString:@"FeedHeaderPushNotice"].location != NSNotFound) {
            if (!v.hidden) { v.hidden = YES; v.alpha = 0.0; hits++; }
            continue;
        }

        NSString *t = BTBMsgTextOf(v);
        if (BTBMsgTextBlocked(t)) {
            UIView *cell = BTBMsgOwnerCell(v) ?: v;
            if (!cell.hidden) {
                objc_setAssociatedObject(cell, kBTBMsgHiddenKey, @(1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                cell.hidden = YES;
                cell.alpha = 0.0;
                hits++;
                BTBLogAlways(@"[msg] 屏蔽一条：%@「%@」", NSStringFromClass([cell class]),
                             t.length > 24 ? [t substringToIndex:24] : t);
            }
            continue;   /* 整条已隐藏，不再往里走 */
        }
        if (t.length && samples.count < 24) {
            NSString *shortT = t.length > 20 ? [t substringToIndex:20] : t;
            if (![samples containsObject:shortT]) [samples addObject:shortT];
        }
        if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
    }
    if (hits) BTBLogAlways(@"[msg] 本轮屏蔽 %lu 条", (unsigned long)hits);
    {
        static NSString *sLastSamples = nil;
        static CFAbsoluteTime sLastLog = 0;
        NSString *joined = [samples componentsJoinedByString:@" | "];
        CFAbsoluteTime now2 = CFAbsoluteTimeGetCurrent();
        if (joined.length && ![joined isEqualToString:sLastSamples] && now2 - sLastLog > 4.0) {
            sLastSamples = joined;
            sLastLog = now2;
            BTBLogAlways(@"[msg] 消息页文本样本：%@｜cell类型：%@", joined,
                         cellClasses.count ? [cellClasses componentsJoinedByString:@","] : @"(无)");
        }
    }
}

/* 整页扫描带节流：滚动时 layoutSubviews 触发很频繁，不节流会变成每帧全树扫描 */
static void BTBMsgSweepThrottled(UIView *root) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - gBTBMsgLastSweep < 0.12) return;
    gBTBMsgLastSweep = now;
    BTBMsgSweep(root);
}

/* TBCMessageCollectionView -layoutSubviews：直接扫它自己的子视图（cell 就在这一层） */
@interface UICollectionView (BTBMsg)
@end
@implementation UICollectionView (BTBMsg)
- (void)btbmsg_layoutSubviews {
    [self btbmsg_layoutSubviews];      /* 替换选择子，不能调 _cmd（否则无限递归） */
    if (!gBTBMsgPageVisible) return;
    NSString *cn = NSStringFromClass([self class]);
    if ([cn rangeOfString:@"Message"].location == NSNotFound) return;
    BTBMsgSweepThrottled(self);
}
@end

@implementation UIViewController (BTBMsgPage)
- (void)btbmsg_viewDidAppear:(BOOL)animated {
    [self btbmsg_viewDidAppear:animated];
    NSString *cn = NSStringFromClass([self class]);
    gBTBMsgPageVisible = ([cn rangeOfString:@"Message"].location != NSNotFound);
    if (!gBTBMsgPageVisible) return;
    BTBMsgSweep(((UIViewController *)self).view);
}
@end

/* 消息页里各分类列表是 UITableView（回复/赞/粉丝…），cell 随滚动新建，所以也接管它的布局；
   只在祖先类名带 Message 时才扫，别影响别的表格。 */
@implementation UITableView (BTBMsg)
- (void)btbmsg_tb_layoutSubviews {
    [self btbmsg_tb_layoutSubviews];
    if (!gBTBMsgPageVisible) return;   /* O(1) 早退：非消息页的表格一次都不扫 */
    BTBMsgSweepThrottled(self);
}
@end


/* ============================================================================
 * 「通知权限」引导的**真正关闭**（不只是把视图藏起来）
 *
 * 1.9.x 只做了把 TBCMessageFeedHeaderPushNoticeCell 设 hidden：视图不画了，但它占的那一行
 * 高度还在 —— 消息页顶部就和被挖掉一块一样，留一条空白。
 * 12.0.3 里这个引导的开关在 TBCChatMessageListViewController 上：
 *   isShowPushNotice / setIsShowPushNotice: / showPushNoticeAfterServen /
 *   showPushNoticeCellAfterClose / resetIsShowPushNotice / pushNoticeCell
 * 所以这里分两层：
 *   ① 从数据层断掉：开关一律 NO、延迟插入的两个入口变空实现、pushNoticeCell 置 nil；
 *   ② 兜底收行：万一宿主已经把这一行插进来，就记住它的 indexPath 并把行高返 0，
 *      再 beginUpdates/endUpdates 让表格重算高度（不在 layoutSubviews 里写 frame，避免递归）。
 * ========================================================================== */
static NSMutableSet<NSString *> *gBTBMsgZeroRows = nil;   /* "表指针-段-行" */
static void *kBTBMsgRowTableKey = &kBTBMsgRowTableKey;

@interface NSObject (BTBMsgPushNotice)
- (BOOL)btbmsg_isShowPushNotice;
- (void)btbmsg_setIsShowPushNotice:(BOOL)v;
- (void)btbmsg_showPushNoticeAfterServen;
- (void)btbmsg_showPushNoticeCellAfterClose;
- (void)btbmsg_resetIsShowPushNotice;
- (void)btbmsg_setPushNoticeCellBTB:(id)cell;
- (CGFloat)btbmsg_heightForRowAtIndexPath:(NSIndexPath *)ip;
- (UITableViewCell *)btbmsg_cellForRowAtIndexPath:(NSIndexPath *)ip;
@end

@implementation NSObject (BTBMsgPushNotice)

- (BOOL)btbmsg_isShowPushNotice { return NO; }
- (void)btbmsg_setIsShowPushNotice:(BOOL)v { (void)v; }
- (void)btbmsg_showPushNoticeAfterServen { }
- (void)btbmsg_showPushNoticeCellAfterClose { }
- (void)btbmsg_resetIsShowPushNotice { }

- (void)btbmsg_setPushNoticeCellBTB:(id)cell { (void)cell; }   /* 永远存 nil */

- (void)btbmsg_markZeroRow:(UITableView *)tv indexPath:(NSIndexPath *)ip {
    if (!tv || !ip) return;
    if (!gBTBMsgZeroRows) gBTBMsgZeroRows = [NSMutableSet set];
    NSString *key = [NSString stringWithFormat:@"%p-%ld-%ld", (void *)tv, (long)ip.section, (long)ip.row];
    if ([gBTBMsgZeroRows containsObject:key]) return;
    [gBTBMsgZeroRows addObject:key];
    dispatch_async(dispatch_get_main_queue(), ^{
        @try { [tv beginUpdates]; [tv endUpdates]; } @catch (NSException *e) { }
    });
}

- (UITableViewCell *)btbmsg_cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [self btbmsg_cellForRowAtIndexPath:ip];   /* 替换选择子 = 原实现 */
    if ([NSStringFromClass([cell class]) rangeOfString:@"FeedHeaderPushNotice"].location != NSNotFound) {
        cell.hidden = YES;
        cell.alpha = 0.0;
        id tv = nil;
        @try { tv = [self valueForKey:@"tableView"]; } @catch (NSException *e) { }
        if (![tv isKindOfClass:[UITableView class]] && [cell.superview isKindOfClass:[UITableView class]]) tv = cell.superview;
        [self btbmsg_markZeroRow:[tv isKindOfClass:[UITableView class]] ? (UITableView *)tv : nil indexPath:ip];
        BTBLogAlways(@"[msg] 通知引导行已收成 0 高：%ld-%ld", (long)ip.section, (long)ip.row);
    }
    return cell;
}

- (CGFloat)btbmsg_heightForRowAtIndexPath:(NSIndexPath *)ip {
    CGFloat h = [self btbmsg_heightForRowAtIndexPath:ip];
    if (!gBTBMsgZeroRows) return h;
    id tv = nil;
    @try { tv = [self valueForKey:@"tableView"]; } @catch (NSException *e) { }
    if (![tv isKindOfClass:[UITableView class]]) return h;
    NSString *key = [NSString stringWithFormat:@"%p-%ld-%ld", (void *)tv, (long)ip.section, (long)ip.row];
    if ([gBTBMsgZeroRows containsObject:key]) return 0.0;
    return h;
}

@end

static void BTBInstallPushNoticeOff(Class c) {
    if (!c) return;
    BTBMsgSwizzle(c, @selector(isShowPushNotice), @selector(btbmsg_isShowPushNotice));
    BTBMsgSwizzle(c, @selector(setIsShowPushNotice:), @selector(btbmsg_setIsShowPushNotice:));
    BTBMsgSwizzle(c, @selector(showPushNoticeAfterServen), @selector(btbmsg_showPushNoticeAfterServen));
    BTBMsgSwizzle(c, @selector(showPushNoticeCellAfterClose), @selector(btbmsg_showPushNoticeCellAfterClose));
    BTBMsgSwizzle(c, @selector(resetIsShowPushNotice), @selector(btbmsg_resetIsShowPushNotice));
    if (class_getInstanceMethod(c, @selector(setPushNoticeCell:))) {
        BTBMsgSwizzle(c, @selector(setPushNoticeCell:), @selector(btbmsg_setPushNoticeCellBTB:));
    }
    if (class_getInstanceMethod(c, @selector(tableView:heightForRowAtIndexPath:))) {
        BTBMsgSwizzle(c, @selector(tableView:heightForRowAtIndexPath:), @selector(btbmsg_heightForRowAtIndexPath:));
    }
    if (class_getInstanceMethod(c, @selector(tableView:cellForRowAtIndexPath:))) {
        BTBMsgSwizzle(c, @selector(tableView:cellForRowAtIndexPath:), @selector(btbmsg_cellForRowAtIndexPath:));
    }
    BTBLogAlways(@"[msg] 通知权限引导已从数据层关闭：%@", NSStringFromClass(c));
}

void BTBInstallMsgHooks(void) {
    {
        Method m = class_getInstanceMethod([UITableView class], @selector(layoutSubviews));
        Method r = class_getInstanceMethod([UITableView class], @selector(btbmsg_tb_layoutSubviews));
        if (m && r) {
            class_addMethod([UITableView class], @selector(layoutSubviews),
                            method_getImplementation(m), method_getTypeEncoding(m));
            class_addMethod([UITableView class], @selector(btbmsg_tb_layoutSubviews),
                            method_getImplementation(r), method_getTypeEncoding(r));
            method_exchangeImplementations(class_getInstanceMethod([UITableView class], @selector(layoutSubviews)),
                                           class_getInstanceMethod([UITableView class], @selector(btbmsg_tb_layoutSubviews)));
            BTBLogAlways(@"[msg] 已接管 UITableView 布局（消息页内扫描）");
        }
    }
    Class cv = NSClassFromString(@"TBCMessageCollectionView");
    if (cv) {
        Method m = class_getInstanceMethod(cv, @selector(layoutSubviews));
        Method r = class_getInstanceMethod([UICollectionView class], @selector(btbmsg_layoutSubviews));
        if (m && r) {
            class_addMethod(cv, @selector(layoutSubviews), method_getImplementation(m), method_getTypeEncoding(m));
            class_addMethod(cv, @selector(btbmsg_layoutSubviews), method_getImplementation(r), method_getTypeEncoding(r));
            method_exchangeImplementations(class_getInstanceMethod(cv, @selector(layoutSubviews)),
                                           class_getInstanceMethod(cv, @selector(btbmsg_layoutSubviews)));
            BTBLogAlways(@"[msg] 已接管 TBCMessageCollectionView 布局（屏蔽活动君 / 通知权限）");
        }
    } else {
        BTBLogAlways(@"[msg] TBCMessageCollectionView 缺失");
    }

    NSArray *vcs = @[ @"TBCMessageContainerViewController", @"TBCMessageViewController",
                      @"TBCPersonMessageViewController", @"TBCMessageReplyViewController",
                      @"TBCMessageAgreeViewController" ];
    for (NSString *n in vcs) {
        Class c = NSClassFromString(n);
        if (!c) continue;
        BTBMsgSwizzle(c, @selector(viewDidAppear:), @selector(btbmsg_viewDidAppear:));
    }

    if (NSClassFromString(@"TBCMessageFeedHeaderPushNoticeCell")) {
        BTBLogAlways(@"[msg] TBCMessageFeedHeaderPushNoticeCell 存在（视图层兜底隐藏）");
    }
    BTBInstallPushNoticeOff(NSClassFromString(@"TBCChatMessageListViewController"));
    BTBInstallPushNoticeOff(NSClassFromString(@"TBCChatContactsViewController"));
}
