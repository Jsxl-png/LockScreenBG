/**
 * 锁屏背景通知·合集 2.0 (LockScreenBG) —— com.wxk.lockscreenbg
 *
 * 六场景配置，每处独立开关/素材/声音/音量；五处原有渲染保持原架构，控制中心使用动态安全宿主：
 *   ① 消息背景      —— 锁屏/横幅通知卡片（iOS 16 实测类名 NCNotificationListCell）
 *   ② 选项按钮背景  —— 通知左滑「选项」按钮（按按钮标题匹配）
 *   ③ 清除按钮背景  —— 通知左滑「清除」按钮 + 列表清除按钮（按标题匹配）
 *   ④ 锁屏整体背景  —— 挂进 CSCoverSheetView（紧贴系统壁纸层上、内容层下）
 *   ⑤ 桌面背景      —— 自建独立窗口夹在「系统壁纸之上、图标之下」
 *   ⑥ 控制中心      —— 读取并保留配置；未验证安全宿主时不猜测挂载
 *
 * 关键技术决策（全部有本机实测背书）：
 *   - 桌面背景沿用 DesktopWallpaper 2.3.6 的自建窗口架构：0.3s GCD 主队列轮询
 *     （NSTimer 挂错 run loop 会永不触发——2.3.6 已根治）、窗口层级每跳重探测、
 *     显示/播放/声音三层分离、Ambient+混音音频会话、五路前台信号。
 *   - 锁屏整体背景沿用 LockBGCollection 1.0.1 的 CSCoverSheetView 挂载法 +
 *     宿主 layoutSubviews 即时重排 + 只搬家不重建。
 *   - 通知卡片背景沿用 LockNCBackground 的「垫在系统毛玻璃上面、文字下面」插入法。
 *   - 钩子一律走「运行时安全挂钩」：类不存在 / 类没有自己声明 layoutSubviews
 *     都不装钩子（Logos %hook 对不存在的类会传 NULL 给 MSHookMessageEx，
 *     对继承来的方法会污染整个继承链——两个坑都绕开），由 0.3s 轮询兜底。
 *   - 选项/清除按钮：优先 hook NCNotificationListCellActionButton /
 *     NCNotificationListClearButton（iOS 16 类名，TheAppleWiki + 多方插件实证），
 *     同时在通知卡片里按标题兜底遍历 UIButton，类名漂移也能命中。
 *   - 素材库与 DesktopWallpaper 2.3.x 共用同一目录/索引（/var/mobile/Documents/桌面壁纸），
 *     老用户的素材与「当前桌面背景」自动迁移进来。
  - rootless / roothide 双方案，arm64 + arm64e 双架构。
 */
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <notify.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <unistd.h>   // getpid()（BKS 进程状态查询）
#import <dlfcn.h>
#import <math.h>

#import "LSBGShared.h"

static NSString * const kFolder    = @"/var/mobile/Documents/桌面壁纸";
static NSString * const kPrefsID   = @"com.wxk.lockscreenbg";
static NSString *kPlistPath = nil; // 入口中解析；保留真实 mobile 偏好路径优先
static NSString * const kDiagFile  = @"/var/mobile/Documents/桌面壁纸/diag.plist";
static NSString * const kVersion   = @"3.0.1";
static const char      *kChangedNotify = "com.wxk.lockscreenbg/changed";
static const char      *kRebuildNotify = "com.wxk.lockscreenbg/rebuild";

// 旧 DesktopWallpaper 域名与素材目录（迁移用）
static NSString * const kOldPrefsID   = @"com.yourname.desktopwallpaper";

#pragma mark - Rootless / RootHide 路径（不枚举随机 jbroot，不改素材目录）

static NSString *gJBRoot = nil;
static NSDictionary *gFileConfig = nil;

static NSString *LSBGDetectJBRoot(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    // 从本 dylib 的真实加载路径提取前缀；RootHide 的随机 .jbroot 同样适用。
    Dl_info info = {};
    if (dladdr((const void *)&kVersion, &info) && info.dli_fname) {
        NSString *image = [[NSString stringWithUTF8String:info.dli_fname] stringByResolvingSymlinksInPath];
        for (NSString *suffix in @[@"/Library/MobileSubstrate/DynamicLibraries/", @"/usr/lib/TweakInject/"]) {
            NSRange r = [image rangeOfString:suffix options:NSBackwardsSearch];
            if (r.location == NSNotFound || r.location == 0) continue; // 不采用 rootful 的空前缀
            NSString *root = [image substringToIndex:r.location];
            BOOL isDir = NO;
            if ([fm fileExistsAtPath:root isDirectory:&isDir] && isDir) return root;
        }
    }
    BOOL isDir = NO;
    if ([fm fileExistsAtPath:@"/var/jb" isDirectory:&isDir] && isDir) {
        NSString *root = [@"/var/jb" stringByResolvingSymlinksInPath];
        if (root.length > 1) return root;
    }
    return nil;
}

static NSArray<NSString *> *LSBGPreferenceDirectories(void) {
    NSMutableArray *dirs = [NSMutableArray arrayWithObject:@"/var/mobile/Library/Preferences"];
    if (gJBRoot.length) {
        NSString *relocated = [gJBRoot stringByAppendingPathComponent:@"var/mobile/Library/Preferences"];
        if (![dirs containsObject:relocated]) [dirs addObject:relocated];
    }
    return dirs;
}

static NSString *LSBGPreferencesPath(NSString *domain) {
    NSString *filename = [domain stringByAppendingPathExtension:@"plist"];
    for (NSString *dir in LSBGPreferenceDirectories()) {
        NSString *path = [dir stringByAppendingPathComponent:filename];
        if ([[NSFileManager defaultManager] fileExistsAtPath:path]) return path;
    }
    return [@"/var/mobile/Library/Preferences" stringByAppendingPathComponent:filename];
}

static NSString *LSBGExistingMediaPath(NSString *path) {
    if (![path isKindOfClass:[NSString class]] || !path.length) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:path]) return path; // 原来的真实数据路径始终优先
    if (gJBRoot.length && [path hasPrefix:@"/var/jb/"]) {
        NSString *relocated = [gJBRoot stringByAppendingPathComponent:[path substringFromIndex:8]];
        if ([fm fileExistsAtPath:relocated]) return relocated;
    }
    return nil;
}

#pragma mark - 配置（六处位置：启用 / 声音 / 音量 / 当前素材路径）

typedef struct {
    BOOL        enabled;
    BOOL        sound;
    NSString   *path;      // 当前素材绝对路径（空 = 未选）
    float       volume;    // 0~1，所有场景默认 0.5
} LSBGLocation;

static LSBGLocation gMsg  = {NO, NO, nil, 0.5f};   // 消息背景
static LSBGLocation gOpt  = {NO, NO, nil, 0.5f};   // 选项按钮背景
static LSBGLocation gClr  = {NO, NO, nil, 0.5f};   // 清除按钮背景
static LSBGLocation gLock = {NO, NO, nil, 0.5f};   // 锁屏整体背景
static LSBGLocation gHome = {NO, NO, nil, 0.5f};   // 桌面背景
static LSBGLocation gCC   = {NO, NO, nil, 0.5f};   // 控制中心背景
static BOOL        gCCVisible = NO;
static UIView     *gCCView = nil;
static __weak UIView *gCCContainer = nil;
static NSString   *gCCCurPath = nil;
static NSTimeInterval gCCLastScan = 0;
static BOOL        gMasterEnabled = YES;
static float       gLockOpacity = 1.0;
static BOOL        gDebug = NO;

static NSString *LSBGLocationPath(LSBGLocation *loc) {
    return loc ? LSBGExistingMediaPath(loc->path) : nil;
}
static BOOL LSBGIsVideoPath(NSString *p) {
    if (!p.length) return NO;
    NSString *e = p.pathExtension.lowercaseString;
    return [e isEqualToString:@"mp4"] || [e isEqualToString:@"mov"] || [e isEqualToString:@"m4v"];
}

#pragma mark - 诊断

static NSString *LSBGNow(void) {
    return [NSDateFormatter localizedStringFromDate:[NSDate date]
                                          dateStyle:NSDateFormatterShortStyle
                                          timeStyle:NSDateFormatterMediumStyle];
}

static void LSBGHB(NSDictionary *kv) {
    @try {
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:[kDiagFile stringByDeletingLastPathComponent]
      withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithContentsOfFile:kDiagFile];
        if (!d) d = [NSMutableDictionary dictionary];
        [d addEntriesFromDictionary:kv];
        [d setObject:kVersion forKey:@"version"];
        [d setObject:LSBGNow() forKey:@"updatedAt"];
        [d writeToFile:kDiagFile atomically:YES];
    } @catch (NSException *e) {}
}

static void LSBGDiagLine(NSString *line) {
    if (!gDebug) return;
    @try {
        NSString *f = [kFolder stringByAppendingPathComponent:@"debug.txt"];
        NSString *cur = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil] ?: @"";
        NSString *out = [NSString stringWithFormat:@"%@[%@] %@\n", cur, [NSDate date], line];
        if (out.length > 120000) out = [out substringFromIndex:out.length - 60000];
        [out writeToFile:f atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } @catch (NSException *e) {}
}

#pragma mark - 配置读取（真实文件优先，CFPreferences 兜底——rootless 下两个进程视图可能不一致）

static id LSBGPref(NSString *key) {
    @try {
        if (gFileConfig[key] != nil) return gFileConfig[key];
        return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                          (__bridge CFStringRef)kPrefsID));
    } @catch (NSException *e) { return nil; }
}

static float LSBGVolumeValue(id value) {
    if (![value respondsToSelector:@selector(floatValue)]) return 0.5f;
    float volume = [value floatValue];
    if (!isfinite(volume)) return 0.5f;
    return fminf(1.0f, fmaxf(0.0f, volume));
}

static void LSBGLoadLocation(LSBGLocation *loc, NSString *prefix) {
    id v = LSBGPref([prefix stringByAppendingString:@"Enabled"]);
    loc->enabled = [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;
    v = LSBGPref([prefix stringByAppendingString:@"Sound"]);
    loc->sound = [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;
    loc->volume = LSBGVolumeValue(LSBGPref([prefix stringByAppendingString:@"Volume"]));
    v = LSBGPref([prefix stringByAppendingString:@"Path"]);
    loc->path = [v isKindOfClass:[NSString class]] ? v : nil;
}

static NSString *gCfgSig = nil;   // 配置指纹：变了就立即刷新已显示的界面

static void LSBGLoadConfig(BOOL force) {
    @autoreleasepool {
        static NSTimeInterval last = 0;
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if (!force && now - last < 0.25) return;
        last = now;

        // 每轮只读一份文件快照，避免六场景各键重复读取 plist。
        if (force) CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsID);
        kPlistPath = LSBGPreferencesPath(kPrefsID);
        gFileConfig = [NSDictionary dictionaryWithContentsOfFile:kPlistPath];
        LSBGLoadLocation(&gMsg,  @"msg");
        LSBGLoadLocation(&gOpt,  @"opt");
        LSBGLoadLocation(&gClr,  @"clr");
        LSBGLoadLocation(&gLock, @"lock");
        LSBGLoadLocation(&gHome, @"home");
        LSBGLoadLocation(&gCC,   @"cc");

        // 总开关默认开；六个独立场景默认关，不回写或覆盖已保存的开关。
        id mv = LSBGPref(LSBG_KEY_MASTER_ENABLED);
        gMasterEnabled = [mv respondsToSelector:@selector(boolValue)] ? [mv boolValue] : YES;
        if (!gMasterEnabled) {
            gMsg.enabled  = NO;
            gOpt.enabled  = NO;
            gClr.enabled  = NO;
            gLock.enabled = NO;
            gHome.enabled = NO;
            gCC.enabled   = NO;
        }

        // 锁屏透明度维持旧版固定 100%，音量独立读取。
        gLockOpacity = 1.0f;
        id v = LSBGPref(LSBG_KEY_DEBUG);
        gDebug = [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;

        // 指纹包含六场景音量（不只桌面），保留 float 精度以响应实时滑杆。
        // 路径只用于内存比较，诊断不再输出配置指纹中的私人文件路径。
        NSString *sig = [NSString stringWithFormat:@"%d|%d%d%@|%.9g|%d%d%@|%.9g|%d%d%@|%.9g|%d%d%@|%.9g|%d%d%@|%.9g|%d%d%@|%.9g",
                         gMasterEnabled ? 1 : 0,
                         gMsg.enabled, gMsg.sound, gMsg.path ?: @"-", gMsg.volume,
                         gOpt.enabled, gOpt.sound, gOpt.path ?: @"-", gOpt.volume,
                         gClr.enabled, gClr.sound, gClr.path ?: @"-", gClr.volume,
                         gLock.enabled, gLock.sound, gLock.path ?: @"-", gLock.volume,
                         gHome.enabled, gHome.sound, gHome.path ?: @"-", gHome.volume,
                         gCC.enabled, gCC.sound, gCC.path ?: @"-", gCC.volume];
        if (![sig isEqualToString:gCfgSig]) {
            gCfgSig = [sig copy];
            LSBGHB(@{@"config": @"six-scenes-loaded", @"lastStage": @"config-loaded"});
            LSBGDiagLine(@"六场景配置变化（路径仅在内存比较）");
        }
    }
}

#pragma mark - 锁屏 / 前台判断（DesktopWallpaper 2.3.6 同款，本机验证过）

static BOOL LSBGIsLocked(void) {
    @try {
        Class cls = objc_getClass("SBLockScreenManager");
        if (!cls) return NO;
        id inst = ((id(*)(Class, SEL))objc_msgSend)(cls, @selector(sharedInstance));
        if (!inst) return NO;
        return ((BOOL(*)(id, SEL))objc_msgSend)(inst, @selector(isUILocked));
    } @catch (NSException *e) { return NO; }
}

static NSInteger LSBGSBAppState(void) {
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        if (!app || ![app respondsToSelector:@selector(applicationState)]) return -1;
        return ((NSInteger(*)(id, SEL))objc_msgSend)(app, @selector(applicationState));
    } @catch (NSException *e) { return -1; }
}

static BOOL LSBGSpringBoardActive(void) {
    NSInteger st = LSBGSBAppState();
    return (st < 0) ? YES : (st == 0);
}

static NSString *LSBGFrontMostBundle(void) {
    @try {
        id app = nil;
        id sbApp = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        SEL a11y = @selector(_accessibilityFrontMostApplication);
        if (sbApp && [sbApp respondsToSelector:a11y])
            app = ((id(*)(id, SEL))objc_msgSend)(sbApp, a11y);
        if (!app) {
            Class cls = objc_getClass("SBApplicationController");
            if (cls) {
                id ctrl = ((id(*)(Class, SEL))objc_msgSend)(cls, @selector(sharedInstance));
                if (ctrl) {
                    if ([ctrl respondsToSelector:a11y])
                        app = ((id(*)(id, SEL))objc_msgSend)(ctrl, a11y);
                    if (!app && [ctrl respondsToSelector:@selector(frontMostApplication)])
                        app = ((id(*)(id, SEL))objc_msgSend)(ctrl, @selector(frontMostApplication));
                    if (!app) @try { app = [ctrl valueForKey:@"_accessibilityFrontMostApplication"]; } @catch (NSException *e) {}
                    if (!app) @try { app = [ctrl valueForKey:@"frontMostApplication"]; } @catch (NSException *e) {}
                }
            }
        }
        if (!app) return nil;
        SEL bsel = @selector(bundleIdentifier);
        if (![app respondsToSelector:bsel]) return nil;
        id bid = ((id(*)(id, SEL))objc_msgSend)(app, bsel);
        return [bid isKindOfClass:[NSString class]] ? bid : nil;
    } @catch (NSException *e) { return nil; }
}

static NSInteger LSBGBKSState(void) {
    @try {
        Class cls = objc_getClass("BKSApplicationStateMonitor");
        if (!cls) return -1;
        id mon = [[cls alloc] init];
        if (!mon || ![mon respondsToSelector:@selector(mostElevatedApplicationStateForPID:)]) return -1;
        pid_t pid = getpid();
        return ((NSInteger(*)(id, SEL, pid_t))objc_msgSend)(mon, @selector(mostElevatedApplicationStateForPID:), pid);
    } @catch (NSException *e) { return -1; }
}

static BOOL LSBGAnySceneActive(void) {
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        if (!app || ![app respondsToSelector:@selector(connectedScenes)]) return YES;
        id scenes = ((id(*)(id, SEL))objc_msgSend)(app, @selector(connectedScenes));
        if (!scenes) return YES;
        if ([scenes respondsToSelector:@selector(count)]) {
            NSInteger n = ((NSInteger(*)(id, SEL))objc_msgSend)(scenes, @selector(count));
            if (n <= 0) return YES;
        }
        if (![scenes conformsToProtocol:@protocol(NSFastEnumeration)]) return YES;
        for (id s in scenes) {
            if (![s respondsToSelector:@selector(activationState)]) continue;
            NSInteger st = ((NSInteger(*)(id, SEL))objc_msgSend)(s, @selector(activationState));
            if (st == 0) return YES;
        }
        return NO;
    } @catch (NSException *e) { return YES; }
}

static BOOL LSBGFrontmostIsDesktop(void) {
    @try {
        Class wsCls = objc_getClass("SBMainWorkspace");
        if (!wsCls) return YES;
        id ws = ((id(*)(Class, SEL))objc_msgSend)(wsCls, @selector(sharedInstance));
        if (!ws) return YES;
        id state = nil;
        SEL sel = @selector(currentLayoutState);
        if ([ws respondsToSelector:sel]) state = ((id(*)(id, SEL))objc_msgSend)(ws, sel);
        if (!state) @try { state = [ws valueForKey:@"currentLayoutState"]; } @catch (NSException *e) {}
        if (!state) @try { state = [ws valueForKey:@"_currentLayoutState"]; } @catch (NSException *e) {}
        if (!state) return YES;
        id elements = nil;
        @try { elements = [state valueForKey:@"elements"]; } @catch (NSException *e) {}
        if (!elements) @try { elements = [state valueForKey:@"_elements"]; } @catch (NSException *e) {}
        if (!elements) @try { elements = [state valueForKey:@"layoutElements"]; } @catch (NSException *e) {}
        if (!elements) return YES;
        if (![elements conformsToProtocol:@protocol(NSFastEnumeration)]) return YES;
        for (id el in elements) {
            @try {
                id ent = [el valueForKey:@"workspaceEntity"];
                NSString *cn = ent ? NSStringFromClass([ent class]) : @"";
                if (![cn isEqualToString:@"SBApplication"]) continue;
                NSString *bid = nil;
                if ([ent respondsToSelector:@selector(bundleIdentifier)])
                    bid = ((id(*)(id, SEL))objc_msgSend)(ent, @selector(bundleIdentifier));
                if ([bid isKindOfClass:[NSString class]] && [bid isEqualToString:@"com.apple.springboard"]) continue;
                return NO;
            } @catch (NSException *e) {}
        }
        return YES;
    } @catch (NSException *e) { return YES; }
}

static BOOL gSBLifecycleInactive = NO;

static BOOL LSBGAppIsFront(void) {
    NSString *bid = LSBGFrontMostBundle();
    if (bid.length > 0 && ![bid isEqualToString:@"com.apple.springboard"]) return YES;
    if (!LSBGFrontmostIsDesktop()) return YES;
    if (gSBLifecycleInactive) return YES;
    if (!LSBGAnySceneActive()) return YES;
    NSInteger bks = LSBGBKSState();
    // ★ 2.0.1 关键修复：原来这里是 `if (bks == 4 || bks == 8) return YES;`，
    //   把「SpringBoard 自己在前台」误判成「有 App 盖住桌面」——桌面背景永远不显示。
    //   symptomsd 实证：SBApplicationStateKey = 8 = ForegroundRunning（最前 App 就是 8），
    //   桌面上 SpringBoard 自己就是最前 → bks 恒等于 8 → visible 恒为 NO。
    //   4 = 后台挂起才真是被 App 盖住（且另有四路信号兜底，这路只当双保险）。
    if (bks == 4) return YES;
    return NO;
}

#pragma mark - 音频会话（Ambient + 混音；出不出声以会话能否真实激活为唯一真相）

static BOOL      gSessionOn       = NO;
static BOOL      gInterrupted     = NO;   // 仅诊断记录，不参与门控（2.3.5 修复的锁死根因）
static NSTimeInterval gSessionRetryAt = 0;

static void LSBGKillAudioSession(void) {
    if (!gSessionOn) return;
    gSessionOn = NO;
    gSessionRetryAt = 0;
    @try { [[AVAudioSession sharedInstance] setActive:NO error:nil]; } @catch (NSException *e) {}
}

static void LSBGRestoreAudioSession(void) {
    if (gSessionOn) return;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (now < gSessionRetryAt) return;
    gSessionRetryAt = now + 1.0;
    @try {
        NSError *e1 = nil, *e2 = nil;
        AVAudioSession *s = [AVAudioSession sharedInstance];
        [s setCategory:AVAudioSessionCategoryAmbient withOptions:AVAudioSessionCategoryOptionMixWithOthers error:&e1];
        [s setActive:YES error:&e2];
        gSessionOn = (e2 == nil);
        if (e2 == nil) gInterrupted = NO;
        if (e2) LSBGHB(@{@"lastError": [e2 localizedDescription] ?: @"session-active-failed",
                         @"lastStage": @"session-restore-failed"});
    } @catch (NSException *e) { gSessionOn = NO; }
}

#pragma mark - 素材加载（视频 / GIF / 静态图）

static UIImage *LSBGGIFImage(NSString *path, BOOL (^cancelled)(void)) {
    @try {
        NSURL *url = [NSURL fileURLWithPath:path];
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        if (!src) return nil;
        if (cancelled && cancelled()) { CFRelease(src); return nil; }
        size_t n = CGImageSourceGetCount(src);
        if (n == 0) { CFRelease(src); return nil; }
        if (n == 1) {
            NSDictionary *singleOptions = @{
                (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @960
            };
            if (cancelled && cancelled()) { CFRelease(src); return nil; }
            CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)singleOptions);
            CFRelease(src);
            if (!cg) return nil;
            UIImage *image = [UIImage imageWithCGImage:cg];
            CGImageRelease(cg);
            return image;
        }
        NSDictionary *downsampleOptions = @{
            (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @384
        };
        NSMutableArray<UIImage *> *frames = [NSMutableArray array];
        NSTimeInterval total = 0;
        size_t stride = MAX((size_t)1, (n + 47) / 48);
        for (size_t i = 0; i < n; i += stride) {
            if (cancelled && cancelled()) { CFRelease(src); return nil; }
            CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, i, (__bridge CFDictionaryRef)downsampleOptions);
            if (!cg) continue;
            [frames addObject:[UIImage imageWithCGImage:cg]];
            CGImageRelease(cg);
            NSTimeInterval segmentDuration = 0;
            size_t end = MIN(n, i + stride);
            for (size_t j = i; j < end; j++) {
                if (cancelled && cancelled()) { CFRelease(src); return nil; }
                NSTimeInterval delay = 0.1;
                CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, j, NULL);
                if (props) {
                    CFDictionaryRef gifDict = (CFDictionaryRef)CFDictionaryGetValue(props, kCGImagePropertyGIFDictionary);
                    if (gifDict) {
                        CFNumberRef num = (CFNumberRef)CFDictionaryGetValue(gifDict, kCGImagePropertyGIFDelayTime);
                        double dd = 0;
                        if (num && CFNumberGetValue(num, kCFNumberDoubleType, &dd) && dd > 0.011) delay = dd;
                    }
                    CFRelease(props);
                }
                segmentDuration += delay;
            }
            total += segmentDuration;
        }
        CFRelease(src);
        if (!frames.count) return nil;
        return [UIImage animatedImageWithImages:frames duration:total];
    } @catch (NSException *e) { return nil; }
}


static UIImage *LSBGStillImageDownsampled(NSString *path, BOOL (^cancelled)(void)) {
    if (cancelled && cancelled()) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!source) return nil;
    if (cancelled && cancelled()) { CFRelease(source); return nil; }
    NSDictionary *options = @{
        (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @960
    };
    CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!cg) return nil;
    UIImage *image = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return image;
}

static BOOL LSBGImageRequestCancelled(UIImageView *view, const void *key, id token) {
    if (!view) return YES;
    @synchronized(view) {
        return objc_getAssociatedObject(view, key) != token;
    }
}

static void LSBGSetImageAsync(UIImageView *imageView, NSString *path) {
    if (!imageView || !path.length) return;
    static const void *key = (const void *)"lsbg.async.image.request";
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        queue = dispatch_queue_create("com.wxk.lockscreenbg.image-decode", attr);
    });
    NSObject *token = [NSObject new];
    @synchronized(imageView) {
        objc_setAssociatedObject(imageView, key, token, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    __weak UIImageView *weakView = imageView;
    BOOL (^cancelled)(void) = ^BOOL{
        return LSBGImageRequestCancelled(weakView, key, token);
    };
    dispatch_async(queue, ^{
        @autoreleasepool {
            if (cancelled()) return;
            UIImage *image = [path.pathExtension.lowercaseString isEqualToString:@"gif"]
                ? LSBGGIFImage(path, cancelled) : LSBGStillImageDownsampled(path, cancelled);
            if (!image || cancelled()) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                UIImageView *view = weakView;
                if (!view || cancelled()) return;
                view.image = image;
            });
        }
    });
}

// 视频背景视图：AVPlayerLayer + 循环 + 声音/音量可控 + 可见性播放控制
@interface LSBGVideoView : UIView
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) id loopObserver;
@property (nonatomic, assign) BOOL  soundOn;
@property (nonatomic, assign) float volume;
- (void)loadMedia:(NSString *)path sound:(BOOL)sound volume:(float)volume;
- (void)updateSound:(BOOL)sound volume:(float)volume;
- (void)setActive:(BOOL)active;
@end

@implementation LSBGVideoView
+ (Class)layerClass { return [AVPlayerLayer class]; }
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        // 2.1.5：子类 LSBGLockFrameVideoView 的 layerClass 是普通 CALayer，
        // 这里做类型保护，避免对普通 CALayer 发 videoGravity 崩溃。
        if ([self.layer isKindOfClass:[AVPlayerLayer class]]) {
            AVPlayerLayer *l = (AVPlayerLayer *)self.layer;
            l.videoGravity = AVLayerVideoGravityResizeAspectFill;
            l.backgroundColor = [UIColor blackColor].CGColor;
        }
        self.opaque = YES;
        self.userInteractionEnabled = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    return self;
}
- (void)loadMedia:(NSString *)path sound:(BOOL)sound volume:(float)volume {
    if (self.loopObserver) { [[NSNotificationCenter defaultCenter] removeObserver:self.loopObserver]; self.loopObserver = nil; }
    AVPlayer *p = [AVPlayer playerWithURL:[NSURL fileURLWithPath:path]];
    self.soundOn = sound;
    self.volume  = MIN(1.0f, MAX(0.0f, volume));
    p.muted = !sound;
    p.volume = self.volume;
    p.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    self.player = p;
    ((AVPlayerLayer *)self.layer).player = p;
    // 2.0.4→2.0.5：直接 play，不做任何 seek。播放中的 seek 也有精确解码
    // 停顿，且 currentTime 稍大时 seek 回 0 会造成画面跳变（「停一下从头」）。
    // 首帧冷启动交给 AVFoundation 自身优化
    [p play];
    self.loopObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                                                                        object:p.currentItem
                                                                         queue:[NSOperationQueue mainQueue]
                                                                    usingBlock:^(NSNotification *note) {
        AVPlayerItem *item = (AVPlayerItem *)note.object;
        if (item) [item seekToTime:kCMTimeZero completionHandler:nil];
    }];
}
- (void)updateSound:(BOOL)sound volume:(float)volume {
    self.soundOn = sound;
    self.volume = MIN(1.0f, MAX(0.0f, volume));
    self.player.muted = !sound;
    self.player.volume = self.volume;
}
- (void)setActive:(BOOL)active {
    AVPlayer *p = self.player;
    if (!p) return;
    if (active) {
        // 2.0.4：恢复路径不做 seek——seekToTime: 是异步的，play 会被
        // pending seek 压住，seek 完成后 rate 归零且无人补 play，
        // tick 每 0.3s 又发起新 seek → 循环卡住（2.0.3 回归根因）。
        // pause→play 直接恢复，decoder 重建交给 AVFoundation
        if (p.rate == 0.0) [p play];
    }
    else { if (p.rate != 0.0) [p pause]; }
}
- (void)dealloc {
    [self.player pause];
    if ([self.layer isKindOfClass:[AVPlayerLayer class]])
        ((AVPlayerLayer *)self.layer).player = nil;
    if (self.loopObserver) [[NSNotificationCenter defaultCenter] removeObserver:self.loopObserver];
}
@end

// ===== 2.1.5：锁屏专用「帧渲染」视频视图 =====
// 根因：AVPlayerLayer 是硬件视频合成层，画面脱离普通 layer 树的 z-order，
// 无论 zPosition 设多少都浮在最上面 → 100% 不透明时盖住 iOS18 时间（2.1.2~2.1.4 三次失败实证）。
// 方案：AVPlayer 只负责解码+声音，用 AVPlayerItemVideoOutput 逐帧取出 CVPixelBuffer，
// 绘制到「普通 CALayer」的 contents。普通 layer 的 zPosition 完全生效 → 沉到时间 hosted layer 之下。
// 仅锁屏背景用本类；桌面/通知背景仍用 LSBGVideoView（AVPlayerLayer），行为不变。
@interface LSBGLockFrameVideoView : LSBGVideoView
@property (nonatomic, strong) AVPlayerItemVideoOutput *videoOutput;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, strong) CIContext *ciContext;
@property (nonatomic, strong) dispatch_queue_t frameQueue;
@property (nonatomic, assign) BOOL frameRenderInFlight;
@property (nonatomic, assign) BOOL frameActive;
@property (nonatomic, assign) uint64_t renderGeneration;
@end

@implementation LSBGLockFrameVideoView
// 关键：普通 CALayer（不是 AVPlayerLayer），zPosition 才生效、能沉到时间之下
+ (Class)layerClass { return [CALayer class]; }
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.contentsGravity = kCAGravityResizeAspectFill;
        self.layer.masksToBounds   = YES;
        self.layer.backgroundColor = [UIColor blackColor].CGColor;
        self.opaque = YES;
        self.userInteractionEnabled = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _ciContext = [CIContext contextWithOptions:@{
            kCIContextUseSoftwareRenderer: @NO,
            kCIContextCacheIntermediates: @NO
        }];
        _frameQueue = dispatch_queue_create("com.wxk.lockscreenbg.frame-render", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}
- (void)loadMedia:(NSString *)path sound:(BOOL)sound volume:(float)volume {
    self.frameActive = NO;
    self.renderGeneration++;
    [self stopDisplay];
    if (self.loopObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:self.loopObserver];
        self.loopObserver = nil;
    }
    [self.player pause];
    [self.player replaceCurrentItemWithPlayerItem:nil];
    self.player = nil;
    self.videoOutput = nil;
    self.layer.contents = nil;

    // Bi-planar YUV avoids an unnecessary BGRA copy before Core Image conversion.
    NSDictionary *pxAttrs = @{(__bridge id)kCVPixelBufferPixelFormatTypeKey:
                                  @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)};
    AVPlayerItemVideoOutput *out = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:pxAttrs];
    self.videoOutput = out;

    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[NSURL fileURLWithPath:path]];
    [item addOutput:out];
    AVPlayer *p = [AVPlayer playerWithPlayerItem:item];
    self.soundOn = sound;
    self.volume = MIN(1.0f, MAX(0.0f, volume));
    p.muted = !sound;
    p.volume = self.volume;
    p.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    self.player = p;

    self.loopObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                                                                        object:item
                                                                         queue:[NSOperationQueue mainQueue]
                                                                    usingBlock:^(NSNotification *note) {
        AVPlayerItem *it = (AVPlayerItem *)note.object;
        if (it) [it seekToTime:kCMTimeZero completionHandler:nil];
    }];
    [p play]; // Warm decoder immediately; off-screen prewarm pauses before creating a display link.
    [self startDisplay];
}
- (void)startDisplay {
    if (self.displayLink || !self.frameActive) return;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(drawFrame:)];
    link.preferredFramesPerSecond = 20; // cap conversion work; AV decode remains hardware accelerated
    self.displayLink = link;
    [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}
- (void)stopDisplay {
    if (self.displayLink) { [self.displayLink invalidate]; self.displayLink = nil; }
}
- (void)drawFrame:(CADisplayLink *)link {
    AVPlayerItemVideoOutput *out = self.videoOutput;
    if (!self.frameActive || self.frameRenderInFlight || !out || !self.player) return;
    CMTime t = [out itemTimeForHostTime:CACurrentMediaTime()];
    if (![out hasNewPixelBufferForItemTime:t]) return;
    CVPixelBufferRef px = [out copyPixelBufferForItemTime:t itemTimeForDisplay:NULL];
    if (!px) return;

    // Keep Core Image rendering off SpringBoard's main thread. A single in-flight
    // frame drops stale work rather than building an unbounded render backlog.
    self.frameRenderInFlight = YES;
    uint64_t generation = self.renderGeneration;
    CIContext *context = self.ciContext;
    dispatch_queue_t queue = self.frameQueue;
    __weak typeof(self) weakSelf = self;
    dispatch_async(queue, ^{
        UIImage *frameImage = nil;
        @autoreleasepool {
            CIImage *image = [CIImage imageWithCVPixelBuffer:px];
            CGRect extent = image.extent;
            CGFloat longest = MAX(CGRectGetWidth(extent), CGRectGetHeight(extent));
            if (longest > 960.0) {
                CGFloat scale = 960.0 / longest;
                image = [image imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
            }
            CGImageRef cg = [context createCGImage:image fromRect:image.extent];
            if (cg) {
                frameImage = [UIImage imageWithCGImage:cg scale:1.0 orientation:UIImageOrientationUp];
                CGImageRelease(cg);
            }
        }
        CVPixelBufferRelease(px);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self.frameRenderInFlight = NO;
            if (!frameImage || !self.frameActive || generation != self.renderGeneration) return;
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            self.layer.contents = (__bridge id)frameImage.CGImage;
            [CATransaction commit];
        });
    });
}
- (void)updateSound:(BOOL)sound volume:(float)volume {
    self.soundOn = sound;
    self.volume  = MIN(1.0f, MAX(0.0f, volume));
    self.player.muted = !sound;
    self.player.volume = self.volume;
}
- (void)setActive:(BOOL)active {
    AVPlayer *p = self.player;
    if (!p) return;
    if (active) {
        self.frameActive = YES;
        if (p.rate == 0.0) [p play];
        [self startDisplay];
    } else {
        if (self.frameActive) self.renderGeneration++;
        self.frameActive = NO;
        if (p.rate != 0.0) [p pause];
        [self stopDisplay];
    }
}
- (void)dealloc {
    self.frameActive = NO;
    self.renderGeneration++;
    [self stopDisplay];
    [self.player pause];
    [self.player replaceCurrentItemWithPlayerItem:nil];
    self.layer.contents = nil;
    if (self.loopObserver) [[NSNotificationCenter defaultCenter] removeObserver:self.loopObserver];
}
@end

// dim: 黑色遮罩浓度（卡片/按钮用，保证文字看得清；锁屏/桌面传 0）
static UIView *LSBGMakeBackground(NSString *path, BOOL sound, float volume, CGFloat dim) {
    if (!path.length) return nil;
    UIView *bg = nil;
    if (LSBGIsVideoPath(path)) {
        LSBGVideoView *v = [[LSBGVideoView alloc] initWithFrame:CGRectZero];
        [v loadMedia:path sound:sound volume:volume];
        bg = v;
    } else {
        bg = [[UIImageView alloc] initWithFrame:CGRectZero];
    }
    bg.contentMode = UIViewContentModeScaleAspectFill;
    bg.clipsToBounds = YES;
    bg.backgroundColor = [UIColor blackColor];
    bg.userInteractionEnabled = NO;
    bg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if (dim > 0.001f) {
        UIView *dimv = [[UIView alloc] initWithFrame:bg.bounds];
        dimv.backgroundColor = [UIColor colorWithWhite:0 alpha:dim];
        dimv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        dimv.userInteractionEnabled = NO;
        [bg addSubview:dimv];
    }
    if ([bg isKindOfClass:[UIImageView class]]) LSBGSetImageAsync((UIImageView *)bg, path);
    return bg;
}

// 2.1.5：锁屏背景专用构造——视频使用普通 CALayer 帧渲染层。
static UIView *LSBGMakeLockBackground(NSString *path, BOOL sound, float volume) {
    if (!path.length) return nil;
    UIView *bg = nil;
    if (LSBGIsVideoPath(path)) {
        LSBGLockFrameVideoView *v = [[LSBGLockFrameVideoView alloc] initWithFrame:CGRectZero];
        [v loadMedia:path sound:sound volume:volume];
        bg = v;
        LSBGDiagLine(@"锁屏视频=帧渲染模式(普通CALayer)");
    } else {
        bg = [[UIImageView alloc] initWithFrame:CGRectZero];
    }
    bg.contentMode = UIViewContentModeScaleAspectFill;
    bg.clipsToBounds = YES;
    bg.backgroundColor = [UIColor blackColor];
    bg.userInteractionEnabled = NO;
    bg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if ([bg isKindOfClass:[UIImageView class]]) LSBGSetImageAsync((UIImageView *)bg, path);
    return bg;
}

#pragma mark - 2.2.0 自绘锁屏时钟
// 系统锁屏时间是 CALayerHost（独立合成层），本地 z/顺序/mask 都无法让它叠在素材之上
// （2.1.2~2.1.7 六版已证）。故素材完整铺满，自绘一个仿系统样式的镂空描边时间。
static NSString *LSBGCNDay(NSInteger d) {
    if (d < 1 || d > 30) return @"";
    static NSArray *dg = nil;
    if (!dg) dg = @[@"零",@"一",@"二",@"三",@"四",@"五",@"六",@"七",@"八",@"九"];
    if (d == 10) return @"初十";
    if (d == 20) return @"二十";
    if (d == 30) return @"三十";
    if (d < 10) return [@"初" stringByAppendingString:dg[(NSUInteger)d]];
    if (d < 20) return [@"十" stringByAppendingString:dg[(NSUInteger)(d % 10)]];
    return [@"廿" stringByAppendingString:dg[(NSUInteger)(d % 10)]];
}

@interface LSBGClockView : UIView
@property (nonatomic, strong) UILabel *dateLabel;
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong) NSTimer *tickTimer;
@end

@implementation LSBGClockView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _dateLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _dateLabel.textAlignment = NSTextAlignmentCenter;
        _dateLabel.textColor = [UIColor whiteColor];
        _dateLabel.numberOfLines = 1;
        _timeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _timeLabel.textAlignment = NSTextAlignmentCenter;
        _timeLabel.numberOfLines = 1;
        [self addSubview:_dateLabel];
        [self addSubview:_timeLabel];
        [self refresh];
        _tickTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self
                                                    selector:@selector(refresh) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_tickTimer forMode:NSRunLoopCommonModes];
    }
    return self;
}
- (void)dealloc {
    [_tickTimer invalidate];
    _tickTimer = nil;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    if (W <= 0 || H <= 0) return;
    CGFloat dateSize = MAX(13.0, H * 0.019);
    CGFloat dateY = H * 0.085;
    CGFloat timeY = H * 0.112;
    _dateLabel.frame = CGRectMake(0, dateY, W, dateSize * 1.6);
    _dateLabel.font = [UIFont systemFontOfSize:dateSize weight:UIFontWeightSemibold];
    _timeLabel.frame = CGRectMake(0, timeY, W, H * 0.135);
    [self refresh];
}
- (void)refresh {
    NSDate *now = [NSDate date];
    NSLocale *zh = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
    NSDateFormatter *tf = [[NSDateFormatter alloc] init];
    tf.locale = zh;
    tf.dateFormat = @"HH:mm";
    NSString *timeStr = [tf stringFromDate:now] ?: @"00:00";

    NSDateFormatter *gf = [[NSDateFormatter alloc] init];
    gf.locale = zh;
    gf.dateFormat = @"M月d日EEE";
    NSString *solar = [gf stringFromDate:now] ?: @"";

    NSString *lunar = @"";
    @try {
        NSCalendar *chCal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierChinese];
        NSDateComponents *c = [chCal components:NSCalendarUnitDay fromDate:now];
        NSDateFormatter *cf = [[NSDateFormatter alloc] init];
        cf.calendar = chCal;
        cf.locale = zh;
        cf.dateFormat = @"GGGG年MMMM";
        lunar = [NSString stringWithFormat:@"%@%@", [cf stringFromDate:now] ?: @"", LSBGCNDay(c.day)];
    } @catch (NSException *e) { lunar = @""; }
    _dateLabel.text = lunar.length ? [NSString stringWithFormat:@"%@ · %@", solar, lunar] : solar;

    CGFloat H = self.bounds.size.height;
    CGFloat size = MAX(60.0, H * 0.115);
    UIFont *f = [UIFont systemFontOfSize:size weight:UIFontWeightBold];
    // 镂空描边：白色描边 + 透明填充，数字内部透出素材（system 锁屏同款）
    NSDictionary *attrs = @{NSFontAttributeName: f,
                            NSStrokeColorAttributeName: [UIColor whiteColor],
                            NSStrokeWidthAttributeName: @(5.0),
                            NSForegroundColorAttributeName: [UIColor clearColor],
                            NSKernAttributeName: @(1.0)};
    _timeLabel.attributedText = [[NSAttributedString alloc] initWithString:timeStr attributes:attrs];
}
@end



#pragma mark - 运行时安全挂钩（2.0.2 重写：影子钩，未自声明方法的类也能装）
// 旧版 1.0.8（Logos/MSHookMessageEx）实证可钩：PLPlatterView /
// NCNotificationListCell / PLPlatterActionButtonsView 的 layoutSubviews
// ——其中 NCNotificationListCell 并不自己声明 layoutSubviews，是靠
// MSHookMessageEx 挂到继承方法上的。运行时等价做法（影子钩）：
//   ① orig 先取（类自己没有就取父类的 IMP）
//   ② class_addMethod 把我们的 IMP 加进「类自己」——之后调用进我们的 IMP，
//      我们手动转调 orig；类自己已声明过就换实现。
// 这样既不会像 Logos 那样对不存在的类传 NULL，也不会漏钩继承方法。

typedef struct { Class cls; SEL sel; IMP orig; } LSBGHookEntry;
static LSBGHookEntry gHooks[24];
static int gHookCount = 0;

// 卡片/内容类（iOS 16 实测 + 旧版兜底）
static Class gCellClasses[6];
static int   gCellClassCount = 0;
static Class gPlatterClass       = NULL;   // PLPlatterView（旧版核心：卡片内容在这）
static Class gPlatterBtnViewClass = NULL;  // PLPlatterActionButtonsView
// 动作按钮类（选项/清除）
static Class gOptBtnClass  = NULL;   // NCNotificationListCellActionButton
static Class gClrBtnClass  = NULL;   // NCNotificationListClearButton
// 锁屏宿主
static Class gCSVCClass    = NULL;   // CSCoverSheetViewController（出现/消失钩子）
static Class gPosterClass  = NULL;   // PBUIPosterFloatingView（iOS 18 锁屏海报壁纸层，2.1.1 即时挂载）

// 2.1.4：时间 layer 提顶（定义在后文，hook 区先声明）
static NSInteger LSBGRaiseTimeLayer(UIView *poster);
// 2.1.6：时间 scene view 提到素材之上（普通 UIView bringSubviewToFront）
static NSInteger LSBGRaiseTimeSceneView(UIView *poster);
// 2.1.6：顶部时间避让 mask（素材顶部挖空，透出时间/日期）
static void LSBGApplyTimeAvoidMask(UIView *v);
// 2.5.0：iOS16 封面挂载（hook 区 layoutSubviews 需提前引用）
static BOOL LSBGMountInCover(BOOL verbose);

static void LSBGRegisterCellClass(Class c) {
    if (!c || gCellClassCount >= 6) return;
    for (int i = 0; i < gCellClassCount; i++) if (gCellClasses[i] == c) return;
    gCellClasses[gCellClassCount++] = c;
}

static LSBGHookEntry *LSBGHookFind(Class cls, SEL sel) {
    for (int i = 0; i < gHookCount; i++)
        if (gHooks[i].cls == cls && gHooks[i].sel == sel) return &gHooks[i];
    return NULL;
}

// 动作按钮类是否真的挂钩成功（供诊断与窗口兜底判断）
static BOOL gBtnHooked = NO;

// 影子钩：任何存在该方法的类都能装（含从父类继承来的），等价 MSHookMessageEx
static void LSBGArmMethod(Class cls, SEL sel, IMP newImp, const char *types) {
    if (!cls || !newImp) return;
    if (LSBGHookFind(cls, sel)) return;
    if (gHookCount >= 24) return;
    Method m = class_getInstanceMethod(cls, sel);      // 含继承来的
    if (!m) return;
    IMP orig = method_getImplementation(m);             // 必须 addMethod 之前取
    if (!class_addMethod(cls, sel, newImp, types)) {
        method_setImplementation(m, newImp);            // 类自己已声明 → 换实现
    }
    gHooks[gHookCount].cls  = cls;
    gHooks[gHookCount].sel  = sel;
    gHooks[gHookCount].orig = orig;
    gHookCount++;
    if (sel == @selector(layoutSubviews) && (cls == gOptBtnClass || cls == gClrBtnClass)) gBtnHooked = YES;
    LSBGDiagLine([NSString stringWithFormat:@"已挂钩 %@ %@", NSStringFromClass(cls), NSStringFromSelector(sel)]);
}

static IMP LSBGOrigFor(Class c, SEL sel) {
    for (Class k = c; k; k = class_getSuperclass(k)) {
        LSBGHookEntry *h = LSBGHookFind(k, sel);
        if (h) return h->orig;
    }
    return NULL;
}

static void LSBGApplyCard(UIView *target);
static void LSBGApplyActionButton(UIView *btn, BOOL isClear);
static void LSBGApplyCellActions(UIView *root);
static void LSBGApplyLock(BOOL locked);
// 2.1.1：锁屏背景视图状态前移定义（原在模块④，因海报层即时挂载 hook 需提前引用）
static UIView *gLockView          = nil;
static BOOL   gLockPosterMounted  = NO;
static BOOL   gLockWallMounted    = NO;   // 2.3.0：素材是否挂在系统壁纸窗口
static BOOL   gLockCoverMounted   = NO;   // 2.5.0：素材是否挂在 iOS16 锁屏封面 CSCoverSheetView
static Class  gCoverClass         = NULL; // CSCoverSheetView（iOS16 锁屏封面主视图，时间/通知都在这）
static BOOL   gScreenBlanked      = NO;   // 2.5.2：屏幕真熄灭→停播（背光查询判定；默认 NO，绝不误停素材）
static BOOL   gLockActive         = NO;   // 2.5.4：封面生命周期驱动的「锁屏进行中」边沿信号（上锁最早/解锁最早）
static BOOL LSBGScreenIsOn(void);          // 前置声明：心跳在定义之前调用
static void LSBGScreenDidBlank(BOOL blanked);

// 2.5.4：综合锁屏态。iOS16 上 isUILocked 解锁时早翻转、上锁时晚翻转（晚一整个下滑动画）。
// 单靠它：上锁显示慢、解锁声音残留，二选一。改用封面 viewWillAppear/Disappear 驱动的
// gLockActive 补上「上锁的最早信号」：下拉一开始 viewWillAppear 就把 gLockActive 置 YES，
// 素材立刻挂载+播放；上滑一开始 viewWillDisappear 置 NO 立即停播摘除。
// 两者取或：既拿到上锁早信号，又保留 isUILocked 兜底（防止生命周期钩子偶发漏触发）。
static BOOL LSBGLockState(BOOL uiLocked) {
    return gLockActive || uiLocked;
}

// layoutSubviews 分派（旧版 1.0.8 实证的五个类）
static void lsbg_layoutSubviews(id self, SEL _cmd) {
    IMP orig = LSBGOrigFor(object_getClass(self), _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    @try {
        if (gPlatterClass && [(id)self isKindOfClass:gPlatterClass]) { LSBGApplyCard((UIView *)self); return; }
        if (gPlatterBtnViewClass && [(id)self isKindOfClass:gPlatterBtnViewClass]) { LSBGApplyCellActions((UIView *)self); return; }
        for (int i = 0; i < gCellClassCount; i++)
            if (gCellClasses[i] && [(id)self isKindOfClass:gCellClasses[i]]) { LSBGApplyCellActions((UIView *)self); return; }
        if (gOptBtnClass && [(id)self isKindOfClass:gOptBtnClass]) { LSBGApplyActionButton((UIView *)self, NO); return; }
        if (gClrBtnClass && [(id)self isKindOfClass:gClrBtnClass]) { LSBGApplyActionButton((UIView *)self, YES); return; }
        // 2.5.1：封面布局时机——治「下滑锁屏慢半拍」。
        // 2.5.0 只在「已挂载」时重排，首次挂载（时间分支刚进树）要等 0.3s 心跳才挂上。
        // 现在封面首次布局、时间分支一就绪就立即挂载；LSBGApplyLock 幂等，重复布局安全。
        Class csCls = gCoverClass ?: objc_getClass("CSCoverSheetView");
        if (csCls && [(id)self isKindOfClass:csCls]) {
            if (!gLock.enabled) return;
            // 2.5.4：用综合锁屏态（gLockActive 边沿 || isUILocked）。
            // 上锁时 gLockActive 由 viewWillAppear 最早置 YES → 首次布局立即挂载，治「显示慢」；
            // 解锁时 gLockActive 由 viewWillDisappear 最早置 NO 且 isUILocked 也早 NO → 不挂不播，治声音残留。
            if (!LSBGLockState(LSBGIsLocked())) {
                if (gLockCoverMounted && gLockView.superview) {
                    if ([gLockView isKindOfClass:[LSBGVideoView class]])
                        [(LSBGVideoView *)gLockView setActive:NO];
                    [gLockView removeFromSuperview];
                    gLockCoverMounted = NO;
                }
                return;
            }
            UIView *cover = (UIView *)self;
            if (!cover.window || cover.window.hidden) return;   // 封面不在前台窗口就不挂
            if (gLockCoverMounted && gLockView.superview == cover) {
                LSBGMountInCover(NO);   // 已挂：重排 frame + 强制时间分支在素材之上
            } else if (!gScreenBlanked) {
                LSBGApplyLock(YES);     // 未挂：首次布局即挂，不等心跳
            }
            return;
        }
    } @catch (NSException *e) {}
}

// 封面出现 → 立即挂锁屏背景（不等 0.3s 轮询）
static void lsbg_viewWillAppear(id self, SEL _cmd, BOOL animated) {
    IMP orig = LSBGOrigFor(object_getClass(self), _cmd);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, animated);
    @try {
        if (gCSVCClass && [(id)self isKindOfClass:gCSVCClass]) {
            // 2.5.4：上锁最早信号——下拉一开始封面就 appear，立刻置 active 并挂载播放，
            // 不等 isUILocked 翻转（那要等下滑动画快结束，就是「显示慢半拍」的根因）。
            gLockActive = YES;
            LSBGApplyLock(YES);
        }
    } @catch (NSException *e) {}
}

// 封面消失（解锁/进 App）→ 立即摘除锁屏背景。2.0.2 修「收回慢」的关键：
// 旧版只有 viewWillAppear/viewDidLayoutSubviews 钩子 + 通知驱动的 0.4/1.2/3s
// 延迟 rescan，离开锁屏后素材要慢半拍才收回；这里即时摘。
static void lsbg_viewWillDisappear(id self, SEL _cmd, BOOL animated) {
    IMP orig = LSBGOrigFor(object_getClass(self), _cmd);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, animated);
    @try {
        if (gCSVCClass && [(id)self isKindOfClass:gCSVCClass]) {
            // 2.5.4：解锁最早信号——上滑一开始封面就 disappear，立刻停播摘除。
            gLockActive = NO;
            LSBGApplyLock(NO);
        }
    } @catch (NSException *e) {}
}

// 2.1.1：iOS 18 海报层一出现就即时挂素材——解决「滑动锁屏素材慢一步」。
// PBUIPosterFloatingView 是懒创建的，viewWillAppear 时可能还没有它；
// 钩它的 layoutSubviews，海报层首次布局、尺寸变化、缩放上滑都立刻重挂/重排。
static void lsbg_posterLayout(id self, SEL _cmd) {
    IMP orig = LSBGOrigFor(object_getClass(self), _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    @try {
        if (!gLock.enabled) return;
        // 2.5.3【根治声音残留】：2.5.0 后正解是挂 CSCoverSheetView，iOS16 上海报层不再是
        // 锁屏背景宿主。但 PBUIPosterFloatingView 在 iOS16 仍存在且布局时此钩子仍触发，
        // 旧版用 cover 可见就 LSBGApplyLock(YES)，会在解锁动画中误触发重播 → 声音残留。
        // 正解宿主已是封面：这里只做 iOS18 兜底（无 CSCoverSheetView 时）且不主动播放。
        if (objc_getClass("CSCoverSheetView")) return;   // iOS16：全交给封面钩子+心跳，海报层不碰
        // 只在真正锁屏态挂（用封面是否可见判断，避免解锁后乱挂）
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        UIWindow *cover = nil;
        for (UIWindow *w in ([app respondsToSelector:@selector(windows)] ? [app windows] : nil)) {
            if ([NSStringFromClass(w.class) containsString:@"CoverSheet"]) { cover = w; break; }
        }
        BOOL coverVisible = cover && !cover.hidden && cover.alpha > 0.01 && LSBGIsLocked();
        if (coverVisible) {
            // 2.1.3：系统在布局中可能把素材抬回时间 layer 之上；先即时压底再挂载
            if (gLockPosterMounted && gLockView.superview == (UIView *)self) {
                gLockView.layer.zPosition = -1000;
                [(UIView *)self sendSubviewToBack:gLockView];
                LSBGRaiseTimeSceneView((UIView *)self);  // 2.1.6：布局后重提时间 view 到素材之上
                LSBGRaiseTimeLayer((UIView *)self);      // 2.1.4：同时提时间 layer（双保险）
            }
            LSBGApplyLock(YES);
        }
        else if (gLockPosterMounted && gLockView.superview == (UIView *)self) {
            // 2.2.0：解锁/返回其他页面时先暂停播放器再摘除——根治「残留声音」。
            // 之前只 removeFromSuperview，AVPlayer 仍在播 → 离开锁屏后声音残留。
            if ([gLockView isKindOfClass:[LSBGVideoView class]])
                [(LSBGVideoView *)gLockView setActive:NO];
            [gLockView removeFromSuperview];
            gLockPosterMounted = NO;
        }
    } @catch (NSException *e) {}
}

static void LSBGArmAll(void) {
    // 卡片类（存在才挂钩；iOS 16 实测 NCNotificationListCell，其余为旧版兜底）
    if (!gCellClassCount) {
        LSBGRegisterCellClass(objc_getClass("NCNotificationListCell"));
        LSBGRegisterCellClass(objc_getClass("SBUIBulletinCell"));
        LSBGRegisterCellClass(objc_getClass("SBUICompactBaseView"));
        LSBGRegisterCellClass(objc_getClass("SBUIFullBaseView"));
        LSBGRegisterCellClass(objc_getClass("SBUIBannerBaseView"));
    }
    if (!gPlatterClass)        gPlatterClass        = objc_getClass("PLPlatterView");
    if (!gPlatterBtnViewClass) gPlatterBtnViewClass = objc_getClass("PLPlatterActionButtonsView");
    if (!gOptBtnClass) gOptBtnClass = objc_getClass("NCNotificationListCellActionButton");
    if (!gClrBtnClass) gClrBtnClass = objc_getClass("NCNotificationListClearButton");
    if (!gCSVCClass)   gCSVCClass   = objc_getClass("CSCoverSheetViewController");
    if (!gPosterClass) gPosterClass = objc_getClass("PBUIPosterFloatingView");
    if (!gCoverClass)  gCoverClass  = objc_getClass("CSCoverSheetView");

    // 2.5.0 iOS16：钩封面布局，素材即时重排到时间分支之下（下拉/切页/动画根因）
    if (gCoverClass)
        LSBGArmMethod(gCoverClass, @selector(layoutSubviews), (IMP)lsbg_layoutSubviews, "v@:");
    // 2.1.1：海报层即时挂载（iOS18 兜底）
    if (gPosterClass)
        LSBGArmMethod(gPosterClass, @selector(layoutSubviews), (IMP)lsbg_posterLayout, "v@:");

    // 旧版实证的五个 layoutSubviews 钩子
    for (int i = 0; i < gCellClassCount; i++)
        LSBGArmMethod(gCellClasses[i], @selector(layoutSubviews), (IMP)lsbg_layoutSubviews, "v@:");
    if (gPlatterClass)        LSBGArmMethod(gPlatterClass, @selector(layoutSubviews), (IMP)lsbg_layoutSubviews, "v@:");
    if (gPlatterBtnViewClass) LSBGArmMethod(gPlatterBtnViewClass, @selector(layoutSubviews), (IMP)lsbg_layoutSubviews, "v@:");
    if (gOptBtnClass)         LSBGArmMethod(gOptBtnClass, @selector(layoutSubviews), (IMP)lsbg_layoutSubviews, "v@:");
    if (gClrBtnClass)         LSBGArmMethod(gClrBtnClass, @selector(layoutSubviews), (IMP)lsbg_layoutSubviews, "v@:");
    // 2.0.6：不再钩 CSCoverSheetView/layoutSubviews（锁屏背景独立窗口，无需封面对齐）
    // 2.0.2：封面出现/消失（离开锁屏即时收回）
    if (gCSVCClass) {
        LSBGArmMethod(gCSVCClass, @selector(viewWillAppear:),    (IMP)lsbg_viewWillAppear,    "v@:B");
        LSBGArmMethod(gCSVCClass, @selector(viewWillDisappear:), (IMP)lsbg_viewWillDisappear, "v@:B");
    }
}

#pragma mark - 模块①②③：通知三件套（2.0.2 按旧版 1.0.8 实证设计重写）
// 旧版实证要点：
//  - 卡片目标 = DFS 找 NCNotificationShortLookView / NCNotificationSeamlessContentView /
//    NCNotificationLongLookView（找不到才退回 PLPlatterView/cell 本身兜底）
//  - 背景插在「系统材质视图」正上方——iOS 16 是 MTMaterialView，类名含
//    Material/VisualEffect/Blur（2.0.x 只认 UIVisualEffectView 正是三件套
//    不显示的根因之一）；兜底路径才 atIndex:0
//  - 动态遮罩：系统材质 hidden+alpha0，目标 layer 圆角取系统材质最大值
//    + continuous 曲线 + masksToBounds——圆角不跳变、不露馅
//  - 选项/清除按钮：标题含「选项/option」走 opt，「清除/删除/clear/delete」
//    走 clr；圆角 13；无标题的列表清除按钮按 clr

static const void *kCardBGKey = (const void *)"lsbg.card.bg";
static const void *kBtnBGKey  = (const void *)"lsbg.btn.bg";

static NSHashTable *gCells = nil;   // 弱引用活着的卡片，配置变化时统一刷新
static NSHashTable<LSBGVideoView *> *gNotificationVideos = nil;
static const void *kVideoSceneKey = (const void *)"lsbg.video.scene";

// 只看视图几何与显隐，不读取通知文本/辅助功能标签；祖先链有上限。
static BOOL LSBGViewIsVisible(UIView *view) {
    UIWindow *window = view.window;
    if (!window || CGRectIsEmpty(view.bounds)) return NO;
    UIView *ancestor = view;
    for (NSUInteger depth = 0; ancestor && depth < 32; depth++, ancestor = ancestor.superview) {
        if (ancestor.hidden || ancestor.alpha <= 0.01 || ancestor.layer.hidden || ancestor.layer.opacity <= 0.01) return NO;
        if (ancestor.clipsToBounds) {
            CGRect rect = [view convertRect:view.bounds toView:ancestor];
            if (CGRectIsEmpty(CGRectIntersection(rect, ancestor.bounds))) return NO;
        }
        if (ancestor == window) {
            CGRect rect = [view convertRect:view.bounds toView:window];
            return !CGRectIsEmpty(CGRectIntersection(rect, window.bounds));
        }
    }
    return NO;
}

static LSBGLocation *LSBGNotificationLocation(LSBGVideoView *view) {
    NSString *scene = objc_getAssociatedObject(view, kVideoSceneKey);
    if ([scene isEqualToString:@"msg"]) return &gMsg;
    if ([scene isEqualToString:@"opt"]) return &gOpt;
    if ([scene isEqualToString:@"clr"]) return &gClr;
    return NULL;
}

static void LSBGWalkSubviews(UIView *v, void (^block)(UIView *));

// iOS 16 的系统材质是 MTMaterialView（不是 UIVisualEffectView）——按类名子串匹配
static BOOL LSBGIsSystemMaterial(UIView *v) {
    if (!v) return NO;
    NSString *n = NSStringFromClass(v.class);
    return [n containsString:@"Material"] || [n containsString:@"VisualEffect"] || [n containsString:@"Blur"];
}

// DFS 找通知内容视图（限深 30，防异常层级爆栈）
static UIView *LSBGFindContentView(UIView *root, NSInteger depth) {
    if (!root || depth > 30) return nil;
    NSString *n = NSStringFromClass(root.class);
    if ([n isEqualToString:@"NCNotificationShortLookView"] ||
        [n isEqualToString:@"NCNotificationSeamlessContentView"] ||
        [n isEqualToString:@"NCNotificationLongLookView"]) return root;
    for (UIView *s in root.subviews) {
        UIView *r = LSBGFindContentView(s, depth + 1);
        if (r) return r;
    }
    return nil;
}

static const void *kBGPathKey = (const void *)"lsbg.bg.path";   // 记实例当前素材路径

// 统一背景应用（三件套共用；2.0.9 复刻三件套 deb 模式并修两处实证 bug）
//  修复 A「看不到字」：插入位置默认 atIndex:0 垫最底，找到系统材质才插其上方。
//    2.0.2 重写时默认值误写为最上层（subviews.count），iOS 16 的内容视图里
//    没有 MTMaterialView 子视图时背景直接盖住标题正文
//  修复 B「素材卡住」：实例只认「素材路径」不认宿主——路径没变就跨 target
//    重挂而不销毁重建（AVPlayer 不冷启动）；已在宿主上则只刷 frame，
//    绝不摘插（insertSubview: 对已挂载视图 = 摘下重插 = 渲染链路重建）
static void LSBGApplyBg(UIView *target, NSString *path, LSBGLocation *loc,
                        const void *key, CGFloat radius, BOOL isCell, CGFloat dim) {
    if (!target) return;
    UIView *mv = objc_getAssociatedObject(target, key);
    NSString *oldPath = mv ? [objc_getAssociatedObject(mv, kBGPathKey) copy] : nil;

    // ① 已有背景 → 动态遮罩对齐（系统材质隐藏 + 圆角同步）
    if (mv) {
        CGFloat maxR = 0;
        for (UIView *s in target.subviews) {
            if (!LSBGIsSystemMaterial(s)) continue;
            CGFloat r = s.layer.cornerRadius;
            if (r > 0.5) maxR = MAX(maxR, r);
            s.hidden = YES; s.alpha = 0; s.userInteractionEnabled = NO;
        }
        target.layer.cornerRadius = maxR;
        target.layer.cornerCurve = kCACornerCurveContinuous;
        target.layer.masksToBounds = YES;
    }

    // ② 无素材 → 清理 + 还原系统材质（修灰点：隐藏过的材质必须还回去，
    //    否则 cell 折叠/复用时露出系统灰底，就是旧版「折叠上方小灰点」）
    if (!path) {
        if (mv) {
            if ([mv isKindOfClass:[LSBGVideoView class]]) {
                [(LSBGVideoView *)mv updateSound:NO volume:loc ? loc->volume : 0.5f];
                [(LSBGVideoView *)mv setActive:NO];
            }
            [mv removeFromSuperview];
            objc_setAssociatedObject(target, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        for (UIView *s in target.subviews) {
            if (!LSBGIsSystemMaterial(s)) continue;
            s.hidden = NO; s.alpha = 1; s.userInteractionEnabled = YES;
        }
        return;
    }

    // ③ 素材变了 → 销毁重建（唯一允许新建的路径；路径没变绝不销毁）
    if (mv && ![oldPath isEqualToString:path]) {
        if ([mv isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)mv setActive:NO];
        [mv removeFromSuperview];
        objc_setAssociatedObject(target, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        mv = nil;
    }
    if (!mv) {
        mv = LSBGMakeBackground(path, NO, loc ? loc->volume : 0.5f, dim);
        if (!mv) return;
        if ([mv isKindOfClass:[LSBGVideoView class]]) {
            if (!gNotificationVideos) gNotificationVideos = [NSHashTable weakObjectsHashTable];
            [gNotificationVideos addObject:(LSBGVideoView *)mv];
            NSString *scene = (loc == &gMsg) ? @"msg" : ((loc == &gOpt) ? @"opt" : @"clr");
            objc_setAssociatedObject(mv, kVideoSceneKey, scene, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        objc_setAssociatedObject(target, key, mv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(mv, kBGPathKey, [path copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        LSBGDiagLine([NSString stringWithFormat:@"三件套背景新建 %@ → %@（圆角 %.0f%s）",
                      NSStringFromClass(target.class), path.lastPathComponent, radius,
                      isCell ? "，兜底" : ""]);
    }

    // ④ 插入：默认垫最底；找到系统材质 → 紧贴其上方（修复 A）
    if (mv.superview != target) {
        if (mv.superview) [mv removeFromSuperview];   // 跨宿主重挂：player 照播，不冷启动
        NSInteger idx = 0;
        if (!isCell) {
            NSInteger n = (NSInteger)target.subviews.count;
            for (NSInteger i = n - 1; i >= 0; i--) {
                if (LSBGIsSystemMaterial(target.subviews[i])) { idx = i + 1; break; }
            }
        }
        [target insertSubview:mv atIndex:MIN(idx, (NSInteger)target.subviews.count)];
    } else if (!CGRectEqualToRect(mv.frame, target.bounds)) {
        mv.frame = target.bounds;   // 已在宿主上：只刷 frame，绝不摘插（修复 B）
    }

    // ⑤ 刷新显隐/圆角/播放态
    mv.hidden = NO;
    mv.alpha = 1.0;
    mv.layer.cornerRadius = radius;
    mv.layer.cornerCurve = kCACornerCurveContinuous;
    mv.layer.masksToBounds = YES;
    if ([mv isKindOfClass:[LSBGVideoView class]]) {
        BOOL visible = loc && loc->enabled && !gScreenBlanked && LSBGViewIsVisible(mv);
        [(LSBGVideoView *)mv updateSound:NO volume:loc ? loc->volume : 0.5f];
        [(LSBGVideoView *)mv setActive:visible];
    }
}

// 模块①：消息卡片背景（PLPlatterView layoutSubviews 驱动）
static void LSBGApplyCard(UIView *target) {
    if (!target) return;
    if (!gCells) gCells = [NSHashTable weakObjectsHashTable];
    [gCells addObject:target];

    LSBGLoadConfig(NO);
    UIView *content = LSBGFindContentView(target, 0);
    UIView *host = content ?: target;
    BOOL isCell = (content == nil);
    NSString *path = gMsg.enabled ? LSBGLocationPath(&gMsg) : nil;
    LSBGApplyBg(host, path, &gMsg, kCardBGKey, 20.0, isCell, 0.35f);
}

// BFS 全树（旧版 LSMVApplyCellActions 实证）：按钮 → 按钮背景，卡片 → 卡片背景
static void LSBGApplyCellActions(UIView *root) {
    if (!root) return;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:root];
    NSInteger guard = 0;
    while (stack.count && guard++ < 4000) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        NSString *cn = NSStringFromClass(v.class);
        if ([cn isEqualToString:@"PLPlatterActionButton"]) {
            LSBGApplyActionButton(v, NO);
        } else if ([cn isEqualToString:@"PLPlatterView"]) {
            LSBGApplyCard(v);
        }
        [stack addObjectsFromArray:v.subviews];
    }
}

// 按钮标题：UILabel text / titleLabel.text / UIButton currentTitle / 子树兜底找 UILabel
static NSString *LSBGButtonTitle(UIView *btn) {
    @try {
        if ([btn isKindOfClass:[UIButton class]]) {
            NSString *t = [(UIButton *)btn currentTitle];
            if (t.length) return t;
        }
        id tl = [btn valueForKey:@"titleLabel"];
        if ([tl respondsToSelector:@selector(text)]) {
            NSString *t = [tl text];
            if (t.length) return t;
        }
        id lb = [btn valueForKey:@"text"];
        if ([lb isKindOfClass:[NSString class]] && [(NSString *)lb length]) return lb;
    } @catch (NSException *e) {}
    __block NSString *found = nil;
    LSBGWalkSubviews(btn, ^(UIView *v) {
        if (!found && [v isKindOfClass:[UILabel class]]) {
            NSString *t = [(UILabel *)v text];
            if (t.length) found = t;
        }
    });
    return found;
}

static void LSBGApplyActionButton(UIView *btn, BOOL isClear) {
    if (!btn) return;
    LSBGLoadConfig(NO);
    // 标题匹配（旧版实证：选项/option → opt；清除/删除/clear/delete → clr；其它不碰）
    NSString *t = LSBGButtonTitle(btn);
    NSString *l = t.lowercaseString;
    BOOL isOpt = t.length && ([t containsString:@"选项"] || [l containsString:@"option"] || [l containsString:@"查看"]);
    BOOL isClr = t.length && ([t containsString:@"清除"] || [t containsString:@"删除"] ||
                              [l containsString:@"clear"] || [l containsString:@"delete"]);
    if (gClrBtnClass && [(id)btn isKindOfClass:gClrBtnClass]) isClr = YES;   // 无标题的列表清除按钮
    if (!isOpt && !isClr) {
        // 既不是选项也不是清除 → 不动（此前误装过的背景清掉）
        UIView *mv = objc_getAssociatedObject(btn, kBtnBGKey);
        if (mv) {
            [mv removeFromSuperview];
            objc_setAssociatedObject(btn, kBtnBGKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }
    LSBGLocation *loc = isOpt ? &gOpt : &gClr;
    NSString *path = loc->enabled ? LSBGLocationPath(loc) : nil;
    LSBGApplyBg(btn, path, loc, kBtnBGKey, 13.0, NO, 0.25f);
}

// 配置变化/锁屏状态变化时，把屏幕上所有卡片和按钮刷一遍
static void LSBGWalkSubviews(UIView *v, void (^block)(UIView *)) {
    if (!v) return;
    block(v);
    for (UIView *s in v.subviews) LSBGWalkSubviews(s, block);
}

static NSTimeInterval gLastCardWalk = 0;
static NSString *gLastCardStage = nil;

static void LSBGRefreshCards(void) {
    @try {
        // Cells are weakly tracked as their layout hooks run. Refresh only live
        // notification hosts and their own action subtree instead of walking every
        // SpringBoard window synchronously on the asset-selection path.
        NSArray<UIView *> *tracked = gCells.allObjects;
        NSInteger cards = 0;
        for (UIView *cell in tracked) {
            if (!cell.window || cell.hidden || cell.alpha <= 0.01) continue;
            LSBGApplyCellActions(cell);
            cards++;
        }
        NSString *stage = [NSString stringWithFormat:@"tracked=%ld", (long)cards];
        if (![stage isEqualToString:gLastCardStage]) {
            gLastCardStage = [stage copy];
            LSBGHB(@{@"cardStage": stage});
        }
    } @catch (NSException *e) {}
}

#pragma mark - 模块④：锁屏整体背景（2.0.6 重写：自建独立窗口，DesktopWallpaper 同款架构）
// ===== 2.1.0 iOS 18 锁屏显示修复 =====
// iOS 18 锁屏封面 SBCoverSheetWindow(L1050) 内的 PBUIPosterFloatingView 是不透明海报层，
// 会把 -0.5 的独立窗口整个盖住（有声音、无画面）。修复：锁屏时优先把视频/图片
// 贴进这一层（就是设置面板说明里写的「贴在系统壁纸层上，缩放/上滑都带着走」），
// 找不到该层再回退到原来的独立窗口，老系统行为完全不变。
// （gLockView / gLockPosterMounted 已前移到 hook 区之前定义）

static UIView *LSBGFindSubViewOfClass(UIView *root, Class cls) {
    if (!root || !cls) return nil;
    if ([root isKindOfClass:cls]) return root;
    NSArray *subs = root.subviews;
    for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--) {
        UIView *v = LSBGFindSubViewOfClass(subs[i], cls);
        if (v) return v;
    }
    return nil;
}

// 2.1.2：海报层内部结构诊断——dump 子树，确认时间视图到底是 subview 还是画在 layer 上
static void LSBGPosterTreeWalk(UIView *v, NSInteger depth, NSMutableString *out) {
    if (!v || depth > 5 || out.length > 4000) return;
    CGRect f = v.frame;
    NSUInteger nsl = v.layer.sublayers.count;
    [out appendFormat:@"%@%@ f=%.0f,%.0f,%.0f,%.0f a=%.2f h=%d z=%.0f sl=%lu\n",
      [@"" stringByPaddingToLength:(NSUInteger)(depth * 2) withString:@" " startingAtIndex:0],
      NSStringFromClass(v.class) ?: @"?",
      f.origin.x, f.origin.y, f.size.width, f.size.height,
      v.alpha, v.hidden, v.layer.zPosition, (unsigned long)nsl];
    NSArray *subs = v.subviews;
    for (UIView *sub in subs) LSBGPosterTreeWalk(sub, depth + 1, out);
}

static NSString *LSBGPosterTreeDump(UIView *poster) {
    NSMutableString *s = [NSMutableString string];
    if (!poster) return @"nil";
    LSBGPosterTreeWalk(poster, 0, s);
    return s;
}

// 2.1.3：CALayer 级诊断——iOS18 时间/日期是 hosted CALayer 渲染的，UIView 树看不到。
// 直接 dump layer.sublayers（含 zPosition/opacity），一次看清时间 layer 到底在哪、z 多少。
static void LSBGLayerTreeWalk(CALayer *l, NSInteger depth, NSMutableString *out) {
    if (!l || depth > 4 || out.length > 3000) return;
    [out appendFormat:@"%@%@ f=%.0f,%.0f,%.0f,%.0f z=%.0f o=%.2f h=%d\n",
      [@"" stringByPaddingToLength:(NSUInteger)(depth * 2) withString:@" " startingAtIndex:0],
      NSStringFromClass(l.class) ?: @"?",
      l.frame.origin.x, l.frame.origin.y, l.frame.size.width, l.frame.size.height,
      l.zPosition, l.opacity, l.hidden];
    for (CALayer *sub in l.sublayers) LSBGLayerTreeWalk(sub, depth + 1, out);
}
static NSString *LSBGLayerTreeDump(CALayer *root) {
    NSMutableString *s = [NSMutableString string];
    if (!root) return @"nil";
    LSBGLayerTreeWalk(root, 0, s);
    return s;
}

#pragma mark - iOS 16.5 锁屏视图树诊断（2.4.0-diag）
// 目标：一次性看清 iOS 16.5 上「时间视图到底是哪的类、在哪个窗口、什么 frame」，
// 素材 gLockView 又挂在哪个窗口。诊断页点「导出诊断日志到剪贴板」即可整包发回。

static NSString *LSBGDiagPad(NSInteger depth) {
    return [@"" stringByPaddingToLength:(NSUInteger)(depth * 2) withString:@" " startingAtIndex:0];
}

// 关键类是否存在：区分 iOS 16（SBFLockScreenDateView + UILabel 普通视图）
// 与 iOS 18（PBUIPosterFloatingView + CALayerHost 宿主层）
static NSString *LSBGDiagClasses(void) {
    NSArray *names = @[
        @"SBCoverSheetWindow", @"SBCoverSheetView", @"CSCoverSheetView", @"SBCoverSheetPrimarySlidingView",
        @"SBFLockScreenDateView", @"SBFLockScreenDateViewController", @"SBFLockScreenDateViewInset",
        @"NCNotificationListViewController", @"PBUIPosterFloatingView", @"PBUIPosterView",
        @"_SBWallpaperSecureWindow", @"SBWallpaperWindow", @"ISWallpaperView", @"WallpaperContentView",
        @"CALayerHost", @"_UIScenePresentationView", @"NCNotificationListCell", @"PLPlatterView"
    ];
    NSMutableString *s = [NSMutableString string];
    for (NSString *n in names)
        [s appendFormat:@"%@=%@ ", n, objc_getClass(n.UTF8String) ? @"Y" : @"-"];
    return s;
}

// 递归 dump 视图树，疑似时间/日期的视图打 <<< 标记并抓 UILabel 文本（直接看到"9:41"）
static void LSBGDiagWalk(UIView *v, NSInteger depth, NSMutableString *out, NSInteger *hits) {
    if (!v || depth > 11 || out.length > 24000) return;
    NSString *cn = NSStringFromClass(v.class) ?: @"?";
    NSString *low = cn.lowercaseString;
    BOOL suspect = ([low rangeOfString:@"date"].location != NSNotFound) ||
                   ([low rangeOfString:@"time"].location != NSNotFound) ||
                   ([low rangeOfString:@"clock"].location != NSNotFound) ||
                   [v isKindOfClass:[UILabel class]];
    CGRect f = v.frame;
    [out appendFormat:@"%@%@ f=%.0f,%.0f,%.0f,%.0f a=%.2f h=%d z=%.0f%@\n",
      LSBGDiagPad(depth), cn, f.origin.x, f.origin.y, f.size.width, f.size.height,
      v.alpha, v.hidden, v.layer.zPosition, suspect ? @" <<<" : @""];
    if (suspect) {
        (*hits)++;
        // 仅记录类名与几何信息，绝不导出 UILabel/通知文本。
    }
    for (UIView *sub in v.subviews) LSBGDiagWalk(sub, depth + 1, out, hits);
}

// 所有可见窗口：类名 / level / 显隐 / rootVC + 完整视图树
static NSString *LSBGDiagAllWindows(void) {
    NSMutableString *s = [NSMutableString string];
    NSInteger hits = 0;
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        NSArray *wins = [app respondsToSelector:@selector(windows)] ? [app windows] : nil;
        [s appendFormat:@"windowCount=%lu\n", (unsigned long)wins.count];
        NSInteger wi = 0;
        for (UIWindow *w in wins) {
            NSString *wc = NSStringFromClass(w.class) ?: @"?";
            [s appendFormat:@"\n=== WIN[%ld] %@ L=%.1f hid=%d root=%@ ===\n",
              (long)wi++, wc, w.windowLevel, w.hidden,
              NSStringFromClass(w.rootViewController.class) ?: @"-"];
            if (w.hidden) continue;
            LSBGDiagWalk(w, 0, s, &hits);
            if (s.length > 22000) { [s appendString:@"...(truncated)"]; break; }
        }
    } @catch (NSException *e) {
        [s appendFormat:@"EXC=%@\n", e.reason ?: @"?"];
    }
    [s appendFormat:@"\nSUSPECT_HITS=%ld\n", (long)hits];
    return s;
}

// 专抓 SBCoverSheetWindow（L1050）封面树——时间视图就在这里。
// 深度/长度放大，命中 SBFLockScreenDateView 时把它的子树完整展开。
static void LSBGDiagWalkDeep(UIView *v, NSInteger depth, NSMutableString *out, NSInteger *hits) {
    if (!v || depth > 14 || out.length > 40000) return;
    NSString *cn = NSStringFromClass(v.class) ?: @"?";
    NSString *low = cn.lowercaseString;
    BOOL suspect = ([low rangeOfString:@"date"].location != NSNotFound) ||
                   ([low rangeOfString:@"time"].location != NSNotFound) ||
                   ([low rangeOfString:@"clock"].location != NSNotFound) ||
                   [v isKindOfClass:[UILabel class]];
    CGRect f = v.frame;
    [out appendFormat:@"%@%@ f=%.0f,%.0f,%.0f,%.0f a=%.2f h=%d z=%.0f%@\n",
      LSBGDiagPad(depth), cn, f.origin.x, f.origin.y, f.size.width, f.size.height,
      v.alpha, v.hidden, v.layer.zPosition, suspect ? @" <<<" : @""];
    if (suspect) {
        (*hits)++;
        // 仅记录类名与几何信息，绝不导出 UILabel/通知文本。
    }
    for (UIView *sub in v.subviews) LSBGDiagWalkDeep(sub, depth + 1, out, hits);
}

// 返回封面窗口视图树字符串；找不到/空返回 nil。lockedOnly=YES 时仅当封面可见才抓。
static NSString *LSBGDiagCoverTree(BOOL lockedOnly) {
    @try {
        Class csCls = objc_getClass("SBCoverSheetWindow");
        if (!csCls) return nil;
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        for (UIWindow *w in ([app respondsToSelector:@selector(windows)] ? [app windows] : nil)) {
            if (![w isKindOfClass:csCls]) continue;
            if (lockedOnly && w.hidden) return nil;      // 封面隐藏=未锁屏，别抓误导数据
            NSMutableString *s = [NSMutableString string];
            [s appendFormat:@"SBCoverSheetWindow L=%.1f hid=%d\n", w.windowLevel, w.hidden];
            NSInteger hits = 0;
            LSBGDiagWalkDeep(w, 0, s, &hits);
            [s appendFormat:@"\nHITS=%ld\n", (long)hits];
            return s;
        }
    } @catch (NSException *e) { return [@"EXC:" stringByAppendingString:e.reason ?: @"?"]; }
    return nil;
}

// 精确抓时间视图 SBFLockScreenDateView：从它自己一路到 SBCoverSheetWindow 的父链
// （每层类名/frame/z/在父中的 index）+ 它的子树。父链决定素材该插到哪一层之下。
static NSString *LSBGDiagDateInfo(void) {
    NSMutableString *s = [NSMutableString string];
    @try {
        Class csCls = objc_getClass("SBCoverSheetWindow");
        Class dateCls = objc_getClass("SBFLockScreenDateView");
        if (!csCls || !dateCls) return @"class-missing";
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        for (UIWindow *w in ([app respondsToSelector:@selector(windows)] ? [app windows] : nil)) {
            if (![w isKindOfClass:csCls] || w.hidden) continue;
            UIView *dateV = LSBGFindSubViewOfClass(w, dateCls);
            if (!dateV) { [s appendString:@"dateView-not-found-in-cover"]; break; }
            UIView *cur = dateV;
            NSInteger d = 0;
            while (cur) {
                NSString *cn = NSStringFromClass(cur.class) ?: @"?";
                NSInteger idx = -1;
                if (cur.superview) idx = [cur.superview.subviews indexOfObject:cur];
                CGRect f = cur.frame;
                [s appendFormat:@"%@%@ f=%.0f,%.0f,%.0f,%.0f z=%.0f a=%.2f h=%d idx=%ld\n",
                  LSBGDiagPad(d), cn, f.origin.x, f.origin.y, f.size.width, f.size.height,
                  cur.layer.zPosition, cur.alpha, cur.hidden, (long)idx];
                cur = cur.superview;
                d++;
            }
            [s appendString:@"--- date subtree ---\n"];
            NSInteger hits = 0;
            LSBGDiagWalkDeep(dateV, 0, s, &hits);
            break;
        }
    } @catch (NSException *e) { [s appendFormat:@"EXC=%@\n", e.reason ?: @"?"]; }
    return s.length ? s : @"empty";
}

static void LSBGRunIOS16Diag(void) {
    if (!gDebug) return; // 默认不做旧版全窗口树诊断
    static NSTimeInterval last = 0;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (now - last < 2.0) return;
    last = now;
    // 封面树：锁屏态抓到一次就锁定，之后不再覆盖（解锁后导出仍能看到）
    static BOOL gCoverCaptured = NO;
    static NSString *gHostAtCapture = nil;
    NSMutableDictionary *kv = [NSMutableDictionary dictionary];
    [kv setObject:LSBGDiagClasses() forKey:@"ios16Classes"];
    [kv setObject:LSBGNow() forKey:@"ios16At"];
    [kv setObject:@"ios16-diag" forKey:@"lastStage"];

    if (!gCoverCaptured) {
        NSString *cover = LSBGDiagCoverTree(YES);
        if (cover.length > 40) {   // 真抓到封面树才算
            gCoverCaptured = YES;
            gHostAtCapture = gLockView.superview ? NSStringFromClass(gLockView.superview.class) : @"nil";
            [kv setObject:cover forKey:@"ios16CoverTree"];
            [kv setObject:gHostAtCapture ?: @"nil" forKey:@"ios16CoverHost"];
            [kv setObject:LSBGDiagDateInfo() forKey:@"ios16DateChain"];
            [kv setObject:LSBGNow() forKey:@"ios16CoverAt"];
        }
    }
    // 桌面/全窗口树：每 3s 覆盖一次即可（看窗口层级、壁纸窗口）
    static NSTimeInterval lastWin = 0;
    if (now - lastWin >= 3.0) {
        lastWin = now;
        [kv setObject:LSBGDiagAllWindows() forKey:@"ios16Windows"];
        NSString *host = gLockView.superview ? NSStringFromClass(gLockView.superview.class) : @"nil";
        [kv setObject:host ?: @"nil" forKey:@"ios16Host"];
    }
    LSBGHB(kv);
}

// 2.1.4：递归判断 layer 子树里是否含 CALayerHost（=iOS18 SwiftUI 锁屏时钟的宿主层）
static BOOL LSBGLayerHasHost(CALayer *l, NSInteger depth) {
    if (!l || depth > 6) return NO;
    NSString *cn = NSStringFromClass(l.class) ?: @"";
    if ([cn containsString:@"LayerHost"] || [cn isEqualToString:@"CALayerHost"]) return YES;
    for (CALayer *s in l.sublayers) if (LSBGLayerHasHost(s, depth + 1)) return YES;
    return NO;
}

// 2.1.4：AVPlayerLayer 是硬件视频合成层，zPosition 压不下去；反过来把海报层里的时间
// scene（含 CALayerHost 的分支）根 layer 提到极高 z，压过视频层。只动海报层内部，
// 通知卡片在别的 window，不受影响。返回提升的顶层分支数。
static NSInteger LSBGRaiseTimeLayer(UIView *poster) {
    if (!poster) return 0;
    NSInteger n = 0;
    for (CALayer *l in poster.layer.sublayers) {
        if (l == gLockView.layer) continue;              // 素材层不动
        if (LSBGLayerHasHost(l, 0)) {
            if (l.zPosition < 1000000) { l.zPosition = 1000000; n++; }
        }
    }
    return n;
}

// 2.1.6：iOS18 锁屏时间/日期是 _UIScenePresentationView（普通 UIView，内含 CALayerHost），
// 是海报层的直接子视图。前几版调 zPosition 无效（CALayerHost 走独立合成），
// 正确的是把「含 CALayerHost 的 UIView 分支」用 bringSubviewToFront 提到素材之上——
// 对普通 UIView 的子视图排序操作一定生效。返回提升数量。
static BOOL LSBGViewHasHost(UIView *v, NSInteger depth) {
    if (!v || depth > 5) return NO;
    NSString *cn = NSStringFromClass(v.class) ?: @"";
    if ([cn containsString:@"ScenePresentation"] || [cn isEqualToString:@"_UIScenePresentationView"] ||
        [cn containsString:@"LayerHost"]) return YES;
    for (UIView *s in v.subviews) if (LSBGViewHasHost(s, depth + 1)) return YES;
    return NO;
}
static NSInteger LSBGRaiseTimeSceneView(UIView *poster) {
    if (!poster) return 0;
    NSInteger n = 0;
    for (UIView *v in [poster.subviews copy]) {
        if (v == gLockView) continue;
        if (LSBGViewHasHost(v, 0)) {
            // 提到素材之上；对普通 UIView 这个操作一定改变绘制顺序
            [poster bringSubviewToFront:v];
            // 保险：给它的 layer 也设正 z（普通 CALayer 分支吃这套）
            v.layer.zPosition = 1000000;
            n++;
        }
    }
    return n;
}

// 2.1.6 兜底：顶部时间区域避让。IOS18 大时间/日期固定在屏幕顶部约 260pt 内；
// 用 mask 控制素材顶部透明度，让系统原生时间透出来。
// 2.1.7 启用（挖空）：CALayerHost 走独立合成通道，本地 z/顺序对其无效。
// 2.2.0：改为自绘时钟，素材完整铺满不挖空、不半透明——关闭 mask。
static BOOL gTimeAvoidEnabled = NO;
static void LSBGApplyTimeAvoidMask(UIView *v) {
    if (!v) return;
    if (!gTimeAvoidEnabled) {
        v.layer.mask = nil;
        return;
    }
    CGRect b = v.bounds;
    if (b.size.width <= 0 || b.size.height <= 0) return;
    // 时间区高度（日期+大时间）保持半透明，再向下渐变过渡到完全不透明。
    CGFloat solid = MIN(215.0, b.size.height * 0.23);   // 时间区
    CGFloat fade  = 45.0;                                // 平滑过渡带
    CGFloat total = solid + fade;
    CAGradientLayer *mask = [CAGradientLayer layer];
    mask.frame = b;
    mask.startPoint = CGPointMake(0.5, 0.0);
    mask.endPoint   = CGPointMake(0.5, 1.0);
    // mask alpha 通道决定素材可见度：0.32=素材淡显(时间透出68%) → 1.0=素材完整
    CGFloat l1 = solid / b.size.height;
    CGFloat l2 = total / b.size.height;
    CGFloat topA = 0.32;
    UIColor *t = [[UIColor whiteColor] colorWithAlphaComponent:topA];
    mask.colors = @[(id)t.CGColor,
                    (id)t.CGColor,
                    (id)[UIColor whiteColor].CGColor,
                    (id)[UIColor whiteColor].CGColor];
    mask.locations = @[@0.0, @(l1), @(l2), @1.0];
    v.layer.mask = mask;
}

// 2.1.2：识别海报层里的时间/日期/文字视图——这些必须绘制在素材之上
static BOOL LSBGIsTimeishView(UIView *v) {
    NSString *cn = NSStringFromClass(v.class) ?: @"";
    if ([v isKindOfClass:[UILabel class]]) return YES;
    if ([cn containsString:@"Time"] || [cn containsString:@"Date"] ||
        [cn containsString:@"Clock"] || [cn containsString:@"Label"] ||
        [cn containsString:@"Text"] || [cn containsString:@"Title"]) return YES;
    return NO;
}

// 2.1.2：把海报层内所有时间/日期/文字视图提到最前，确保素材不盖住时间
static NSInteger LSBGLiftTimeViews(UIView *root, UIView *bg, NSInteger depth) {
    if (!root || depth > 5) return 0;
    NSInteger n = 0;
    for (UIView *v in [root.subviews copy]) {
        if (v == bg) continue;
        if (LSBGIsTimeishView(v)) { [root bringSubviewToFront:v]; n++; }
        n += LSBGLiftTimeViews(v, bg, depth + 1);
    }
    return n;
}

// 2.1.2：在海报层里找"系统壁纸视图"——铺满海报层、可见、且看起来是承载壁纸的图片/媒体层。
// 把素材插到它紧上方（时间视图之下），而不是盖在整个海报层之上——根治「素材盖住时间/日期」。
static UIView *LSBGPosterWallpaperSlot(UIView *poster) {
    if (!poster) return nil;
    CGRect pb = poster.bounds;
    CGFloat pArea = pb.size.width * pb.size.height;
    if (pArea <= 0) return nil;
    NSMutableArray *queue = [NSMutableArray arrayWithObject:poster];
    UIView *best = nil;
    NSInteger depth = 0;
    while (queue.count && depth <= 6) {
        NSInteger levelCount = (NSInteger)queue.count;
        for (NSInteger i = 0; i < levelCount; i++) {
            UIView *v = queue[0];
            [queue removeObjectAtIndex:0];
            if (v == gLockView) continue;
            CGRect f = v.frame;
            CGFloat area = f.size.width * f.size.height;
            if (area >= pArea * 0.7 && !v.hidden && v.alpha > 0.01) {
                NSString *cn = NSStringFromClass(v.class) ?: @"";
                // 排除时间/日期/文字类，绝不把时间视图当壁纸槽
                if (LSBGIsTimeishView(v)) {
                    for (UIView *s in v.subviews) [queue addObject:s];
                    continue;
                }
                BOOL imagey = ([v isKindOfClass:[UIImageView class]] ||
                               [cn containsString:@"Image"] ||
                               [cn containsString:@"Wallpaper"] ||
                               [cn containsString:@"Backdrop"] ||
                               [cn containsString:@"Media"]);
                if (imagey) { best = v; }
            }
            for (UIView *s in v.subviews) [queue addObject:s];
        }
        depth++;
    }
    return best;
}

static UIView *gPosterHostCache = nil;  // 弱语义：每次校验是否还在窗口树里

static UIView *LSBGPosterHostView(void) {
    // 缓存优先：海报层 layoutSubviews 触发极频繁，避免每次全窗口 DFS 卡顿
    if (gPosterHostCache && gPosterHostCache.window && gPosterHostCache.superview)
        return gPosterHostCache;
    gPosterHostCache = nil;
    Class poster = gPosterClass ?: objc_getClass("PBUIPosterFloatingView");
    if (!poster) return nil;
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        NSArray *wins = [app respondsToSelector:@selector(windows)] ? [app windows] : nil;
        for (UIWindow *w in wins) {
            if (w.hidden) continue;
            UIView *v = LSBGFindSubViewOfClass(w, poster);
            if (v && !v.hidden) { gPosterHostCache = v; return v; }
        }
    } @catch (NSException *e) {}
    return nil;
}

// ===== 2.5.0 iOS 16.5 正解：素材挂进锁屏封面 CSCoverSheetView =====
// 实机诊断（ios16CoverTree / ios16DateChain，2026-12-09）确认 iOS 16.5 结构：
//   SBCoverSheetWindow (L1050)
//     CSCoverSheetView
//       SBUIBackgroundView              idx0  系统背景（含 BSUIBackdropView/MTMaterialView）
//       SBFStatusBarLegibilityView      idx1
//       SBFTouchPassThroughView         idx2  ← 时间分支：UIVisualEffectView/UIView/SBFLockScreenDateView
//         SBFLockScreenDateView  → CSProminentDisplayView → BSUIVibrancyEffectView
//           → CSProminentTimeView(_UIAnimatingLabel "08:06")  ← 时间是 vibrancy 镂空，透出它下方的内容
//       SBFTouchPassThroughView         idx3  PBUIPosterFloatingLayerReplica
//       CSScrollView                    idx4  ← 通知列表（在时间之后 = 更高层）
//       CSQuickActionsView              ...
// 时间用 BSUIVibrancyEffectView（ vibrate 「透出下方」）——这正是 iOS 16 系统壁纸时间的原理：
// 时间文字镂空，透出它下面的壁纸。所以把素材插到「时间分支 idx2 之下、背景 idx0 之上」
// = 素材成为时间透出的内容，效果与关闭插件时透出系统壁纸完全一致（原生、清晰、不遮素材）。
// 之前 2.3.0 挂 _SBWallpaperSecureWindow(L-3) 是 iOS18 假设，且素材在 index0 还被系统
// 壁纸视图盖住 → 时间透不出素材 = 「不显示时间」。通知在 idx4 天然高于素材，不受影响。
static UIView *LSBGCoverSheetView(void) {
    Class cls = gCoverClass ?: objc_getClass("CSCoverSheetView");
    if (!cls) return nil;
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        for (UIWindow *w in ([app respondsToSelector:@selector(windows)] ? [app windows] : nil)) {
            NSString *cn = NSStringFromClass(w.class) ?: @"";
            if (![cn containsString:@"CoverSheet"] || w.hidden) continue;
            UIView *v = LSBGFindSubViewOfClass(w, cls);
            if (v) return v;
        }
    } @catch (NSException *e) {}
    return nil;
}

// 找到时间视图 SBFLockScreenDateView 在 CSCoverSheetView 里的「直接子分支」，
// 素材要插到这个分支之下。返回 nil 表示找不到时间分支（不硬插，避免盖住时间）。
static UIView *LSBGTimeBranchInCover(UIView *cover) {
    Class dateCls = objc_getClass("SBFLockScreenDateView");
    if (!dateCls) return nil;
    UIView *dateV = LSBGFindSubViewOfClass(cover, dateCls);
    if (!dateV) return nil;
    UIView *cur = dateV;
    while (cur && cur.superview && cur.superview != cover) cur = cur.superview;
    return (cur && cur.superview == cover) ? cur : nil;   // cover 的直接子视图 = 时间分支
}

// 挂素材进封面：时间分支之下、背景之上。返回 YES 表示挂成功。
static BOOL LSBGMountInCover(BOOL verbose) {
    if (!gLockView) return NO;
    UIView *cover = LSBGCoverSheetView();
    if (!cover) return NO;
    UIView *timeBranch = LSBGTimeBranchInCover(cover);
    if (!timeBranch) return NO;                       // 找不到时间就不挂（宁可不显示也不遮时间）
    if (gLockView.superview != cover) {
        if (gLockView.superview) [gLockView removeFromSuperview];
        gLockView.frame = cover.bounds;
        gLockView.layer.zPosition = 0;
        gLockView.layer.mask = nil;
        gLockView.alpha = 1.0f;
        // 插到时间分支紧下方：上面是时间（vibrancy 透出素材）+通知，下面是系统背景
        [cover insertSubview:gLockView belowSubview:timeBranch];
    } else if (!CGRectEqualToRect(gLockView.frame, cover.bounds)) {
        gLockView.frame = cover.bounds;
    }
    // 兜底：系统可能在布局中把时间分支挪走或把素材抬上去，这里强制把时间分支压在素材之上
    NSInteger ti = [cover.subviews indexOfObject:timeBranch];
    NSInteger mi = [cover.subviews indexOfObject:gLockView];
    if (ti != NSNotFound && mi != NSNotFound && ti < mi) {
        [cover insertSubview:timeBranch aboveSubview:gLockView];
    }
    if (verbose) {
        static BOOL logged = NO;
        if (!logged) {
            logged = YES;
            LSBGDiagLine(@"锁屏背景=iOS16封面挂载(时间vibrancy透出素材)");
            LSBGHB(@{@"coverHost": NSStringFromClass(cover.class) ?: @"?",
                     @"timeBranch": NSStringFromClass(timeBranch.class) ?: @"?"});
        }
    }
    return YES;
}

// 2.3.0 正解（iOS18 兜底）：系统壁纸窗口 _SBWallpaperSecureWindow（level -3，最底层）。
static UIWindow *LSBGWallpaperWindow(void) {
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        for (UIWindow *w in ([app respondsToSelector:@selector(windows)] ? [app windows] : nil)) {
            NSString *cn = NSStringFromClass(w.class);
            if ([cn containsString:@"Wallpaper"] && w.windowLevel < 0) return w;
        }
    } @catch (NSException *e) {}
    return nil;
}

static BOOL LSBGMountInWallpaperWindow(void) {
    if (!gLockView) return NO;
    UIWindow *wp = LSBGWallpaperWindow();
    if (!wp) return NO;
    if (gLockView.superview != wp) {
        if (gLockView.superview) [gLockView removeFromSuperview];
        gLockView.frame = wp.bounds;
        gLockView.layer.zPosition = 0;
        gLockView.layer.mask = nil;
        gLockView.alpha = 1.0f;
        // 插到壁纸视图之上、其它一切之下：系统时间镂空透出素材，通知/按钮在更高层不受影响
        [wp insertSubview:gLockView atIndex:0];
    } else if (!CGRectEqualToRect(gLockView.frame, wp.bounds)) {
        gLockView.frame = wp.bounds;
    }
    return YES;
}

// 2.0.6 架构变更：锁屏背景从「挂进 CSCoverSheetView」改为「自建独立窗口」
// （层级在系统壁纸之上、封面窗口之下）。挂载法的死穴：封面任何
// presentation 变化（下拉通知中心/控制中心/切锁屏页面）都会重组封面子视图、
// 缩放封面 transform——挂在里面的 AVPlayerLayer 随之被摘下重插/掉帧，
// 用户看到「先停一下再播放」。独立窗口不随封面动，播放全程不中断。

static NSString *gLockCurPath = nil;
static UIWindow *gLockWindow  = nil;              // 2.0.6：锁屏背景独立窗口
static CGFloat   gLockLevel   = -0.5;
static NSInteger gLockProbeFails = 0;

// 锁屏背景窗口层级（2.0.6b 修正）：必须同时满足——
//   盖：系统壁纸窗口（-3）、桌面窗口（-2）、SBWindow（-1）等一切负 level 窗口
//   不盖：灵动岛/状态栏/封面（L0+，锁屏时真正该在上层的）
// 所以固定取 -0.5（夹在 (-1, 0) 区间）。2.0.6 初版用壁纸 level+0.5（-2.5），
// 会被锁屏时仍参与合成的匿名 UIWindow/SBWindow（L-2/L-1）盖住——「看不到素材」
static CGFloat LSBGProbeLockLevel(BOOL *foundOut, NSString **hostClassOut) {
    CGFloat best = -CGFLOAT_MAX;
    BOOL found = NO;
    NSString *bestCls = nil;
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        NSArray *wins = [app respondsToSelector:@selector(windows)] ? [app windows] : nil;
        for (UIWindow *w in wins) {
            NSString *cn = NSStringFromClass(w.class).lowercaseString;
            if (!([cn containsString:@"wallpaper"] || [cn containsString:@"poster"])) continue;
            if (w.windowLevel >= 0) continue;
            if (w.windowLevel > best) { best = w.windowLevel; bestCls = NSStringFromClass(w.class); found = YES; }
        }
    } @catch (NSException *e) {}
    if (foundOut) *foundOut = found;
    if (hostClassOut) *hostClassOut = bestCls;
    // 壁纸 level 在正常区间（-10 ~ 0）→ 用 -0.5；异常（贴脸 0 或极深）→ 退回上浮 0.5
    if (found && best > -10.0 && best < 0.0) return -0.5;
    return found ? best + 0.5 : -0.5;
}

static void LSBGEnsureLockWindow(void) {
    BOOL found = NO;
    NSString *hc = nil;
    CGFloat lv = LSBGProbeLockLevel(&found, &hc);

    if (gLockWindow) {
        if (lv != gLockLevel) { gLockLevel = lv; gLockWindow.windowLevel = lv; }
        return;
    }
    // 防安全模式：探测不到壁纸窗口就先不建；连续失败超 6s 用兜底层级
    if (!found) {
        gLockProbeFails++;
        if (gLockProbeFails < 20) return;
    } else {
        gLockProbeFails = 0;
    }
    gLockLevel = lv;

    @try {
        CGRect screenBounds = [UIScreen mainScreen].bounds;
        if (CGRectIsEmpty(screenBounds)) screenBounds = CGRectMake(0, 0, 393, 852);

        UIWindow *w = nil;
        @try {
            id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
            NSArray *wins = [app respondsToSelector:@selector(windows)] ? [app windows] : nil;
            for (UIWindow *sw in wins) {
                if (sw.windowScene) {
                    w = [[UIWindow alloc] initWithWindowScene:sw.windowScene];
                    break;
                }
            }
        } @catch (NSException *e) { w = nil; }
        if (!w) w = [[UIWindow alloc] initWithFrame:screenBounds];
        else   w.frame = screenBounds;

        // 与桌面背景同款：不加 rootViewController，view 直接挂 window，
        // 旋转时 tick 里比对 window.bounds 同步 frame（该模式桌面端已验证）
        w.windowLevel            = lv;
        w.userInteractionEnabled = NO;
        w.opaque                 = NO;
        w.backgroundColor        = [UIColor clearColor];
        w.hidden                 = YES;   // 锁屏时才显示
        gLockWindow  = w;
        LSBGHB(@{@"lockWinLevel": @(lv), @"lockWin": @"created"});
    } @catch (NSException *e) {
        LSBGHB(@{@"lastError": [e reason] ?: @"lock-window-create-failed", @"lastStage": @"lock-window-create-failed"});
    }
}

// 2.0.5：解锁/桌面态预创建锁屏背景实例（pause 挂着、不显示）——
// 在桌面选好素材后进锁屏时直接显示播放，免文件打开+首帧解码的冷启动
// 黑窗（「选好素材先停一下再播放」）。实例已存在且素材未变则不动
static void LSBGPreWarmLock(void) {
    @try {
        NSString *path = LSBGLocationPath(&gLock);
        if (!path || !path.length) {
            if (gLockView) {
                if (gLockView.superview) [gLockView removeFromSuperview];
                gLockView = nil;
                gLockCurPath = nil;
            }
            return;
        }
        if (!gLockView || ![gLockCurPath isEqualToString:path]) {
            if (gLockView) {
                if ([gLockView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gLockView setActive:NO];
                if (gLockView.superview) [gLockView removeFromSuperview];
                gLockView = nil;
            }
            gLockWallMounted = NO;
            gLockPosterMounted = NO;
            gLockCoverMounted  = NO;
            gLockView = LSBGMakeLockBackground(path, NO, gLock.volume);
            gLockCurPath = [path copy];
            if ([gLockView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gLockView setActive:NO];
        }
    } @catch (NSException *e) {}
}

static void LSBGApplyLock(BOOL locked) {
    @try {
        if (!gLock.enabled) {
            // 关开关 = 彻底拆（实例销毁 + 窗口隐藏）
            if (gLockWindow && !gLockWindow.hidden) gLockWindow.hidden = YES;
            if (gLockView) {
                if ([gLockView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gLockView setActive:NO];
                if (gLockView.superview) [gLockView removeFromSuperview];
                gLockView = nil;
                gLockCurPath = nil;
            }
            gLockWallMounted = NO;
            gLockPosterMounted = NO;
            gLockCoverMounted  = NO;
            return;
        }
        if (!locked) {
            // 解锁 = 隐藏窗口 + 停播；实例保留/预创建，锁屏秒显示
            if (gLockWindow && !gLockWindow.hidden) gLockWindow.hidden = YES;
            // 2.5.0：从锁屏封面摘下（先停播再摘，避免声音残留）
            if (gLockCoverMounted && gLockView.superview) {
                if ([gLockView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gLockView setActive:NO];
                [gLockView removeFromSuperview];
                gLockCoverMounted = NO;
            }
            // 2.3.0：从壁纸窗口摘下（壁纸窗口解锁后会被桌面壁纸复用，避免素材残留到桌面）
            if (gLockWallMounted && gLockView.superview) {
                [gLockView removeFromSuperview];
                gLockWallMounted = NO;
            }
            // 2.1.0：从海报层摘下（海报层随封面销毁/重建，避免挂在将死的宿主上）
            if (gLockPosterMounted && gLockView.superview) {
                [gLockView removeFromSuperview];
                gLockPosterMounted = NO;
            }
            if ([gLockView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gLockView setActive:NO];
            LSBGPreWarmLock();   // 2.0.5：预创建/pause 挂着，锁屏显示即播
            return;
        }
        NSString *path = LSBGLocationPath(&gLock);
        if (!path) {
            if (gLockWindow && !gLockWindow.hidden) gLockWindow.hidden = YES;
            LSBGHB(@{@"lockStage": @"waiting-media"});
            return;
        }

        if (!gLockView || ![gLockCurPath isEqualToString:path]) {
            if (gLockView) {
                if ([gLockView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gLockView setActive:NO];
                if (gLockView.superview) [gLockView removeFromSuperview];
                gLockView = nil;
            }
            gLockWallMounted = NO;
            gLockPosterMounted = NO;
            gLockCoverMounted  = NO;
            gLockView = LSBGMakeLockBackground(path, NO, gLock.volume);
            gLockCurPath = [path copy];
            if (!gLockView) { LSBGHB(@{@"lockStage": @"media-load-failed"}); return; }
            gLockView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            LSBGHB(@{@"lockStage": [NSString stringWithFormat:@"mounted %@", path.lastPathComponent]});
            LSBGDiagLine([NSString stringWithFormat:@"锁屏整体背景 %@", path.lastPathComponent]);
        } else if ([gLockView isKindOfClass:[LSBGVideoView class]]) {
            [(LSBGVideoView *)gLockView updateSound:NO volume:gLock.volume];
        }
        // 2.0.2：不透明度直射
        if (fabs(gLockView.alpha - gLockOpacity) > 0.001) gLockView.alpha = gLockOpacity;

        // 2.5.0 正解（iOS 16.5）：素材插进锁屏封面 CSCoverSheetView，紧贴时间分支之下。
        // 时间是 BSUIVibrancyEffectView 镂空透出下方内容 → 透出素材，效果与系统壁纸一致。
        // 通知在 CSScrollView(idx4) 天然高于素材，不受影响。素材完整铺满、不挖空、不自绘。
        BOOL mountedCover = LSBGMountInCover(YES);
        if (mountedCover) {
            gLockCoverMounted  = YES;
            gLockWallMounted   = NO;
            gLockPosterMounted = NO;
            if (gLockWindow && !gLockWindow.hidden) gLockWindow.hidden = YES;
        } else {
            gLockCoverMounted = NO;
            // 兜底①（iOS18）：系统壁纸窗口
            BOOL mountedWall = LSBGMountInWallpaperWindow();
            if (mountedWall) {
                gLockWallMounted   = YES;
                gLockPosterMounted = NO;
                if (gLockWindow && !gLockWindow.hidden) gLockWindow.hidden = YES;
                static BOOL gWallLogged = NO;
                if (!gWallLogged) {
                    gWallLogged = YES;
                    LSBGDiagLine(@"锁屏背景=系统壁纸窗口挂载(iOS18兜底)");
                    LSBGHB(@{@"wallHost": NSStringFromClass(gLockView.superview.class) ?: @"?"});
                }
            } else {
                gLockWallMounted = NO;
                // 兜底②：老海报层方案
                UIView *poster = LSBGPosterHostView();
                if (poster) {
                    if (gLockView.superview != poster) {
                        if (gLockView.superview) [gLockView removeFromSuperview];
                        gLockView.frame = poster.bounds;
                        gLockView.layer.zPosition = 0;
                        [poster insertSubview:gLockView atIndex:0];
                        gLockPosterMounted = YES;
                        LSBGDiagLine([NSString stringWithFormat:@"锁屏背景兜底挂海报层 %@",
                                      NSStringFromClass(poster.class)]);
                    } else if (!CGRectEqualToRect(gLockView.frame, poster.bounds)) {
                        gLockView.frame = poster.bounds;
                    }
                    LSBGApplyTimeAvoidMask(gLockView);
                    if (gLockWindow && !gLockWindow.hidden) gLockWindow.hidden = YES;
                } else {
                    // 兜底③：独立窗口
                    gLockPosterMounted = NO;
                    LSBGEnsureLockWindow();
                    if (!gLockWindow) { LSBGHB(@{@"lockStage": @"lock-window-pending"}); return; }
                    if (gLockView.superview != gLockWindow) {
                        if (gLockView.superview) [gLockView removeFromSuperview];
                        gLockView.frame = gLockWindow.bounds;
                        [gLockWindow addSubview:gLockView];
                        LSBGDiagLine(@"锁屏背景窗口挂载");
                    } else if (!CGRectEqualToRect(gLockView.frame, gLockWindow.bounds)) {
                        gLockView.frame = gLockWindow.bounds;
                    }
                    if (gLockWindow.hidden) {
                        gLockWindow.hidden = NO;
                        LSBGDiagLine(@"锁屏背景窗口显示");
                    }
                }
            }
        }
        // 2.5.1：黑屏时挂素材但不播放（画面留在层里、声音停）；亮屏心跳自动恢复播放
        // 2.5.3【根治声音残留】：播放前最终复核 isUILocked。解锁动画期间封面窗口还没
        // hidden，即使有钩子传 YES 走进本函数，只要实际已解锁就 pause——绝不残留声音。
        // 只在播放点复核、不动挂载逻辑，避免影响「下滑显示素材」的时机。
        BOOL shouldPlay = LSBGLockState(LSBGIsLocked()) && !gScreenBlanked;
        if ([gLockView isKindOfClass:[LSBGVideoView class]])
            [(LSBGVideoView *)gLockView setActive:shouldPlay];
        // 2.0.8：锁屏态心跳——「没反应」类问题一锤定音：
        // 素材名 | alpha | 挂载 | 窗口隐藏 | 窗口层级 | 类型
        static NSString *gLastLockHB = nil;
        NSString *lockHB = [NSString stringWithFormat:@"%@|a=%.2f|mnt=%d|hid=%d|L=%.1f|%@|host=%@",
                            path.lastPathComponent ?: @"?", gLockView.alpha,
                            gLockView.superview != nil,
                            (gLockCoverMounted ? 0 : (gLockWallMounted ? 0 : (gLockPosterMounted ? 0 : (gLockWindow.hidden ? 1 : 0)))),
                            gLockWindow.windowLevel,
                            [gLockView isKindOfClass:[LSBGLockFrameVideoView class]] ? @"video-frame"
                            : ([gLockView isKindOfClass:[LSBGVideoView class]] ? @"video" : @"image"),
                            gLockCoverMounted ? @"cover" : (gLockWallMounted ? @"wallpaper" : (gLockPosterMounted ? @"poster" : (gLockWindow ? @"window" : @"none")))];
        if (![lockHB isEqualToString:gLastLockHB]) {
            gLastLockHB = [lockHB copy];
            // 2.1.6：只抓「锁屏态」的海报层结构（本函数仅在锁屏态调用），
            // 避免解锁态抓到空树误导定位。首次锁屏抓一次即可。
            UIView *hostPoster = gLockView.superview;
            static BOOL gLockedTreeLogged = NO;
            if (!gLockedTreeLogged && hostPoster) {
                gLockedTreeLogged = YES;
                LSBGHB(@{@"lockStage": [NSString stringWithFormat:@"shown %@", lockHB],
                         @"lockOpacity": @(gLockOpacity),
                         @"lockedPosterTree": LSBGPosterTreeDump(hostPoster),
                         @"lockedPosterLayers": LSBGLayerTreeDump(hostPoster.layer)});
            } else {
                LSBGHB(@{@"lockStage": [NSString stringWithFormat:@"shown %@", lockHB],
                         @"lockOpacity": @(gLockOpacity)});
            }
        }
    } @catch (NSException *e) {
        LSBGHB(@{@"lastError": [e reason] ?: @"lock-exception", @"lastStage": @"lock-exception"});
    }
}


#pragma mark - 模块⑤：桌面背景（自建独立窗口，DesktopWallpaper 2.3.6 架构）

static UIWindow *gWallWindow   = nil;
static UIView   *gWallView     = nil;
static CGFloat   gWallLevel    = -2.5;
static NSInteger gProbeFails   = 0;
static NSString *gCurPath      = nil;
static BOOL      gCurVideo     = NO;
static NSInteger gTicks        = 0;
static CGFloat   gProbeWpL     = 0;
static CGFloat   gProbeHsL     = 0;
static NSString *gProbeWpCls   = nil;
static dispatch_source_t gPollTimer = NULL;

static UIView *LSBGWallpaperViewForVariant(NSInteger variant) {
    @try {
        Class wpc = objc_getClass("SBWallpaperController");
        if (!wpc) return nil;
        id ctrl = ((id(*)(Class, SEL))objc_msgSend)(wpc, @selector(sharedInstance));
        SEL vsel = @selector(wallpaperViewForVariant:);
        if (!ctrl || ![ctrl respondsToSelector:vsel]) return nil;
        UIView *v = ((UIView *(*)(id, SEL, NSInteger))objc_msgSend)(ctrl, vsel, variant);
        return [v isKindOfClass:[UIView class]] ? v : nil;
    } @catch (NSException *e) { return nil; }
}

// 目标层级 = 「系统壁纸窗口」与「主屏窗口」两者层级的中间值——我方永远夹在
// 「系统壁纸之上、图标之下」，系统壁纸层级漂移也跟得住。
static CGFloat LSBGProbeWallpaperLevel(BOOL *foundOut, NSString **hostClassOut,
                                       CGFloat *wpLevelOut, CGFloat *hsLevelOut) {
    if (foundOut) *foundOut = NO;
    if (wpLevelOut) *wpLevelOut = 0;
    if (hsLevelOut)  *hsLevelOut  = 0;
    if (hostClassOut) *hostClassOut = nil;

    for (NSInteger variant = 0; variant <= 1; variant++) {
        @try {
            UIView *v = LSBGWallpaperViewForVariant(variant);
            UIWindow *w = v.window;
            if (w && w.windowLevel < 0) {
                if (foundOut) *foundOut = YES;
                if (hostClassOut) *hostClassOut = NSStringFromClass(w.class);
                if (wpLevelOut) *wpLevelOut = w.windowLevel;
                break;
            }
        } @catch (NSException *e) {}
    }
    if (!foundOut || !*foundOut) {
        CGFloat best = -CGFLOAT_MAX;
        NSString *bestCls = nil;
        @try {
            id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
            NSArray *wins = [app respondsToSelector:@selector(windows)] ? [app windows] : nil;
            for (UIWindow *w in wins) {
                NSString *cn = NSStringFromClass(w.class).lowercaseString;
                if (!([cn containsString:@"wallpaper"] || [cn containsString:@"poster"])) continue;
                if (w.windowLevel >= 0) continue;
                if (w.windowLevel > best) { best = w.windowLevel; bestCls = NSStringFromClass(w.class); }
            }
        } @catch (NSException *e) {}
        if (best > -CGFLOAT_MAX) {
            if (foundOut) *foundOut = YES;
            if (hostClassOut) *hostClassOut = bestCls;
            if (wpLevelOut) *wpLevelOut = best;
        }
    }

    CGFloat hsL = 0;
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        NSArray *wins = [app respondsToSelector:@selector(windows)] ? [app windows] : nil;
        CGFloat best = CGFLOAT_MAX;
        for (UIWindow *w in wins) {
            NSString *cn = NSStringFromClass(w.class).lowercaseString;
            if (![cn containsString:@"homescreen"]) continue;
            if (w.windowLevel < best) best = w.windowLevel;
        }
        if (best < CGFLOAT_MAX) hsL = best;
    } @catch (NSException *e) {}

    BOOL foundWP = foundOut && *foundOut;
    CGFloat wpL  = (wpLevelOut && *wpLevelOut != 0) ? *wpLevelOut : 0;
    if (hsLevelOut) *hsLevelOut = hsL;

    CGFloat target;
    if (foundWP && hsL != 0 && hsL > wpL) target = (wpL + hsL) / 2.0;
    else if (foundWP)                 target = wpL + 0.5;
    else if (hsL != 0)                target = hsL - 0.5;
    else                              target = -2.5;

    gProbeWpL   = foundWP ? wpL : 0;
    gProbeHsL   = hsL;
    gProbeWpCls = (hostClassOut && *hostClassOut) ? *hostClassOut : (hsL != 0 ? @"HomeScreenWindow" : nil);
    return target;
}

static void LSBGEnsureWallWindow(void) {
    NSString *hc = nil;
    BOOL found = NO;
    CGFloat wpL = 0, hsL = 0;
    CGFloat lv = LSBGProbeWallpaperLevel(&found, &hc, &wpL, &hsL);

    if (gWallWindow) {
        if (lv != gWallLevel) {
            gWallLevel = lv;
            gWallWindow.windowLevel = lv;
        }
        return;
    }
    // 防安全模式：探测不到壁纸/主屏窗口就先不建窗口；连续失败超过 6s 才用兜底层级
    if (!found) {
        gProbeFails++;
        if (gProbeFails < 20) return;
    } else {
        gProbeFails = 0;
    }
    gWallLevel = lv;

    @try {
        CGRect screenBounds = [UIScreen mainScreen].bounds;
        if (CGRectIsEmpty(screenBounds)) screenBounds = CGRectMake(0, 0, 393, 852);

        UIWindow *w = nil;
        @try {
            id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
            NSArray *wins = [app respondsToSelector:@selector(windows)] ? [app windows] : nil;
            for (UIWindow *sw in wins) {
                if (sw.windowScene) {
                    w = [[UIWindow alloc] initWithWindowScene:sw.windowScene];
                    break;
                }
            }
        } @catch (NSException *e) { w = nil; }
        if (!w) w = [[UIWindow alloc] initWithFrame:screenBounds];
        else   w.frame = screenBounds;

        w.windowLevel            = lv;
        w.userInteractionEnabled = NO;
        w.opaque                 = NO;
        w.backgroundColor        = [UIColor clearColor];
        w.hidden                 = NO;   // 不抢 key 窗口
        gWallWindow = w;
        LSBGHB(@{@"ownWindowLevel": @(lv), @"wallpaperClass": hc ?: @"?", @"ownWindow": @"created"});
    } @catch (NSException *e) {
        LSBGHB(@{@"lastError": [e reason] ?: @"window-create-failed", @"lastStage": @"window-create-failed"});
    }
}

static NSString *LSBGWindowsDump(void) {
    NSMutableArray *a = [NSMutableArray array];
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        NSArray *wins = [app respondsToSelector:@selector(windows)] ? [app windows] : nil;
        for (UIWindow *w in wins) {
            [a addObject:[NSString stringWithFormat:@"%@(h%d a%.1f L%.0f %.0fx%.0f)",
                          NSStringFromClass(w.class), w.hidden ? 1 : 0, w.alpha, w.windowLevel,
                          w.bounds.size.width, w.bounds.size.height]];
        }
    } @catch (NSException *e) {}
    return [a componentsJoinedByString:@" | "];
}

static void LSBGApplyHome(BOOL force) {
    @try {
        BOOL locked   = LSBGIsLocked();
        BOOL sbActive = LSBGSpringBoardActive();
        BOOL appFront = LSBGAppIsFront();

        NSString *path = LSBGLocationPath(&gHome);
        BOOL exists = (path.length > 0);

        // 三层分离：visible（画面）/ playing（播放）/ audible（声音）
        BOOL visible  = gHome.enabled && exists && !locked && sbActive && !appFront && !gScreenBlanked;
        BOOL wantAudio = visible && gHome.sound && LSBGAnySceneActive();
        BOOL audible   = wantAudio && gSessionOn;

        if (!visible) {
            if (gWallWindow && !gWallWindow.hidden) gWallWindow.hidden = YES;
            if ([gWallView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gWallView setActive:NO];
            NSString *cur = [NSString stringWithFormat:@"inactive en=%d exists=%d lock=%d sbState=%ld scene=%d appFront=%d winHidden=%d front=%@ bks=%ld",
                             gHome.enabled, exists, locked, (long)LSBGSBAppState(), LSBGAnySceneActive() ? 1 : 0,
                             appFront ? 1 : 0, gWallWindow ? (gWallWindow.hidden ? 1 : 0) : 1,
                             LSBGFrontMostBundle() ?: @"-", (long)LSBGBKSState()];
            static NSString *lastInactive = nil;
            if (force || ![lastInactive isEqualToString:cur]) {
                lastInactive = cur;
                LSBGHB(@{@"homeRunState": cur, @"hbAt": LSBGNow(),
                         @"winHidden": @(gWallWindow ? gWallWindow.hidden : YES),
                         @"lastStage": !gHome.enabled ? @"home-disabled" : (!exists ? @"home-waiting-media" : @"home-covered")});
            }
            return;
        }

        LSBGEnsureWallWindow();
        if (!gWallWindow) return;
        if (gWallWindow.hidden) gWallWindow.hidden = NO;

        BOOL isVideoNow  = LSBGIsVideoPath(path);
        BOOL mediaChanged = (!gCurPath || ![gCurPath isEqualToString:path] || (gCurVideo != isVideoNow));

        if (!gWallView) {
            gWallView = LSBGMakeBackground(path, NO, gHome.volume, 0.0f);
            if (!gWallView) { LSBGHB(@{@"lastError": @"素材加载失败", @"lastStage": @"make-bg-failed"}); return; }
            gWallView.frame = gWallWindow.bounds;
            [gWallWindow addSubview:gWallView];
            mediaChanged = NO;
        } else if (mediaChanged && ([gWallView isKindOfClass:[LSBGVideoView class]] != isVideoNow)) {
            [gWallView removeFromSuperview];
            gWallView = LSBGMakeBackground(path, NO, gHome.volume, 0.0f);
            if (!gWallView) { LSBGHB(@{@"lastError": @"素材加载失败", @"lastStage": @"make-bg-failed"}); return; }
            gWallView.frame = gWallWindow.bounds;
            [gWallWindow addSubview:gWallView];
            mediaChanged = NO;
        } else if (mediaChanged) {
            if ([gWallView isKindOfClass:[LSBGVideoView class]]) {
                [(LSBGVideoView *)gWallView loadMedia:path sound:NO volume:gHome.volume];
            } else {
                LSBGSetImageAsync((UIImageView *)gWallView, path);
            }
        } else if ([gWallView isKindOfClass:[LSBGVideoView class]]) {
            [(LSBGVideoView *)gWallView updateSound:NO volume:gHome.volume];
        }

        if (!CGRectEqualToRect(gWallView.frame, gWallWindow.bounds))
            gWallView.frame = gWallWindow.bounds;

        if ([gWallView isKindOfClass:[LSBGVideoView class]]) {
            [(LSBGVideoView *)gWallView setActive:YES];   // 画面可见就播，关声音≠暂停
            [(LSBGVideoView *)gWallView updateSound:NO volume:gHome.volume];
        }

        gCurPath  = path;
        gCurVideo = isVideoNow;

        NSInteger bksState = LSBGBKSState();
        NSString *cur = [NSString stringWithFormat:@"en=%d lock=%d sbState=%ld scene=%d life=%d front=%@ layout=%d bks=%ld appFront=%d sound=%d want=%d sess=%d play=%d winHidden=%d media=%@",
                         gHome.enabled ? 1 : 0, locked, (long)LSBGSBAppState(), LSBGAnySceneActive() ? 1 : 0, gSBLifecycleInactive ? 1 : 0,
                         LSBGFrontMostBundle() ?: @"-", LSBGFrontmostIsDesktop() ? 1 : 0, (long)bksState,
                         appFront ? 1 : 0, gHome.sound ? 1 : 0, wantAudio ? 1 : 0, gSessionOn ? 1 : 0, audible ? 1 : 0,
                         gWallWindow.hidden ? 1 : 0, path.lastPathComponent];
        static NSString *lastRun = nil;
        if (force || ![lastRun isEqualToString:cur]) {
            lastRun = cur;
            NSMutableDictionary *kv = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                @"home-applied", @"lastStage", cur, @"homeRunState", LSBGWindowsDump(), @"windows", nil];
            if (force) {
                [kv setObject:LSBGNow() forKey:@"hbAt"];
                [kv setObject:path.lastPathComponent ?: @"" forKey:@"media"];
            } else {
                [kv setObject:LSBGNow() forKey:@"appliedAt"];
                [kv setObject:path.lastPathComponent ?: @"" forKey:@"media"];
            }
            LSBGHB(kv);
        }
    } @catch (NSException *e) {
        LSBGHB(@{@"lastError": [e reason] ?: @"home-exception", @"lastStage": @"home-exception"});
    }
}

#pragma mark - 控制中心背景（必须确认系统呈现状态，未知接口时不挂载）

static BOOL LSBGControlCenterIsPresented(void) {
    @try {
        Class cls = objc_getClass("SBControlCenterController");
        SEL shared = NSSelectorFromString(@"sharedInstance");
        if (!cls || ![cls respondsToSelector:shared]) return NO;
        id controller = ((id(*)(id, SEL))objc_msgSend)(cls, shared);
        for (NSString *name in @[@"isVisible", @"isPresented", @"isControlCenterVisible"]) {
            SEL selector = NSSelectorFromString(name);
            NSMethodSignature *signature = [controller methodSignatureForSelector:selector];
            if (!signature || signature.numberOfArguments != 2) continue;
            const char *type = signature.methodReturnType;
            if (strcmp(type, @encode(BOOL)) != 0 && strcmp(type, "B") != 0 && strcmp(type, "c") != 0) continue;
            return ((BOOL(*)(id, SEL))objc_msgSend)(controller, selector);
        }
    } @catch (NSException *e) {}
    return NO; // 不支持的系统接口宁可不显示，也不能挂到普通根视图。
}

static UIView *LSBGFindCCView(UIView *root, NSUInteger depth, NSUInteger *budget, CGFloat *bestArea) {
    if (!root || depth > 24 || !budget || *budget == 0) return nil;
    (*budget)--;
    NSString *name = NSStringFromClass(root.class).lowercaseString;
    BOOL namedCC = [name containsString:@"controlcenter"] || [name hasPrefix:@"ccui"];
    UIWindow *window = root.window;
    if (namedCC && window && LSBGViewIsVisible(root)) {
        CGRect rect = [root convertRect:root.bounds toView:window];
        CGFloat minW = MAX(240.0, CGRectGetWidth(window.bounds) * 0.70);
        CGFloat minH = MAX(220.0, CGRectGetHeight(window.bounds) * 0.32);
        CGFloat area = CGRectGetWidth(rect) * CGRectGetHeight(rect);
        if (CGRectGetWidth(rect) >= minW && CGRectGetHeight(rect) >= minH &&
            !CGRectIsEmpty(CGRectIntersection(rect, window.bounds)) && area >= *bestArea) {
            *bestArea = area;
            // Keep searching: a more specific full-screen CCUI descendant may be a better host.
            UIView *best = root;
            for (UIView *child in root.subviews) {
                UIView *candidate = LSBGFindCCView(child, depth + 1, budget, bestArea);
                if (candidate) best = candidate;
            }
            return best;
        }
    }
    UIView *best = nil;
    for (UIView *child in root.subviews) {
        UIView *candidate = LSBGFindCCView(child, depth + 1, budget, bestArea);
        if (candidate) best = candidate;
    }
    return best;
}

static UIView *LSBGVisibleCCContainer(void) {
    @try {
        id app = ((id(*)(Class, SEL))objc_msgSend)(objc_getClass("UIApplication"), @selector(sharedApplication));
        NSArray *windows = [app respondsToSelector:@selector(windows)] ? [app windows] : nil;
        CGFloat bestArea = 0.0;
        UIView *best = nil;
        NSUInteger budget = 5000;
        for (UIWindow *window in windows) {
            if (window.hidden || window.alpha <= 0.02 || !window.rootViewController.view) continue;
            UIView *candidate = LSBGFindCCView(window.rootViewController.view, 0, &budget, &bestArea);
            if (candidate) best = candidate;
            if (budget == 0) break;
        }
        return best;
    } @catch (NSException *e) { return nil; }
}

static BOOL LSBGCCContainerOnScreen(UIView *container) {
    if (!LSBGViewIsVisible(container) || !container.window) return NO;
    @try {
        CALayer *presentation = container.layer.presentationLayer;
        CALayer *windowPresentation = container.window.layer.presentationLayer;
        if (!presentation || !windowPresentation) return YES;
        CGRect visibleRect = [presentation convertRect:presentation.bounds toLayer:windowPresentation];
        CGRect windowBounds = container.window.bounds;
        return !CGRectIsEmpty(CGRectIntersection(visibleRect, windowBounds));
    } @catch (NSException *e) {
        return LSBGViewIsVisible(container);
    }
}

static void LSBGApplyControlCenter(void) {
    @try {
        NSString *path = (gMasterEnabled && gCC.enabled && !gScreenBlanked && LSBGControlCenterIsPresented()) ? LSBGLocationPath(&gCC) : nil;
        if (!path) {
            gCCVisible = NO;
            if ([gCCView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gCCView setActive:NO];
            if (gCCView.superview) [gCCView removeFromSuperview];
            gCCContainer = nil;
            gCCCurPath = nil;
            return;
        }

        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        UIView *container = gCCContainer;
        BOOL shouldScan = container ? (now - gCCLastScan >= 0.5) : (now - gCCLastScan >= 0.35);
        if (shouldScan) {
            gCCLastScan = now;
            container = LSBGVisibleCCContainer();
            gCCContainer = container;
        }
        if (!container || !LSBGCCContainerOnScreen(container)) {
            gCCVisible = NO;
            if ([gCCView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gCCView setActive:NO];
            if (gCCView.superview) [gCCView removeFromSuperview];
            return;
        }

        if (!gCCView || ![gCCCurPath isEqualToString:path]) {
            if ([gCCView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gCCView setActive:NO];
            [gCCView removeFromSuperview];
            gCCView = LSBGMakeBackground(path, NO, gCC.volume, 0.0f);
            gCCCurPath = [path copy];
            if (!gCCView) { gCCVisible = NO; return; }
            gCCView.userInteractionEnabled = NO;
            gCCView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        }
        if (gCCView.superview != container) {
            [gCCView removeFromSuperview];
            [container insertSubview:gCCView atIndex:0];
        }
        gCCView.frame = container.bounds;
        gCCView.hidden = NO;
        gCCView.alpha = 1.0;
        gCCVisible = LSBGViewIsVisible(gCCView);
        if ([gCCView isKindOfClass:[LSBGVideoView class]]) {
            [(LSBGVideoView *)gCCView setActive:gCCVisible];
            [(LSBGVideoView *)gCCView updateSound:NO volume:gCC.volume];
        }
    } @catch (NSException *e) {
        gCCVisible = NO;
        if ([gCCView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gCCView setActive:NO];
    }
}

#pragma mark - 实际可见视频的统一音频协调（基于实际可见性）

static __weak LSBGVideoView *gAudioOwnerView = nil;

static LSBGLocation *LSBGNotificationLocation(LSBGVideoView *view);

static void LSBGReconcileAudio(BOOL locked) {
    BOOL screenOn = !gScreenBlanked;
    BOOL lockVisible = screenOn && locked && gLock.enabled && LSBGLocationPath(&gLock) && LSBGViewIsVisible(gLockView);
    BOOL homeVisible = screenOn && !locked && gHome.enabled && LSBGLocationPath(&gHome) &&
                       gWallWindow && !gWallWindow.hidden && LSBGViewIsVisible(gWallView);
    BOOL ccVisible = screenOn && gCCVisible && gCC.enabled && LSBGLocationPath(&gCC) && LSBGViewIsVisible(gCCView);

    // Only one visible video may own the shared SpringBoard audio session. This
    // prevents several notification cards from playing the same soundtrack out
    // of phase. Priority is lock screen, Control Center, Home Screen, then cards.
    LSBGVideoView *owner = nil;
    if (lockVisible && gLock.sound && gLock.volume > 0 && [gLockView isKindOfClass:[LSBGVideoView class]])
        owner = (LSBGVideoView *)gLockView;
    else if (ccVisible && gCC.sound && gCC.volume > 0 && [gCCView isKindOfClass:[LSBGVideoView class]])
        owner = (LSBGVideoView *)gCCView;
    else if (homeVisible && gHome.sound && gHome.volume > 0 && [gWallView isKindOfClass:[LSBGVideoView class]])
        owner = (LSBGVideoView *)gWallView;

    NSArray *notificationViews = gNotificationVideos.allObjects;
    LSBGVideoView *cardCandidate = nil;
    LSBGVideoView *previousCardOwner = nil;
    for (LSBGVideoView *view in notificationViews) {
        LSBGLocation *loc = LSBGNotificationLocation(view);
        BOOL visible = screenOn && loc && loc->enabled && LSBGLocationPath(loc) && LSBGViewIsVisible(view);
        [view setActive:visible];
        if (!visible || !loc->sound || loc->volume <= 0) continue;
        if (!cardCandidate) cardCandidate = view;
        if (view == gAudioOwnerView) previousCardOwner = view;
    }
    if (!owner) owner = previousCardOwner ?: cardCandidate;
    LSBGVideoView *oldOwner = gAudioOwnerView;
    if (oldOwner && oldOwner != owner) {
        [oldOwner updateSound:NO volume:oldOwner.volume];
        BOOL isSceneView = oldOwner == gLockView || oldOwner == gWallView || oldOwner == gCCView;
        if (!isSceneView && ![notificationViews containsObject:oldOwner]) [oldOwner setActive:NO];
    }
    gAudioOwnerView = owner;

    if (owner) LSBGRestoreAudioSession();
    else LSBGKillAudioSession();

    if ([gLockView isKindOfClass:[LSBGVideoView class]])
        [(LSBGVideoView *)gLockView updateSound:(gSessionOn && owner == (LSBGVideoView *)gLockView) volume:gLock.volume];
    if ([gWallView isKindOfClass:[LSBGVideoView class]])
        [(LSBGVideoView *)gWallView updateSound:(gSessionOn && owner == (LSBGVideoView *)gWallView) volume:gHome.volume];
    if ([gCCView isKindOfClass:[LSBGVideoView class]])
        [(LSBGVideoView *)gCCView updateSound:(gSessionOn && owner == (LSBGVideoView *)gCCView) volume:gCC.volume];

    for (LSBGVideoView *view in notificationViews) {
        LSBGLocation *loc = LSBGNotificationLocation(view);
        [view updateSound:(gSessionOn && owner == view) volume:loc ? loc->volume : 0.5f];
    }
}

#pragma mark - 旧素材 / 旧「当前背景」迁移（老用户无缝升级）

static NSArray<NSString *> *LSBGMediaExts(void) {
    return @[@"png", @"jpg", @"jpeg", @"webp", @"gif", @"mp4", @"mov", @"m4v"];
}

static void LSBGMigrateOldMedia(void) {
    @try {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSMutableDictionary *lib = [NSMutableDictionary dictionaryWithContentsOfFile:LSBG_LIB_FILE];
        if (!lib) lib = [NSMutableDictionary dictionary];
        NSMutableArray *items = [lib[@"items"] isKindOfClass:[NSArray class]] ? [lib[@"items"] mutableCopy] : [NSMutableArray array];

        NSMutableSet *known = [NSMutableSet set];
        for (id it in items) if ([it isKindOfClass:[NSDictionary class]]) { id p = it[@"path"]; if ([p isKindOfClass:[NSString class]]) [known addObject:p]; }

        NSArray *oldDirs = @[@"/var/mobile/Documents/LockBackground/Lockscreen",
                             @"/var/mobile/Documents/LockBackground/Home",
                             @"/var/mobile/Documents/LockNCBackground",
                             kFolder];
        NSInteger added = 0;
        for (NSString *dir in oldDirs) {
            if (![fm fileExistsAtPath:dir]) continue;
            NSDirectoryEnumerator *e = [fm enumeratorAtPath:dir];
            NSString *f;
            while ((f = [e nextObject])) {
                if (added >= 80) break;
                if ([f hasPrefix:@"."]) continue;
                NSString *ext = f.pathExtension.lowercaseString;
                if (![LSBGMediaExts() containsObject:ext]) continue;
                NSString *full = [dir stringByAppendingPathComponent:f];
                if ([known containsObject:full]) continue;
                NSString *kind = ([ext isEqualToString:@"mp4"] || [ext isEqualToString:@"mov"] || [ext isEqualToString:@"m4v"]) ? @"video" : @"image";
                NSString *name = [f.lastPathComponent stringByDeletingPathExtension];
                [items addObject:@{@"id": [[NSUUID UUID] UUIDString], @"name": name.length ? name : @"未命名",
                                   @"kind": kind, @"path": full, @"date": LSBGNow()}];
                [known addObject:full];
                added++;
            }
        }
        if (added > 0) {
            [lib setObject:items forKey:@"items"];
            [fm createDirectoryAtPath:[LSBG_LIB_FILE stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
            [lib writeToFile:LSBG_LIB_FILE atomically:YES];
            LSBGDiagLine([NSString stringWithFormat:@"迁移旧素材 %ld 个进素材库", (long)added]);
        }
    } @catch (NSException *e) {}
}

static void LSBGMigrateOldCurrentHome(void) {
    @try {
        NSMutableDictionary *cur = [NSMutableDictionary dictionaryWithContentsOfFile:kPlistPath];
        if (!cur) cur = [NSMutableDictionary dictionary];
        if ([cur[@"homePath"] isKindOfClass:[NSString class]] && [cur[@"homePath"] length]) return;   // 已有
        NSDictionary *old = [NSDictionary dictionaryWithContentsOfFile:LSBGPreferencesPath(kOldPrefsID)];
        if (!old) return;
        NSString *mode = old[@"homeMode"];
        NSString *p = [mode isEqualToString:@"image"] ? old[@"homeImage"] : old[@"homePath"];
        if ([p isKindOfClass:[NSString class]] && p.length && [[NSFileManager defaultManager] fileExistsAtPath:p]) {
            [cur setObject:p forKey:@"homePath"];
            if (!cur[@"homeVolume"] && old[@"homeVolume"]) [cur setObject:old[@"homeVolume"] forKey:@"homeVolume"];
            [cur writeToFile:kPlistPath atomically:YES];
            LSBGDiagLine([NSString stringWithFormat:@"迁移旧桌面当前背景 %@", p.lastPathComponent]);
        }
    } @catch (NSException *e) {}
}

static BOOL LSBGIsMediaFileT(NSString *p) {
    if (![p isKindOfClass:[NSString class]] || !p.length) return NO;
    return [LSBGMediaExts() containsObject:p.pathExtension.lowercaseString];
}

// tweak 侧素材入库（与面板 LSBGLibraryAddExistingFile 同格式；按路径去重）
static void LSBGLibAddExistingT(NSString *path) {
    @try {
        if (!LSBGIsMediaFileT(path)) return;
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return;
        NSMutableDictionary *lib = [[NSDictionary dictionaryWithContentsOfFile:LSBG_LIB_FILE] mutableCopy];
        if (!lib) lib = [NSMutableDictionary dictionary];
        NSMutableArray *items = [lib[@"items"] isKindOfClass:[NSArray class]] ? [lib[@"items"] mutableCopy] : [NSMutableArray array];
        for (id it in items) {
            if ([it isKindOfClass:[NSDictionary class]] && [it[@"path"] isEqualToString:path]) return;   // 已在库中
        }
        NSString *ext  = path.pathExtension.lowercaseString;
        NSString *kind = ([ext isEqualToString:@"mp4"] || [ext isEqualToString:@"mov"] || [ext isEqualToString:@"m4v"]) ? @"video" : @"image";
        NSString *name = [path.lastPathComponent stringByDeletingPathExtension];
        [items addObject:@{@"id": [[NSUUID UUID] UUIDString],
                           @"name": name.length ? name : @"未命名",
                           @"kind": kind, @"path": path, @"date": LSBGNow()}];
        [lib setObject:items forKey:@"items"];
        [[NSFileManager defaultManager] createDirectoryAtPath:[LSBG_LIB_FILE stringByDeletingLastPathComponent]
                                  withIntermediateDirectories:YES attributes:nil error:nil];
        [lib writeToFile:LSBG_LIB_FILE atomically:YES];
    } @catch (NSException *e) {}
}

#pragma mark - 旧「锁屏背景通知」(com.hchdjej.lsmv 等) 收编：素材 + 各处当前背景
// 2.0.0 的翻车点：postinst 删了旧插件 dylib，但迁移没扫旧插件的偏好域和目录，
// 用户以前的卡片/按钮/锁屏背景等于丢了。2.0.1 补上：偏好域 + 目录双路扫描，
// 素材进素材库，各处「当前背景」只补空位、不覆盖用户新设的。

// 旧插件偏好域候选（作者 id + 常见命名；另外还会扫 Preferences 目录兜底）
static NSArray *LSBGOldNotifyDomains(void) {
    return @[@"com.hchdjej.lsmv", @"com.hchdjej.lsmvprefs", @"com.hchdjej.LockScreenBGNotify",
             @"LockScreenBGNotify", @"com.hchdjej.lsmvprefs", @"lsmv", @"LNB", @"com.hchdjej.lnb",
             @"com.hchdjej.LSMV"];
}

static NSString *LSBGOldPrefsFilePath(NSString *domain) {
    for (NSString *dir in LSBGPreferenceDirectories()) {
        NSString *c = [dir stringByAppendingPathComponent:[domain stringByAppendingPathExtension:@"plist"]];
        if ([[NSFileManager defaultManager] fileExistsAtPath:c]) return c;
    }
    return nil;
}

// 捞出某个偏好域里所有「值是媒体文件路径」的键值对（文件优先，CFPreferences 兜底）
static NSDictionary *LSBGOldDomainPaths(NSString *domain) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    @try {
        NSString *fp = LSBGOldPrefsFilePath(domain);
        if (fp) {
            NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:fp];
            for (NSString *k in d) {
                id v = d[k];
                if ([v isKindOfClass:[NSString class]] && LSBGIsMediaFileT(v)) out[k] = v;
            }
        }
    } @catch (NSException *e) {}
    @try {
        CFArrayRef keyList = CFPreferencesCopyKeyList((__bridge CFStringRef)domain,
                                                      kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        NSArray *keys = CFBridgingRelease(keyList);
        for (NSString *k in keys) {
            if (out[k]) continue;
            id v = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)k,
                                                               (__bridge CFStringRef)domain));
            if ([v isKindOfClass:[NSString class]] && LSBGIsMediaFileT(v)) out[k] = v;
        }
    } @catch (NSException *e) {}
    return out;
}

// 按键名（退化到所在文件夹名）猜这路径是哪处背景
static NSString *LSBGOldKeyLocation(NSString *hint) {
    if (![hint isKindOfClass:[NSString class]] || !hint.length) return nil;
    NSString *k = hint.lowercaseString;
    if ([k containsString:@"lock"] || [k containsString:@"锁屏"])  return @"lock";
    if ([k containsString:@"home"] || [k containsString:@"desktop"] || [k containsString:@"桌面"]) return @"home";
    if ([k containsString:@"clear"] || [k containsString:@"delete"] || [k containsString:@"清除"]) return @"clr";
    if ([k containsString:@"option"] || [k containsString:@"opt"] || [k containsString:@"选项"]) return @"opt";
    if ([k containsString:@"msg"] || [k containsString:@"message"] || [k containsString:@"card"] ||
        [k containsString:@"notif"] || [k containsString:@"通知"] || [k containsString:@"横幅"] ||
        [k containsString:@"banner"]) return @"msg";
    return nil;
}

static void LSBGMigrateOldNotify(void) {
    @try {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSMutableSet *domains = [NSMutableSet setWithArray:LSBGOldNotifyDomains()];

        // 扫 Preferences 目录，把疑似旧插件的域也拉进来（作者 id / 关键词命中）
        NSArray *prefsDirs = LSBGPreferenceDirectories();
        for (NSString *dir in prefsDirs) {
            for (NSString *f in [fm contentsOfDirectoryAtPath:dir error:nil]) {
                if (![f hasSuffix:@".plist"]) continue;
                NSString *dom = [f stringByDeletingPathExtension];
                NSString *low = dom.lowercaseString;
                if ([low isEqualToString:@"com.wxk.lockscreenbg"]) continue;
                if ([low containsString:@"hchdjej"] || [low containsString:@"lsmv"] ||
                    [low containsString:@"lnb"] || [low containsString:@"lockscreenbgnotify"] ||
                    [low containsString:@"lockscreennotify"]) [domains addObject:dom];
            }
        }

        // ① 偏好域：捞出旧「当前背景」路径 + 素材进库
        NSMutableDictionary *assign = [NSMutableDictionary dictionary];   // loc -> path（首个命中为准）
        NSInteger recovered = 0;
        for (NSString *dom in domains) {
            NSDictionary *paths = LSBGOldDomainPaths(dom);
            for (NSString *key in paths) {
                NSString *p = paths[key];
                if (![fm fileExistsAtPath:p]) continue;
                LSBGLibAddExistingT(p);
                recovered++;
                NSString *loc = LSBGOldKeyLocation(key);
                if (!loc) loc = LSBGOldKeyLocation(p.stringByDeletingLastPathComponent.lastPathComponent);
                if (loc && !assign[loc]) assign[loc] = p;
            }
        }

        // ② 目录扫描：偏好没捞到时，把旧插件素材目录里的文件收进素材库
        NSArray *roots  = @[@"/var/mobile/Documents", @"/var/mobile/Library"];
        NSArray *kw     = @[@"锁屏", @"背景", @"通知", @"壁纸",
                            @"lockscreen", @"lockbg", @"notify", @"lsmv", @"lnb", @"wallpaper", @"background"];
        for (NSString *root in roots) {
            for (NSString *sub in [fm contentsOfDirectoryAtPath:root error:nil]) {
                NSString *low = sub.lowercaseString;
                BOOL hit = NO;
                for (NSString *k in kw) if ([low containsString:k]) { hit = YES; break; }
                if (!hit) continue;
                NSString *dir = [root stringByAppendingPathComponent:sub];
                BOOL isDir = NO;
                if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) continue;
                NSDirectoryEnumerator *e = [fm enumeratorAtPath:dir];
                NSString *f;
                NSInteger n = 0;
                while ((f = [e nextObject])) {
                    if (n >= 40) break;
                    if ([f hasPrefix:@"."]) continue;
                    if (![LSBGMediaExts() containsObject:f.pathExtension.lowercaseString]) continue;
                    LSBGLibAddExistingT([dir stringByAppendingPathComponent:f]);
                    n++;
                }
            }
        }

        // ③ 各处当前背景：只补空位
        NSMutableDictionary *cur = [NSMutableDictionary dictionaryWithContentsOfFile:kPlistPath];
        if (!cur) cur = [NSMutableDictionary dictionary];
        BOOL changed = NO;
        for (NSString *loc in assign) {
            NSString *key = [loc stringByAppendingString:@"Path"];
            NSString *have = cur[key];
            if ([have isKindOfClass:[NSString class]] && have.length) continue;
            NSString *p = assign[loc];
            if (![fm fileExistsAtPath:p]) continue;
            [cur setObject:p forKey:key];
            changed = YES;
            LSBGDiagLine([NSString stringWithFormat:@"收编旧插件%@背景 %@", loc, p.lastPathComponent]);
        }
        if (changed) [cur writeToFile:kPlistPath atomically:YES];
        if (recovered > 0) {
            LSBGHB(@{@"migrated": @(recovered), @"lastStage": @"old-notify-migrated"});
            LSBGDiagLine([NSString stringWithFormat:@"收编旧插件素材/背景：偏好命中 %ld 处", (long)recovered]);
        }
    } @catch (NSException *e) {}
}

#pragma mark - 轮询 + 通知

static NSString *gLastTickCfgSig = nil;

static void LSBGTick(void) {
    @autoreleasepool {
        LSBGLoadConfig(NO);
        gTicks++;
        static NSTimeInterval lastHB = 0;
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        BOOL cfgChanged = gCfgSig && ![gCfgSig isEqualToString:gLastTickCfgSig];
        if (cfgChanged) gLastTickCfgSig = [gCfgSig copy];
        BOOL force = (now - lastHB >= 5.0);
        if (force) {
            lastHB = now;
            LSBGHB(@{@"ticks": @(gTicks),
                     @"winL": @(gWallWindow ? (double)gWallWindow.windowLevel : 0.0),
                     @"wpL": @(gProbeWpL), @"hsL": @(gProbeHsL),
                     @"wpCls": gProbeWpCls ?: @"-",
                     @"winHidden": @(gWallWindow ? gWallWindow.hidden : YES)});
        }

        // 2.5.2：先查背光（主动查询，不依赖会误触发的 hasBlankedScreen 通知）
        LSBGScreenDidBlank(!LSBGScreenIsOn());

        // 2.5.4：综合锁屏态——gLockActive（封面边沿，最早）|| isUILocked（兜底）。
        // 上锁时 gLockActive 先于 isUILocked 翻转，心跳据此立即挂载播放，治「显示慢半拍」；
        // 解锁时两者都早 NO，音频会话等立即停，无残留。
        BOOL locked = LSBGLockState(LSBGIsLocked());
        static BOOL lastLocked = NO;
        BOOL lockChanged = (locked != lastLocked);
        lastLocked = locked;

        // Heavy lock-host rediscovery is a fallback only; lifecycle/layout hooks
        // and preference notifications apply changes immediately.
        static NSTimeInterval lastLockApply = 0;
        if (cfgChanged || lockChanged || now - lastLockApply >= 0.75) {
            lastLockApply = now;
            LSBGApplyLock(locked);
        }

        // ①-diag 2.4.0：锁屏态 dump iOS 16.5 真实视图树（每 3s，写 diag.plist）
        if (locked) LSBGRunIOS16Diag();

        // Layout hooks and direct preference notifications cover normal updates; this
        // lower-frequency pass is only a fallback for system-created/reused cells.
        if (cfgChanged || lockChanged || now - gLastCardWalk >= 2.0) {
            gLastCardWalk = now;
            LSBGRefreshCards();
        }

        // Scene lifecycle and preference notifications apply immediately; keep the
        // expensive Home visibility/window probe as a modest fallback.
        static NSTimeInterval lastHomeApply = 0;
        if (cfgChanged || lockChanged || now - lastHomeApply >= 0.6) {
            lastHomeApply = now;
            LSBGApplyHome(force);
        }
        // Control Center must be checked more often to tear down during dismissal.
        LSBGApplyControlCenter();

        // ③b 壁纸层级探针：即使被盖住也每 2s 刷一次（否则诊断里 wpL/hsL 永远是 0，没法排查）
        static NSTimeInterval lastProbe = 0;
        if (now - lastProbe >= 2.0) { lastProbe = now; LSBGProbeWallpaperLevel(NULL, NULL, NULL, NULL); }

        // Audio/visibility reconciliation is immediate on transitions and coalesced otherwise.
        static NSTimeInterval lastAudioReconcile = 0;
        if (cfgChanged || lockChanged || now - lastAudioReconcile >= 0.45) {
            lastAudioReconcile = now;
            LSBGReconcileAudio(locked);
        }

        // ⑤ 钩子补装（类可能是懒加载的）
        static NSTimeInterval lastArm = 0;
        if (now - lastArm >= 2.0) { lastArm = now; LSBGArmAll(); }

        // ⑥ 挂钩状态心跳（诊断：类+方法 hook 装上没有、卡片类注册了几个）
        if (force) {
            NSMutableArray *hs = [NSMutableArray array];
            for (int i = 0; i < gHookCount; i++)
                [hs addObject:[NSString stringWithFormat:@"%@/%@",
                               NSStringFromClass(gHooks[i].cls), NSStringFromSelector(gHooks[i].sel)]];
            NSString *hookSig = [NSString stringWithFormat:@"n=%d btn=%d platter=%d csvc=%d [%@]",
                                 gHookCount, gBtnHooked ? 1 : 0,
                                 gPlatterClass ? 1 : 0, gCSVCClass ? 1 : 0,
                                 [hs componentsJoinedByString:@","]];
            static NSString *lastHookSig = nil;
            if (![lastHookSig isEqualToString:hookSig]) {
                lastHookSig = [hookSig copy];
                LSBGHB(@{@"hooks": hookSig});
            }
        }
    }
}

// 2.5.2：屏幕是否点亮——查 SBBacklightController 实时状态。
// ★ 2.5.1 教训：hasBlankedScreen 通知在 iOS16.5 上「锁屏瞬间」就发，误判为黑屏导致素材黑屏无声。
// 这里改为主动查询背光，且查不到一律返回 YES（当亮屏）——宁可漏停声音，绝不误停素材。
static BOOL LSBGScreenIsOn(void) {
    @try {
        Class cls = objc_getClass("SBBacklightController");
        if (!cls) return YES;
        id inst = ((id(*)(Class, SEL))objc_msgSend)(cls, @selector(sharedInstance));
        if (!inst) return YES;
        SEL cands[] = { @selector(isScreenOn), @selector(screenIsOn), @selector(backlightIsOn) };
        for (int i = 0; i < 3; i++) {
            if ([inst respondsToSelector:cands[i]])
                return ((BOOL(*)(id, SEL))objc_msgSend)(inst, cands[i]);
        }
    } @catch (NSException *e) {}
    return YES;   // 查不到 = 亮屏，保证素材永远正常显示
}

// 屏幕熄灭/点亮状态切换时才动作（心跳每 0.3s 调用，状态没变直接返回）
static void LSBGScreenDidBlank(BOOL blanked) {
    if (blanked == gScreenBlanked) return;
    gScreenBlanked = blanked;
    @try {
        if (blanked) {
            // 真·屏幕熄灭：停掉锁屏背景画面+声音、杀音频会话
            if ([gLockView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gLockView setActive:NO];
            if ([gWallView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gWallView setActive:NO];
            LSBGKillAudioSession();
        } else {
            // 点亮：恢复锁屏背景播放。2.5.3 加 gLockCoverMounted 复核——
            // 黑屏期间若已解锁摘除了素材，点亮时不能对着游离实例误播（残留声音）。
            if (LSBGLockState(LSBGIsLocked()) && gLockCoverMounted && gLockView.superview &&
                [gLockView isKindOfClass:[LSBGVideoView class]])
                [(LSBGVideoView *)gLockView setActive:YES];
        }
    } @catch (NSException *e) {}
    LSBGHB(@{@"lastStage": blanked ? @"screen-blanked" : @"screen-unblanked", @"hbAt": LSBGNow()});
}

static void LSBGStartNotifyWatch(void) {
    @try {
        int token = 0;
        notify_register_dispatch(kChangedNotify, &token, dispatch_get_main_queue(), ^(int t) {
            LSBGLoadConfig(YES);
            gLastTickCfgSig = nil;   // 强制下跳全刷
            LSBGRefreshCards();
            LSBGApplyLock(LSBGLockState(LSBGIsLocked()));
            LSBGApplyHome(NO);
            LSBGApplyControlCenter();
            LSBGReconcileAudio(LSBGLockState(LSBGIsLocked()));
            LSBGHB(@{@"notifyAt": LSBGNow()});
        });
        int rtoken = 0;
        notify_register_dispatch(kRebuildNotify, &rtoken, dispatch_get_main_queue(), ^(int t) {
            @try {
                // 先暂停并销毁 display link，再移除视图；不能依赖 dealloc 打破循环引用。
                if ([gWallView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gWallView setActive:NO];
                if ([gLockView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gLockView setActive:NO];
                if ([gCCView isKindOfClass:[LSBGVideoView class]]) [(LSBGVideoView *)gCCView setActive:NO];
                [gCCView removeFromSuperview];
                gCCView = nil;
                gCCContainer = nil;
                gCCCurPath = nil;
                gCCVisible = NO;
                if (gWallWindow) {
                    gWallWindow.hidden = YES;
                    [gWallView removeFromSuperview];
                }
                gWallWindow = nil;
                gWallView   = nil;
                gCurPath    = nil;
                gProbeFails = 0;
                // 锁屏背景也拆（宿主可能已经变了）
                if (gLockView && gLockView.superview) [gLockView removeFromSuperview];
                gLockView = nil;
                gLockCurPath = nil;
                LSBGLoadConfig(YES);
                LSBGApplyLock(LSBGLockState(LSBGIsLocked()));
                LSBGApplyHome(NO);
                LSBGApplyControlCenter();
                LSBGReconcileAudio(LSBGLockState(LSBGIsLocked()));
                LSBGHB(@{@"lastStage": @"rebuilt", @"rebuiltAt": LSBGNow(), @"ticks": @(gTicks)});
            } @catch (NSException *e) {}
        });
    } @catch (NSException *e) {}
}

#pragma mark - 入口

%ctor {
    @autoreleasepool {
        @try {
            // 仅 SpringBoard：不在控制中心扩展或任何其他进程安装钩子。
            if (![[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.springboard"]) return;
            gJBRoot = LSBGDetectJBRoot();
            kPlistPath = LSBGPreferencesPath(kPrefsID);
            [[NSFileManager defaultManager] createDirectoryAtPath:kFolder
                                      withIntermediateDirectories:YES attributes:nil error:nil];
            [[NSFileManager defaultManager] createDirectoryAtPath:LSBG_MEDIA_LIB_DIR
                                      withIntermediateDirectories:YES attributes:nil error:nil];

            // 老用户无缝升级：旧素材进素材库 + 旧「当前桌面背景」收编
            LSBGMigrateOldMedia();
            LSBGMigrateOldCurrentHome();
            LSBGMigrateOldNotify();   // 2.0.1：收编旧「锁屏背景通知」(lsmv) 的素材与各处当前背景

            @try {
                [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryAmbient
                                                 withOptions:AVAudioSessionCategoryOptionMixWithOthers
                                                       error:nil];
            } @catch (NSException *e) {}

            LSBGHB(@{@"loadedAt": LSBGNow(), @"version": kVersion, @"lastStage": @"ctor",
                     @"ccStage": @"dynamic-CCUI-container-detection"});
            LSBGLoadConfig(YES);
            gLastTickCfgSig = [gCfgSig copy];
            LSBGStartNotifyWatch();

            NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
            NSOperationQueue *mq = [NSOperationQueue mainQueue];
            [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:mq
                         usingBlock:^(NSNotification *n) { gSBLifecycleInactive = YES; }];
            [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:mq
                         usingBlock:^(NSNotification *n) { gSBLifecycleInactive = YES; }];
            [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:mq
                         usingBlock:^(NSNotification *n) { gSBLifecycleInactive = NO; }];

            [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionInterruptionNotification
                                                             object:[AVAudioSession sharedInstance]
                                                              queue:mq
                                                         usingBlock:^(NSNotification *note) {
                @try {
                    NSDictionary *info = note.userInfo ?: @{};
                    NSInteger type = [info[AVAudioSessionInterruptionTypeKey] integerValue];
                    if (type == AVAudioSessionInterruptionTypeBegan) {
                        gInterrupted = YES;
                        LSBGKillAudioSession();
                        LSBGHB(@{@"lastStage": @"audio-interrupted"});
                    } else if (type == AVAudioSessionInterruptionTypeEnded) {
                        gInterrupted = NO;
                        LSBGHB(@{@"lastStage": @"interrupt-end"});
                    }
                } @catch (NSException *e) {}
            }];

            // GCD 主队列定时器（NSTimer 挂错 run loop 会永不触发——DesktopWallpaper 2.3.6 的教训）
            gPollTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(gPollTimer, DISPATCH_TIME_NOW,
                                      (int64_t)(0.3 * NSEC_PER_SEC), (int64_t)(0.05 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gPollTimer, ^{ LSBGTick(); });
            dispatch_resume(gPollTimer);

            // 防安全模式：%ctor 时 SpringBoard 窗口体系未就绪，延后到 1.5s 做首次挂钩与应用
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                @try {
                    LSBGArmAll();
                    LSBGLoadConfig(YES);
                    LSBGApplyLock(LSBGLockState(LSBGIsLocked()));
                    LSBGRefreshCards();
                    LSBGApplyHome(NO);
                    LSBGApplyControlCenter();
                    LSBGReconcileAudio(LSBGLockState(LSBGIsLocked()));
                } @catch (NSException *e) {}
            });
        } @catch (NSException *e) {
            LSBGHB(@{@"lastError": [e reason] ?: @"ctor-exception", @"lastStage": @"ctor-exception"});
        }
    }
}
