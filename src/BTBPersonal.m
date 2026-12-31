/*
 * BTBPersonal.m —— 「我的」页整形（v1.2.0）
 *
 * 设计原则：不依赖任何服务端字段名（12.0.3 里 custom_grid / zone_info / common_func_noraml
 * 已被移除，靠字段白名单改写 JSON 是打不中的），全部改成「运行时结构 + 文案」驱动：
 *   1) 安装钩子时枚举进程内所有类，凡是 UIViewController/UIView 且类名含
 *      Personal / Profile / Mine / Lego 的，统一挂 viewDidLayoutSubviews / viewDidAppear:；
 *   2) 进入某个这样的宿主后，在它的视图树里找「我的帖子 / 我的收藏 / 浏览历史」三行，
 *      以及「创作中心」胶囊；
 *   3) 其余黑名单入口（有钱花/游戏中心/度小满/会员中心/我的礼物/卡包/直播/话题/
 *      服务中心/免流量特权/更多）连同它们所在的行一起隐藏；
 *   4) 把留下的三行搬进原胶囊的位置，一行三个并排、图标在上文字在下、高度等于胶囊；
 *   5) 「我的帖子」的图标换成「我的收藏」那一张（同款镂空图）。
 *
 * 每个 host 最多 3 轮；不做周期扫描；DebugLog 打开时把视图树采样写进日志。
 */
#import "BTBCommon.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <UIKit/UIKit.h>
#include <math.h>
#include <stdlib.h>

BOOL BTBSlimPersonal = YES;

static char kBTBPPCountKey;
static char kPPRestyledKey;
static __thread int gBTBPPDepth = 0;
static NSMutableDictionary *gBTBPPOrig = nil;
static NSMutableArray *gBTBPPHookedClasses = nil;
static BOOL gBTBPPDumpedOnce = NO;

#pragma mark - 文案

static NSArray<NSString *> *BTBPPBlacklist(void) {
    return @[@"有钱花", @"度小满", @"游戏中心", @"会员中心", @"我的礼物", @"卡包",
             @"直播", @"话题", @"服务中心", @"免流量", @"更多"];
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

static BOOL BTBPPHas(NSString *hay, NSString *needle) {
    return hay.length && needle.length && [hay rangeOfString:needle].location != NSNotFound;
}

/* 找到文案所在的「行」容器：从 label 往上走，只要父容器还够薄（<=140pt）就继续 */
static UIView *BTBPPRowRoot(UIView *leaf, UIView *root) {
    UIView *row = leaf;
    for (int i = 0; i < 6; i++) {
        UIView *p = row.superview;
        if (!p || p == root) break;
        if (p.bounds.size.height > 140.0) break;
        row = p;
    }
    return row;
}

static BOOL BTBPPInTable(UIView *v) {
    for (UIView *p = v; p; p = p.superview) {
        if ([p isKindOfClass:[UITableView class]] ||
            [p isKindOfClass:[UICollectionView class]] ||
            [p isKindOfClass:[UITableViewCell class]] ||
            [p isKindOfClass:[UICollectionViewCell class]]) return YES;
    }
    return NO;
}

/* 在 v 的子树里找第一个 UILabel / UIImageView / UIButton（限 3 层） */
static UILabel *BTBPPFindLabel(UIView *v, int depth) {
    if (!v || depth > 3) return nil;
    if ([v isKindOfClass:[UILabel class]]) return (UILabel *)v;
    for (UIView *s in v.subviews) {
        UILabel *r = BTBPPFindLabel(s, depth + 1);
        if (r) return r;
    }
    return nil;
}

static UIImageView *BTBPPFindImageView(UIView *v, int depth) {
    if (!v || depth > 3) return nil;
    if ([v isKindOfClass:[UIImageView class]]) return (UIImageView *)v;
    for (UIView *s in v.subviews) {
        UIImageView *r = BTBPPFindImageView(s, depth + 1);
        if (r) return r;
    }
    return nil;
}

static UIButton *BTBPPFindButton(UIView *v, int depth) {
    if (!v || depth > 3) return nil;
    if ([v isKindOfClass:[UIButton class]]) return (UIButton *)v;
    for (UIView *s in v.subviews) {
        UIButton *r = BTBPPFindButton(s, depth + 1);
        if (r) return r;
    }
    return nil;
}

#pragma mark - 视图树采样（DebugLog）

static void BTBPPDumpTree(UIView *root, int depth, NSUInteger *budget, NSMutableString *out) {
    if (!root || depth > 8 || *budget == 0) return;
    (*budget)--;
    NSString *t = BTBPPTextOf(root);
    [out appendFormat:@"%*s%@ %@ %.0fx%.0f@%.0f,%.0f%@\n", depth * 2, "",
                      NSStringFromClass([root class]),
                      root.hidden ? @"[hidden]" : @"",
                      root.bounds.size.width, root.bounds.size.height,
                      root.frame.origin.x, root.frame.origin.y,
                      t.length ? [NSString stringWithFormat:@"「%@」", t] : @""];
    for (UIView *s in root.subviews) BTBPPDumpTree(s, depth + 1, budget, out);
}

#pragma mark - 主整形

typedef struct {
    UIView *post;      /* 我的帖子行 */
    UIView *collect;   /* 我的收藏行 */
    UIView *history;   /* 浏览历史行 */
    UIView *capsule;   /* 创作中心胶囊 */
} BTBPPRows;

static void BTBPPHideView(UIView *v, NSString *why) {
    if (!v || v.hidden) return;
    v.hidden = YES;
    v.alpha = 0.0;
    BTBLogEvent(@"[personal] 隐藏%@ %@ %.0fx%.0f", why ?: @"",
                NSStringFromClass([v class]),
                v.bounds.size.width, v.bounds.size.height);
}

/* 把一行改成「图标在上、文字在下」的竖排，图标可替换 */
static void BTBPPRestyleRow(UIView *row, CGFloat w, CGFloat h, UIImage *icon) {
    if (!row) return;
    UIImageView *iv = BTBPPFindImageView(row, 0);
    UILabel *lb = BTBPPFindLabel(row, 0);
    UIButton *btn = BTBPPFindButton(row, 0);

    CGFloat iconSide = MIN(w * 0.56, h * 0.46);
    if (iv) {
        if (icon) iv.image = icon;
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.frame = CGRectMake((w - iconSide) / 2.0, h * 0.10, iconSide, iconSide);
    }
    if (lb) {
        lb.frame = CGRectMake(0, h * 0.10 + iconSide + MAX(2.0, h * 0.06), w, MAX(14.0, h * 0.30));
        lb.textAlignment = NSTextAlignmentCenter;
        lb.numberOfLines = 1;
        if (lb.font.pointSize > 13.0) lb.font = [UIFont systemFontOfSize:12.0];
        lb.adjustsFontSizeToFitWidth = YES;
        lb.minimumScaleFactor = 0.7;
    }
    if (btn) {
        btn.frame = CGRectMake(0, 0, w, h);
        btn.titleLabel.textAlignment = NSTextAlignmentCenter;
    }
}

static void BTBPPApply(id host, UIView *root) {
    if (!BTBSlimPersonal || !host || !root) return;

    NSString *hostName = NSStringFromClass([host class]);
    BOOL personClass = (BTBPPHas(hostName, @"Personal") || BTBPPHas(hostName, @"Profile") ||
                        BTBPPHas(hostName, @"Mine") || BTBPPHas(hostName, @"Lego"));
    if (!personClass) return;

    NSNumber *n = objc_getAssociatedObject(host, &kBTBPPCountKey);
    NSInteger cnt = n ? n.integerValue : 0;
    if (cnt >= 2) return;

    /* 每个宿主类首次进入时采样一遍文字，日志里能看到"我的"页实际的入口文案 */
    static NSMutableSet *reported = nil;
    if (!reported) reported = [NSMutableSet set];
    if (![reported containsObject:hostName] && reported.count < 8) {
        [reported addObject:hostName];
        NSMutableArray *texts = [NSMutableArray array];
        NSMutableArray *q = [NSMutableArray arrayWithObject:root];
        NSUInteger g = 0;
        while (q.count && g++ < 800 && texts.count < 40) {
            UIView *v = q.firstObject;
            [q removeObjectAtIndex:0];
            NSString *t = BTBPPTextOf(v);
            if (t.length && t.length <= 12) [texts addObject:t];
            if (v.subviews.count) [q addObjectsFromArray:v.subviews];
        }
        BTBLogAlways(@"[personal] 进入 %@ 文字采样=[%@]", hostName,
                     [texts componentsJoinedByString:@"|"]);
    }

    /* 1.2.5：真正的整形走 BTBPPClass.m（按 TBCPersonalCreateCenterView /
       TBCDynamicPersonalFunctionsView / TBCDynamicPersonalFunctionsDataSource 的类结构做），
       这里只用文案找行的老逻辑全部停用，避免两套逻辑互相打架把版面写乱。
       保留视图树导出，作为下一次改版的结构依据。 */
    if (!gBTBPPDumpedOnce || BTBDebugLog) {
        gBTBPPDumpedOnce = YES;
        NSUInteger budget = 900;
        NSMutableString *out = [NSMutableString stringWithFormat:@"[personal] 视图树 host=%@\n", hostName];
        BTBPPDumpTree(root, 0, &budget, out);
        BTBLogAlways(@"[personal] %@", out);
    }
    return;

    BTBPPRows rows = {NULL, NULL, NULL, NULL};
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger guard = 0;
    while (queue.count && guard++ < 1200) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSString *t = BTBPPTextOf(v);
        if (t.length) {
            if (!rows.post && (BTBPPHas(t, @"我的帖子") || BTBPPHas(t, @"我的贴子")))
                rows.post = BTBPPRowRoot(v, root);
            else if (!rows.collect && BTBPPHas(t, @"我的收藏"))
                rows.collect = BTBPPRowRoot(v, root);
            else if (!rows.history && BTBPPHas(t, @"浏览历史"))
                rows.history = BTBPPRowRoot(v, root);
            else if (!rows.capsule && BTBPPHas(t, @"创作中心"))
                rows.capsule = BTBPPRowRoot(v, root);
        }
        if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
    }
    if (!rows.post && !rows.collect && !rows.history) {
        /* 三入口还没渲染出来，不占轮次，下次 layout 再来 */
        return;
    }

    objc_setAssociatedObject(host, &kBTBPPCountKey, @(cnt + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    BOOL inTable = BTBPPInTable(rows.collect ?: rows.post);

    /* 2) 隐藏黑名单入口（连同行） */
    NSArray *black = BTBPPBlacklist();
    for (NSString *b in black) {
        NSMutableArray *q = [NSMutableArray arrayWithObject:root];
        NSUInteger g = 0;
        while (q.count && g++ < 1200) {
            UIView *v = q.firstObject;
            [q removeObjectAtIndex:0];
            NSString *t = BTBPPTextOf(v);
            if (t.length && BTBPPHas(t, b)) {
                BOOL allow = YES;
                /* 「更多」只认完全相等的文案，避免误伤正文里带「更多」的句子 */
                if ([b isEqualToString:@"更多"] && ![t isEqualToString:@"更多"]) allow = NO;
                if (allow && t.length <= b.length + 4) {
                    UIView *row = BTBPPRowRoot(v, root);
                    if (row != rows.post && row != rows.collect && row != rows.history) {
                        BTBPPHideView(row, [NSString stringWithFormat:@"入口「%@」", t]);
                    }
                }
            }
            if (v.subviews.count) [q addObjectsFromArray:v.subviews];
        }
    }

    /* 3) 记录胶囊位置后隐藏胶囊 */
    CGRect capsuleFrame = CGRectZero;
    UIView *grid = nil;
    if (rows.capsule) {
        grid = rows.capsule.superview;
        capsuleFrame = rows.capsule.frame;
        BTBPPHideView(rows.capsule, @"创作中心胶囊");
    }

    /* 4) 三行搬进胶囊位置 */
    UIView *anchor = rows.collect ?: rows.post ?: rows.history;
    if (inTable) {
        BTBLogAlways(@"[personal] 三入口在表格/集合视图里（%@），无法按胶囊位置重排，仅隐藏其余入口",
                     NSStringFromClass([[anchor superview] class]));
    } else if (grid && anchor && rows.collect) {
        UIView *container = anchor.superview;
        CGRect target = capsuleFrame;
        if (target.size.width < 10.0 || target.size.height < 10.0) {
            target = CGRectMake(12.0, anchor.frame.origin.y,
                                container.bounds.size.width - 24.0, 56.0);
        }
        /* 隐藏同容器内的其它同级行（只处理与三行尺寸相近的） */
        CGFloat refH = anchor.bounds.size.height;
        NSArray *snapshot = [container.subviews copy];
        for (UIView *s in snapshot) {
            if (s == rows.post || s == rows.collect || s == rows.history) continue;
            if (s.hidden) continue;
            if (s.bounds.size.height < 10.0) continue;
            if (fabs(s.bounds.size.height - refH) > 80.0) continue;
            if (s.bounds.size.width < container.bounds.size.width * 0.35) continue;
            BTBPPHideView(s, @"同级旧入口");
        }
        /* 三列并排 */
        UIView *three[3] = {rows.post, rows.collect, rows.history};
        CGFloat w = target.size.width / 3.0;
        CGFloat h = target.size.height;
        UIImage *icon = nil;
        UIImageView *civ = BTBPPFindImageView(rows.collect, 0);
        if (civ) icon = civ.image;

        for (NSUInteger i = 0; i < 3; i++) {
            UIView *row = three[i];
            if (!row) continue;
            row.hidden = NO;
            row.alpha = 1.0;
            CGRect rf = CGRectMake(target.origin.x + w * (CGFloat)i, target.origin.y, w, h);
            if (!CGRectEqualToRect(row.frame, rf)) row.frame = rf;
            /* 行内部的背景/点击区跟着走 */
            for (UIView *s in row.subviews) {
                if (s.bounds.size.height >= 10.0 &&
                    s.bounds.size.width >= row.bounds.size.width * 0.8) {
                    s.frame = row.bounds;
                }
            }
            /* 行内排版只做一次：重复写 frame 会反复触发 layout */
            if (!objc_getAssociatedObject(row, &kPPRestyledKey)) {
                objc_setAssociatedObject(row, &kPPRestyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                BTBPPRestyleRow(row, w, h, (i == 1 ? icon : nil));
            }
        }
        BTBLogEvent(@"[personal] 三入口已搬到胶囊位置 grid=%@ y=%.0f h=%.0f w=%.0f",
                    NSStringFromClass([container class]), target.origin.y, h, w);

        if (container.clipsToBounds) container.clipsToBounds = NO;
    }

    if (!gBTBPPDumpedOnce || BTBDebugLog) {
        gBTBPPDumpedOnce = YES;
        NSUInteger budget = 420;
        NSMutableString *out = [NSMutableString stringWithFormat:@"[personal] 视图树采样 host=%@ inTable=%d\n",
                                hostName, (int)inTable];
        BTBPPDumpTree(root, 0, &budget, out);
        BTBLogAlways(@"[personal] %@", out);
    }

    BTBLogAlways(@"[personal] 第 %ld 轮整形 host=%@ post=%d collect=%d history=%d capsule=%d",
                 (long)cnt + 1, hostName,
                 rows.post != NULL, rows.collect != NULL, rows.history != NULL,
                 rows.capsule != NULL);
}

#pragma mark - 延时复查

static char kBTBPPTimerKey;
static void BTBPPApply(id host, UIView *root);

@interface BTBPPRecheck : NSObject
@property (nonatomic, weak) UIViewController *host;
@property (nonatomic, assign) NSInteger ticks;
@end

@implementation BTBPPRecheck
- (void)tick:(NSTimer *)t {
    self.ticks += 1;
    UIViewController *h = self.host;
    if (!h || self.ticks > 6) { [t invalidate]; return; }
    if (gBTBPPDepth > 0) return;
    gBTBPPDepth = 1;
    @try { BTBPPApply(h, h.view); } @catch (NSException *e) {}
    gBTBPPDepth = 0;
}
@end

static void BTBPPScheduleRecheck(UIViewController *host) {
    if (!host) return;
    if (objc_getAssociatedObject(host, &kBTBPPTimerKey)) return;
    BTBPPRecheck *rc = [[BTBPPRecheck alloc] init];
    rc.host = host;
    rc.ticks = 0;
    NSTimer *tm = [NSTimer scheduledTimerWithTimeInterval:0.20 target:rc
                                                  selector:@selector(tick:) userInfo:nil repeats:YES];
    objc_setAssociatedObject(host, &kBTBPPTimerKey, tm, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - 钩子

static char kPPLayoutOrigKey;
static char kPPAppearOrigKey;
static char kPPSubLayoutOrigKey;

static IMP BTBPPOrigIMP(Class c, char *key) {
    for (Class k = c; k; k = class_getSuperclass(k)) {
        NSValue *v = objc_getAssociatedObject(k, key);
        if (v) return (IMP)[v pointerValue];
    }
    return NULL;
}

static UIView *BTBPPRootOf(id self) {
    if ([self isKindOfClass:[UIViewController class]]) return ((UIViewController *)self).view;
    if ([self isKindOfClass:[UIView class]]) return (UIView *)self;
    return nil;
}

/*
 * 重入保护：我们改 frame 会再次触发 layout。
 * 深度必须在「调用原实现之前」置位，否则宿主实现内部再触发一次布局时又会进到这里，
 * 形成 原实现→钩子→原实现 的无限递归（1.2.0/1.2.1 的崩溃就是这么来的）。
 */
static void BTBPPScheduleRecheck(UIViewController *host);

static void btb_pp_layout(id self, SEL _cmd) {
    if (gBTBPPDepth > 0) return;      /* 重入：连原实现一起跳过 */
    gBTBPPDepth = 1;
    @try {
        IMP orig = BTBPPOrigIMP(object_getClass(self), &kPPLayoutOrigKey);
        if (orig) ((void(*)(id, SEL))orig)(self, _cmd);
        /* layout 里不改 frame：只排延时复查，改动全部放到 layout 之外 */
        if (BTBSlimPersonal && [self isKindOfClass:[UIViewController class]]) {
            BTBPPScheduleRecheck((UIViewController *)self);
        }
    } @catch (NSException *e) {
        BTBLogAlways(@"[personal] 整形异常：%@", e.reason);
    }
    gBTBPPDepth = 0;
}

static void btb_pp_appear(id self, SEL _cmd, BOOL animated) {
    if (gBTBPPDepth > 0) return;
    gBTBPPDepth = 1;
    @try {
        IMP orig = BTBPPOrigIMP(object_getClass(self), &kPPAppearOrigKey);
        if (orig) ((void(*)(id, SEL, BOOL))orig)(self, _cmd, animated);
        if (BTBSlimPersonal) {
            BTBPPApply(self, BTBPPRootOf(self));
            if ([self isKindOfClass:[UIViewController class]])
                BTBPPScheduleRecheck((UIViewController *)self);
        }
    } @catch (NSException *e) {
        BTBLogAlways(@"[personal] 整形异常：%@", e.reason);
    }
    gBTBPPDepth = 0;
}

static void btb_pp_sublayout(id self, SEL _cmd) {
    if (gBTBPPDepth > 0) return;
    if (![self isKindOfClass:[UIView class]]) return;
    gBTBPPDepth = 1;
    @try {
        IMP orig = BTBPPOrigIMP(object_getClass(self), &kPPSubLayoutOrigKey);
        if (orig) ((void(*)(id, SEL))orig)(self, _cmd);
        /* 视图级 layoutSubviews 同样只排复查 */
        if (BTBSlimPersonal && [((UIView *)self).superview isKindOfClass:[UIView class]]) {
            UIResponder *r = (UIResponder *)self;
            while (r && ![r isKindOfClass:[UIViewController class]]) r = r.nextResponder;
            if ([r isKindOfClass:[UIViewController class]]) BTBPPScheduleRecheck((UIViewController *)r);
        }
    } @catch (NSException *e) {
        BTBLogAlways(@"[personal] 整形异常：%@", e.reason);
    }
    gBTBPPDepth = 0;
}

static BOOL BTBPPWantedClass(Class c) {
    if (!c) return NO;
    const char *raw = class_getName(c);
    if (!raw) return NO;
    NSString *name = [NSString stringWithUTF8String:raw];
    if (![name isKindOfClass:[NSString class]]) return NO;
    if ([name hasPrefix:@"_"] || [name hasPrefix:@"NS"] || [name hasPrefix:@"UI"]) return NO;
    if (!(BTBPPHas(name, @"Personal") || BTBPPHas(name, @"Profile") ||
          BTBPPHas(name, @"Mine") || BTBPPHas(name, @"Lego"))) return NO;
    Class vc = [UIViewController class], vv = [UIView class];
    for (Class k = c; k; k = class_getSuperclass(k)) {
        if (k == vc || k == vv) return YES;
    }
    return NO;
}

void BTBInstallPersonalHooks(void) {
    gBTBPPHookedClasses = [NSMutableArray array];

    int total = objc_getClassList(NULL, 0);
    if (total <= 0) { BTBLogAlways(@"[personal] 类表为空，跳过"); return; }
    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)total);
    if (!classes) return;
    total = objc_getClassList(classes, total);

    NSInteger clsCount = 0, installed = 0;
    for (int i = 0; i < total; i++) {
        Class c = classes[i];
        if (!BTBPPWantedClass(c)) continue;
        NSString *name = [NSString stringWithUTF8String:class_getName(c)];
        BOOL touched = NO;

        /* 1.7.7：去掉 layoutSubviews 的全类 swizzle。那是最重的一层（每次布局都走一遍），
           而「我的」页已经换成自建原生页，这些视图整形钩子只剩开销，没有产出。 */
        struct { SEL sel; IMP imp; char *key; } specs[2] = {
            { @selector(viewDidLayoutSubviews), (IMP)btb_pp_layout,   &kPPLayoutOrigKey },
            { @selector(viewDidAppear:),        (IMP)btb_pp_appear,   &kPPAppearOrigKey },
        };
        for (int k = 0; k < 2; k++) {
            Method m = class_getInstanceMethod(c, specs[k].sel);
            if (!m) continue;
            IMP orig = method_getImplementation(m);
            if (orig == specs[k].imp) continue;
            objc_setAssociatedObject(c, specs[k].key, [NSValue valueWithPointer:orig],
                                     OBJC_ASSOCIATION_RETAIN);
            if (!class_addMethod(c, specs[k].sel, specs[k].imp, method_getTypeEncoding(m))) {
                method_setImplementation(m, specs[k].imp);
            }
            touched = YES;
            installed++;
        }
        if (touched) { clsCount++; [gBTBPPHookedClasses addObject:name]; }
    }
    free(classes);
    BTBLogAlways(@"[personal] 钩子安装 %ld 个类 / %ld 个方法", (long)clsCount, (long)installed);
    if (gBTBPPHookedClasses.count) {
        BTBLogAlways(@"[personal] 覆盖类：%@",
                     [gBTBPPHookedClasses componentsJoinedByString:@","]);
    }
}
