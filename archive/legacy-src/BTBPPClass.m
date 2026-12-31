/*
 * BTBPPClass.m —— 「我的」页整形（v1.2.5，按真实类结构做，不再靠文案找「行」）
 *
 * 12.0.3 实测结构（1.2.4 日志 + dump 双重确认）：
 *   TBCPersonalCreateCenterView      创作中心胶囊（items / singleViews / createTopView）
 *   TBCDynamicPersonalFunctionsView  功能网格（一堆 TBCDynamicPersonalFunctionButton）
 *   TBCDynamicPersonalFunctionsDataSource
 *                                    collectionItem(收藏) / historyItem(浏览历史) /
 *                                    cardBagItem / liveItem / membershipItem /
 *                                    serviceCenterItem / items / bindData:
 *
 * 整形只做三件事，全部挂在类上，命中与否看日志：
 *   1) bindData: 之后把 items 重写成恰好三项 [我的帖子, 我的收藏, 浏览历史]
 *      —— 「我的帖子」直接从「我的收藏」克隆，图标天然同款（req 3）；
 *      入口只剩三项，其余（卡包/直播/会员中心/礼物/服务中心…）随 items 消失（req 2）。
 *   2) 功能网格 setup 之后，把不是这三项的按钮隐藏，并把三项摆成一行三列（req 4）。
 *   3) 创作中心胶囊隐藏并把高度压成 0，上面的内容自然上移占位（req 2）。
 */
#import "BTBCommon.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <UIKit/UIKit.h>

static NSMutableArray *gBTBPPKeepViews = nil;
static int gBTBPPKeepTicks = 0;

static NSMutableArray *BTBPPKeepArray(void) {
    if (!gBTBPPKeepViews) gBTBPPKeepViews = [NSMutableArray array];
    return gBTBPPKeepViews;
}

#pragma mark - 工具

static id BTBPPGet(id obj, const char *selName) {
    if (!obj) return nil;
    SEL s = sel_registerName(selName);
    if (![obj respondsToSelector:s]) return nil;
    @try { return ((id(*)(id, SEL))objc_msgSend)(obj, s); } @catch (NSException *e) { return nil; }
}

static void BTBPPPut(id obj, const char *selName, id value) {
    if (!obj) return;
    SEL s = sel_registerName(selName);
    if (![obj respondsToSelector:s]) return;
    @try { ((void(*)(id, SEL, id))objc_msgSend)(obj, s, value); } @catch (NSException *e) {}
}

static NSString *BTBPPTitleOfItem(id item) {
    id t = BTBPPGet(item, "title");
    return [t isKindOfClass:[NSString class]] ? t : nil;
}

static NSString *BTBPPTitleOfView(UIView *v) {
    if (!v) return nil;
    id t = BTBPPGet(v, "title");
    if ([t isKindOfClass:[NSString class]] && [t length]) return t;
    if ([v isKindOfClass:[UIButton class]]) {
        UIButton *b = (UIButton *)v;
        NSString *x = [b titleForState:UIControlStateNormal];
        if (!x.length) x = [b titleForState:UIControlStateSelected];
        if (x.length) return x;
    }
    if ([v isKindOfClass:[UILabel class]]) return ((UILabel *)v).text;
    return nil;
}

static BOOL BTBPPIsPost(NSString *t)    { return t.length && [t rangeOfString:@"帖子"].location != NSNotFound; }
static BOOL BTBPPIsCollect(NSString *t) { return t.length && [t rangeOfString:@"收藏"].location != NSNotFound; }
static BOOL BTBPPIsHistory(NSString *t) {
    if (!t.length) return NO;
    return [t rangeOfString:@"历史"].location != NSNotFound ||
           [t rangeOfString:@"浏览记录"].location != NSNotFound;
}

/* 克隆一个 TBCDynamicPersonalFunctionItem（KVC 拷四个字段，绕开 copy 协议） */
static id BTBPPCloneItem(id src) {
    if (!src) return nil;
    Class ic = object_getClass(src);
    id obj = nil;
    @try {
        obj = ((id(*)(id, SEL))objc_msgSend)(((id(*)(id, SEL))objc_msgSend)(ic, sel_registerName("alloc")),
                                            sel_registerName("init"));
    } @catch (NSException *e) { return nil; }
    const char *keys[] = {"title", "iconName", "showRedPoint", "btnType", NULL};
    for (int i = 0; keys[i]; i++) {
        id v = BTBPPGet(src, keys[i]);
        if (v) BTBPPPut(obj, keys[i], v);
    }
    return obj;
}

#pragma mark - 1) 数据源：items 重写成三项

static void BTBPPRewriteItems(id ds) {
    if (!BTBEnabled || !BTBSlimPersonal || !ds) return;
    NSArray *items = BTBPPGet(ds, "items");
    if (![items isKindOfClass:[NSArray class]] || items.count == 0) {
        BTBLogEvent(@"[personal] bindData 后 items 为空，放弃整形");
        return;
    }

    id post = nil, collect = nil, history = nil;
    NSMutableArray *titles = [NSMutableArray array];
    for (id it in items) {
        NSString *t = BTBPPTitleOfItem(it);
        if (!t.length) continue;
        [titles addObject:t];
        if (!post && BTBPPIsPost(t)) post = it;
        if (!collect && BTBPPIsCollect(t)) collect = it;
        if (!history && BTBPPIsHistory(t)) history = it;
    }
    if (!collect) collect = BTBPPGet(ds, "collectionItem");
    if (!history) history = BTBPPGet(ds, "historyItem");
    if (!collect || !history) {
        BTBLogAlways(@"[personal] 缺收藏/历史项，items=[%@] 放弃整形",
                     [titles componentsJoinedByString:@","]);
        return;
    }

    BOOL cloned = NO;
    if (!post) {           /* 没有现成的「我的帖子」，就从收藏克隆 —— 图标天然同款镂空 */
        post = BTBPPCloneItem(collect);
        cloned = YES;
    }
    if (!post) return;
    BTBPPPut(post, "title", @"我的帖子");

    NSArray *keep = @[post, collect, history];
    BTBPPPut(ds, "items", keep);
    BTBPPPut(ds, "collectionItem", collect);
    BTBPPPut(ds, "historyItem", history);

    BTBLogAlways(@"[personal] items 重写 %lu -> 3 [我的帖子%@, %@, %@]，原 items=[%@]",
                 (unsigned long)items.count, cloned ? @"(克隆自收藏)" : @"(原有)",
                 BTBPPTitleOfItem(collect) ?: @"?", BTBPPTitleOfItem(history) ?: @"?",
                 [titles componentsJoinedByString:@","]);
}

#pragma mark - 2) 功能网格：只留三项并排

static void BTBPPCollectButtons(UIView *v, int depth, NSMutableArray *out) {
    if (!v || depth > 4 || out.count > 40) return;
    if ([NSStringFromClass([v class]) rangeOfString:@"FunctionButton"].location != NSNotFound) {
        [out addObject:v];
        return;
    }
    for (UIView *s in v.subviews) BTBPPCollectButtons(s, depth + 1, out);
}

static void BTBPPArrange(UIView *grid) {
    if (!BTBEnabled || !BTBSlimPersonal || ![grid isKindOfClass:[UIView class]]) return;
    NSMutableArray *buttons = [NSMutableArray array];
    BTBPPCollectButtons(grid, 0, buttons);
    if (buttons.count == 0) {
        BTBLogEvent(@"[personal] 网格里没有 FunctionButton（%@）", NSStringFromClass([grid class]));
        return;
    }

    NSMutableArray *keep = [NSMutableArray array];
    NSMutableArray *hidden = [NSMutableArray array];
    for (UIView *b in buttons) {
        NSString *t = BTBPPTitleOfView(b);
        if (BTBPPIsPost(t) || BTBPPIsCollect(t) || BTBPPIsHistory(t)) [keep addObject:b];
        else { b.hidden = YES; b.alpha = 0.0; [hidden addObject:t ?: @"?"]; }
    }

    NSString *order = @"-";
    if (keep.count) {
        NSMutableArray *ordered = [NSMutableArray array];
        for (int pass = 0; pass < 3; pass++) {
            for (UIView *b in keep) {
                NSString *t = BTBPPTitleOfView(b);
                BOOL want = (pass == 0 && BTBPPIsPost(t)) || (pass == 1 && BTBPPIsCollect(t)) ||
                            (pass == 2 && BTBPPIsHistory(t));
                if (want && ![ordered containsObject:b]) [ordered addObject:b];
            }
        }
        if (ordered.count == keep.count) keep = ordered;

        CGFloat w = grid.bounds.size.width / 3.0;
        CGFloat h = grid.bounds.size.height;
        NSMutableArray *names = [NSMutableArray array];
        for (NSUInteger i = 0; i < keep.count && i < 3; i++) {
            UIView *b = [keep objectAtIndex:i];
            [names addObject:BTBPPTitleOfView(b) ?: @"?"];
            CGRect f = CGRectMake(w * (CGFloat)i, 0, w, h);
            if (!CGRectEqualToRect(b.frame, f)) b.frame = f;
        }
        order = [names componentsJoinedByString:@","];
    }

    BTBLogAlways(@"[personal] 网格 %@ %.0fx%.0f 保留=[%@] 隐藏数=%lu",
                 NSStringFromClass([grid class]), grid.bounds.size.width, grid.bounds.size.height,
                 order, (unsigned long)hidden.count);

    NSMutableArray *arr = BTBPPKeepArray();
    if (![arr containsObject:grid]) [arr addObject:grid];
}

#pragma mark - 3) 创作中心胶囊：隐藏并压扁

static void BTBPPHideCapsule(UIView *cap) {
    if (!BTBEnabled || !BTBSlimPersonal || ![cap isKindOfClass:[UIView class]]) return;
    if (!cap.hidden) {
        CGPoint o = cap.frame.origin;
        BTBLogAlways(@"[personal] 隐藏创作中心胶囊 %@ %.0fx%.0f@%.0f,%.0f",
                     NSStringFromClass([cap class]), cap.frame.size.width, cap.frame.size.height,
                     o.x, o.y);
    }
    cap.hidden = YES;
    cap.alpha = 0.0;
    CGRect f = cap.frame;
    if (f.size.height > 0.5) { f.size.height = 0.0; cap.frame = f; }

    NSMutableArray *arr = BTBPPKeepArray();
    if (![arr containsObject:cap]) [arr addObject:cap];
}

#pragma mark - 定时复查（宿主布局会把 frame 写回去，几秒内反复压回）

@interface BTBPPKeeper : NSObject
+ (void)tick:(NSTimer *)t;
@end

@implementation BTBPPKeeper
+ (void)tick:(NSTimer *)t {
    gBTBPPKeepTicks++;
    NSArray *snap = [BTBPPKeepArray() copy];
    for (id v in snap) {
        if (![v isKindOfClass:[UIView class]]) continue;
        if ([NSStringFromClass([v class]) rangeOfString:@"CreateCenter"].location != NSNotFound)
            BTBPPHideCapsule(v);
        else
            BTBPPArrange(v);
    }
    if (gBTBPPKeepTicks >= 6) {
        [t invalidate];
        [BTBPPKeepArray() removeAllObjects];
        gBTBPPKeepTicks = 0;
    }
}
@end

static void BTBPPKeep(void) {
    static NSTimer *timer = nil;
    if (!timer || !timer.isValid) {
        gBTBPPKeepTicks = 0;
        timer = [NSTimer scheduledTimerWithTimeInterval:0.20 target:[BTBPPKeeper class]
                                               selector:@selector(tick:) userInfo:nil repeats:YES];
    }
}

#pragma mark - 钩子（每个入口一个独立的 orig 槽，避免继承链上反复查表）

static IMP gOrigBindData = NULL;
static IMP gOrigGridSetup = NULL;
static IMP gOrigGridRefresh = NULL;
static IMP gOrigCapsuleSetup = NULL;

static void btb_pc_bindData(id self, SEL _cmd, id arg) {
    if (gOrigBindData) ((void(*)(id, SEL, id))gOrigBindData)(self, _cmd, arg);
    @try { BTBPPRewriteItems(self); } @catch (NSException *e) {
        BTBLogAlways(@"[personal] items 重写异常：%@", e.reason);
    }
}

static void btb_pc_gridSetup(id self, SEL _cmd) {
    if (gOrigGridSetup) ((void(*)(id, SEL))gOrigGridSetup)(self, _cmd);
    @try { BTBPPArrange(self); } @catch (NSException *e) {
        BTBLogAlways(@"[personal] 网格整形异常：%@", e.reason);
    }
}

static void btb_pc_gridRefresh(id self, SEL _cmd) {
    if (gOrigGridRefresh) ((void(*)(id, SEL))gOrigGridRefresh)(self, _cmd);
    @try { BTBPPArrange(self); } @catch (NSException *e) {
        BTBLogAlways(@"[personal] 网格整形异常：%@", e.reason);
    }
}

static void btb_pc_capsuleSetup(id self, SEL _cmd) {
    if (gOrigCapsuleSetup) ((void(*)(id, SEL))gOrigCapsuleSetup)(self, _cmd);
    @try { BTBPPHideCapsule(self); } @catch (NSException *e) {
        BTBLogAlways(@"[personal] 胶囊隐藏异常：%@", e.reason);
    }
}

static BOOL BTBPPSwizzle(Class cls, const char *selName, IMP repl, const char *type, IMP *origSlot) {
    if (!cls) return NO;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP orig = method_getImplementation(m);
    if (orig == repl) return YES;
    if (class_addMethod(cls, sel, repl, type)) {
        /* 方法是从父类继承来的：父类实现仍是原实现 */
        if (origSlot) *origSlot = orig;
        return YES;
    }
    method_setImplementation(m, repl);
    if (origSlot) *origSlot = orig;
    return YES;
}

void BTBPPInstallClassHooks(void) {
    BTBPPKeep();
    int ok = 0;

    Class ds = objc_getClass("TBCDynamicPersonalFunctionsDataSource");
    if (BTBPPSwizzle(ds, "bindData:", (IMP)btb_pc_bindData, "v@:@", &gOrigBindData)) ok++;

    Class grid = objc_getClass("TBCDynamicPersonalFunctionsView");
    if (BTBPPSwizzle(grid, "setupSubviews", (IMP)btb_pc_gridSetup, "v@:", &gOrigGridSetup)) ok++;
    if (BTBPPSwizzle(grid, "refreshColorAndSetupSubviews", (IMP)btb_pc_gridRefresh,
                     "v@:", &gOrigGridRefresh)) ok++;

    Class cap = objc_getClass("TBCPersonalCreateCenterView");
    if (BTBPPSwizzle(cap, "setupSubviews", (IMP)btb_pc_capsuleSetup, "v@:", &gOrigCapsuleSetup)) ok++;

    BTBLogAlways(@"[personal] 类结构钩子 %d/4：DataSrc.bindData / Grid.setup / Grid.refresh / Capsule.setup", ok);
}
