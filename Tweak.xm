#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

/*
 * IslandProbe —— 只读诊断探针
 * 设计原则（把崩溃风险压到最低）：
 *   1. 不 hook 任何方法，只改 %ctor 里注册一个延迟任务
 *   2. 只读元数据：objc_getClass / class_copyMethodList / view.subviews，不 set 任何属性
 *   3. 全程 @try/@catch，任何异常都被吞掉
 *   4. 视图递归限制深度 9 层、节点 250 个，杜绝卡死主线程
 *   5. 日志写文件 + 尝试写入剪贴板，方便一键复制发回
 */

static NSString *const kLogPath = @"/var/mobile/Media/island_probe.log";
static NSMutableString *gLog = nil;

static void IPAppend(NSString *line) {
    @try {
        if (!gLog) gLog = [NSMutableString string];
        [gLog appendString:line];
        [gLog appendString:@"\n"];
    } @catch (NSException *e) {}
}

static void IPFlush(void) {
    @try {
        NSString *text = gLog ?: @"(empty)";
        NSArray *paths = @[ kLogPath, @"/tmp/island_probe.log" ];
        for (NSString *p in paths) {
            [text writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        // 尝试写入剪贴板：越狱 SpringBoard 里通常可用，失败也无妨
        @try {
            [[UIPasteboard generalPasteboard] setString:text];
        } @catch (NSException *e) {}
    } @catch (NSException *e) {}
}

// dump 某个类的方法名（只读元数据，不调用任何方法）
static void IPDumpMethods(Class cls, NSString *label) {
    @try {
        unsigned int count = 0;
        Method *list = class_copyMethodList(cls, &count);
        NSMutableArray *names = [NSMutableArray array];
        for (unsigned int i = 0; i < count && i < 200; i++) {
            SEL sel = method_getName(list[i]);
            [names addObject:NSStringFromSelector(sel)];
        }
        if (list) free(list);
        [names sortUsingSelector:@selector(compare:)];
        IPAppend([NSString stringWithFormat:@"  [%@] (%u methods)", label, count]);
        IPAppend([NSString stringWithFormat:@"    %@", [names componentsJoinedByString:@", "]]);
    } @catch (NSException *e) {
        IPAppend([NSString stringWithFormat:@"  [%@] <method dump error: %@>", label, e.reason]);
    }
}

// 递归 dump 视图层级：限深度、限节点、全程异常保护
static void IPDumpView(UIView *view, NSInteger depth, NSInteger *counter) {
    if (!view || depth > 9 || *counter > 250) return;
    @try {
        NSString *indent = [@"" stringByPaddingToLength:(NSUInteger)(depth * 2)
                                             withString:@" " startingAtIndex:0];
        NSString *cls = NSStringFromClass([view class]);
        CGRect f = [view frame];
        IPAppend([NSString stringWithFormat:@"%@%@ | f=%.0f,%.0f,%.0f,%.0f hid=%d a=%.2f",
                  indent, cls, f.origin.x, f.origin.y, f.size.width, f.size.height,
                  view.hidden, view.alpha]);
        (*counter)++;
        NSArray *subs = [view subviews] ?: @[];
        for (UIView *sub in subs) {
            IPDumpView(sub, depth + 1, counter);
        }
    } @catch (NSException *e) {
        IPAppend([NSString stringWithFormat:@"<dump err: %@>", e.reason]);
    }
}

static void IPRun(void) {
    @autoreleasepool {
        @try {
            IPAppend(@"===== IslandProbe v1 (target iOS 16.5) =====");
            @try {
                NSDateFormatter *df = [[NSDateFormatter alloc] init];
                df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
                IPAppend([NSString stringWithFormat:@"time: %@", [df stringFromDate:[NSDate date]]]);
                IPAppend([NSString stringWithFormat:@"device: %@", [[UIDevice currentDevice] model]]);
                IPAppend([NSString stringWithFormat:@"system: %@", [[UIDevice currentDevice] systemVersion]]);
            } @catch (NSException *e) {}

            // ---- [1] 类存在性：同时列带/不带下划线版本，让真机告诉我们哪个对 ----
            IPAppend(@"\n--- [1] class existence ---");
            NSArray *classes = @[
                @"SBSystemApertureWindow",
                @"SBFSecureTouchPassThroughWindow",
                @"SBSystemApertureController",
                @"SBSystemApertureContainerView",
                @"_SBSystemApertureContainerViewContentView",
                @"SBSystemApertureContainerViewContentView",
                @"_SBSystemApertureMagiciansCurtainView",
                @"SBSystemApertureMagiciansCurtainView",
                @"_SBGainMapView",
                @"SBFTouchPassThroughView",
                @"SBSystemApertureScene",
                @"SBSystemApertureElementContext",
                @"SBSystemApertureElementViewController",
                @"SBSystemApertureLayoutDescribingView",
                @"SBSystemApertureZStackView",
                @"_SBSystemApertureElementAnimationSettings"
            ];
            NSMutableArray *existing = [NSMutableArray array];
            for (NSString *name in classes) {
                @try {
                    Class c = objc_getClass([name UTF8String]);
                    if (c) {
                        [existing addObject:name];
                        IPAppend([NSString stringWithFormat:@"  EXISTS  %@", name]);
                    } else {
                        IPAppend([NSString stringWithFormat:@"  MISSING %@", name]);
                    }
                } @catch (NSException *e) {
                    IPAppend([NSString stringWithFormat:@"  ERROR   %@", name]);
                }
            }

            // ---- [2] 只 dump 我们关心的类的方法名 ----
            IPAppend(@"\n--- [2] method lists (existing classes) ---");
            for (NSString *name in existing) {
                @try {
                    Class c = objc_getClass([name UTF8String]);
                    IPDumpMethods(c, name);
                } @catch (NSException *e) {}
            }

            // ---- [3] 所有 window + 灵动岛窗口子树 ----
            IPAppend(@"\n--- [3] windows & aperture subtree ---");
            @try {
                NSArray *windows = [[UIApplication sharedApplication] windows] ?: @[];
                NSInteger counter = 0;
                for (UIWindow *w in windows) {
                    @try {
                        NSString *cls = NSStringFromClass([w class]);
                        CGRect f = [w frame];
                        IPAppend([NSString stringWithFormat:@"WINDOW %@ | f=%.0f,%.0f,%.0f,%.0f",
                                  cls, f.origin.x, f.origin.y, f.size.width, f.size.height]);
                        if ([cls rangeOfString:@"Aperture"].location != NSNotFound) {
                            IPAppend(@"  >>> aperture subtree:");
                            IPDumpView(w, 1, &counter);
                        }
                    } @catch (NSException *e) {
                        IPAppend(@"  <window dump err>");
                    }
                }
            } @catch (NSException *e) {
                IPAppend([NSString stringWithFormat:@"  <windows error: %@>", e.reason]);
            }

            IPAppend(@"\n===== END =====");
        } @catch (NSException *e) {
            IPAppend([NSString stringWithFormat:@"FATAL: %@", e.reason]);
        }
        IPFlush();
    }
}

%ctor {
    @autoreleasepool {
        // 延迟 12 秒，等 SpringBoard 完全启动、视图层级建立后再只读 dump
        @try {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                IPRun();
            });
        } @catch (NSException *e) {}
    }
}
