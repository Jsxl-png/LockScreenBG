// LSBGDiagnosticController.m — 一键诊断页（各层问题一眼看出）
#import "LSBGCommon.h"
#import <dlfcn.h>

@interface LSBGDiagnosticController : LSBGBaseListController
@property (nonatomic, strong) NSArray *results; // @[@{@"t":title, @"ok":@(BOOL), @"d":detail}]
@end

@implementation LSBGDiagnosticController

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *s = [NSMutableArray array];
        [s addObject:[self lsbgGroup:@"一键诊断"
            footer:@"逐项检查 运行版本 / 冲突残留 / 构建 / 注入 / 素材 各层。✅=正常，❌=问题层。把本页截图发给开发者即可精准定位。"]];
        [s addObject:[self lsbgButton:@"重新检测" action:@selector(lsbgRun:)]];
        [s addObject:[self lsbgButton:@"重建背景窗口（背景不显示时点这里）" action:@selector(lsbgRebuild:)]];
        [s addObject:[self lsbgButton:@"导出诊断日志到剪贴板" action:@selector(lsbgCopyDiag:)]];

        if (self.results.count) {
            for (NSDictionary *r in self.results) {
                NSString *mark = [r[@"ok"] boolValue] ? @"✅  " : @"❌  ";
                [s addObject:[self lsbgGroup:[mark stringByAppendingString:r[@"t"]] footer:r[@"d"]]];
            }
        } else {
            [s addObject:[self lsbgGroup:@"点「重新检测」开始" footer:nil]];
        }
        _specifiers = s;
    }
    return _specifiers;
}

- (void)lsbgRun:(id)sender {
    self.results = [self lsbgDiagnose];
    _specifiers = nil;
    [self reloadSpecifiers];
}

- (void)lsbgRebuild:(id)sender {
    [[self class] lsbgNotifyRebuild];
    LSBGToastShow(@"已通知重建背景，回桌面/锁屏看看");
}

- (void)lsbgCopyDiag:(id)sender {
    NSDictionary *hb = [NSDictionary dictionaryWithContentsOfFile:LSBG_DIAG_FILE];
    NSString *pkgVer = [[NSBundle bundleForClass:[self class]] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
    NSMutableString *s = [NSMutableString stringWithFormat:@"LockScreenBG %@ 诊断 %@\n", pkgVer, [NSDate date]];
    if (hb) for (NSString *k in hb) [s appendFormat:@"%@ = %@\n", k, hb[k]];
    else [s appendString:@"(读不到 diag.plist——刚装完没注销时属正常，先 respring 再检测)"];
    [[UIPasteboard generalPasteboard] setString:s];
    LSBGToastShow(@"诊断日志已复制，直接粘贴发我即可");
}

#pragma mark - 诊断实现

- (NSArray *)lsbgDiagnose {
    NSMutableArray *r = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *hb = [NSDictionary dictionaryWithContentsOfFile:LSBG_DIAG_FILE];

    // 0 运行版本
    NSString *pkgVer = [[NSBundle bundleForClass:[self class]] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
    NSString *runVer = [hb[@"version"] isKindOfClass:[NSString class]] ? hb[@"version"] : nil;
    NSString *d0; BOOL ok0 = NO;
    if (!runVer) {
        d0 = [NSString stringWithFormat:@"读不到设备实跑版本（diag.plist 无 version）。本包版本 %@。刚装完没注销时属正常，先 respring 再检测。", pkgVer];
    } else if ([self lsbgCompareVersion:runVer with:pkgVer] != NSOrderedAscending) {
        ok0 = YES;
        d0 = [NSString stringWithFormat:@"本包 %@ = 设备实跑 %@，新代码已生效。", pkgVer, runVer];
    } else {
        d0 = [NSString stringWithFormat:@"本包 %@，但设备实跑 %@——装的新包没生效！装完等自动注销（或手动 respring），再回本页检测。", pkgVer, runVer];
    }
    [r addObject:@{@"t":@"0. 运行版本（新代码是否生效）", @"ok":@(ok0), @"d": d0}];

    // 1 tweak 文件存在
    BOOL e1 = [fm fileExistsAtPath:LSBG_DYLIB_PATH];
    [r addObject:@{@"t":@"1. tweak 文件存在", @"ok":@(e1),
                   @"d": e1 ? LSBG_DYLIB_PATH : @"未找到 dylib，可能没装上或路径错"}];

    // 2 无冲突旧插件（多个插件同时改通知背景/桌面壁纸会互相打架）
    NSString *dlDir = [LSBG_DYLIB_PATH stringByDeletingLastPathComponent];
    NSArray *allFiles = [fm contentsOfDirectoryAtPath:dlDir error:nil];
    NSMutableArray *dylibs = [NSMutableArray array];
    for (NSString *n in allFiles) if ([n hasSuffix:@".dylib"]) [dylibs addObject:n];
    NSArray *conflicts = @[@"VideoBackground.dylib", @"LockNCBackground.dylib", @"LockBGCollection.dylib",
                           @"HomeWallpaper.dylib", @"DesktopWallpaper.dylib",
                           @"LockScreenBGNotify.dylib", @"LSMV.dylib", @"LNB.dylib"];
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *c in conflicts) if ([fm fileExistsAtPath:[dlDir stringByAppendingPathComponent:c]]) [found addObject:c];
    BOOL e2 = found.count == 0;
    NSString *d2 = e2
        ? [NSString stringWithFormat:@"无冲突。已装注入插件 %lu 个：%@", (unsigned long)dylibs.count, [dylibs componentsJoinedByString:@", "]]
        : [NSString stringWithFormat:@"发现冲突插件：%@——它们会同时改背景互相打架。去 Sileo→已安装→卸载对应插件（装本包时应已自动清理文件），再 respring。", [found componentsJoinedByString:@", "]];
    [r addObject:@{@"t":@"2. 无冲突旧插件", @"ok":@(e2), @"d": d2}];

    // 3 注入目标 = SpringBoard
    NSString *d3 = nil; BOOL e3 = NO;
    NSDictionary *fpl = [NSDictionary dictionaryWithContentsOfFile:LSBG_FILTER_PLIST];
    if (fpl) {
        NSArray *bundles = fpl[@"Filter"][@"Bundles"] ?: fpl[@"Bundles"];
        NSMutableArray *hit = [NSMutableArray array];
        for (id b in bundles) if ([[b description].lowercaseString containsString:@"springboard"]) [hit addObject:[b description]];
        e3 = hit.count > 0;
        d3 = e3 ? [NSString stringWithFormat:@"filter 正确：Bundles = [%@]", [bundles componentsJoinedByString:@", "]]
                : [NSString stringWithFormat:@"plist 里没写 springboard：%@", fpl];
    } else {
        NSString *raw = [NSString stringWithContentsOfFile:LSBG_FILTER_PLIST encoding:NSUTF8StringEncoding error:nil];
        e3 = (raw.length > 0 && [raw.lowercaseString containsString:@"springboard"]);
        d3 = raw.length ? (e3 ? @"filter 正确（含 springboard）" : @"filter 里没有 springboard") : @"缺少 filter plist";
    }
    [r addObject:@{@"t":@"3. 注入目标 = SpringBoard", @"ok":@(e3), @"d": d3}];

    // 4 dylib 含 arm64e 切片
    NSString *d4 = nil;
    BOOL e4 = [self lsbgHasArm64e:LSBG_DYLIB_PATH detail:&d4];
    [r addObject:@{@"t":@"4. dylib 含 arm64e 切片", @"ok":@(e4),
                   @"d": e4 ? [NSString stringWithFormat:@"架构 OK（%@）", d4 ?: @""]
                            : [NSString stringWithFormat:@"未找到 arm64e 切片：%@", d4 ?: @""]}];

    // 5 构建层：本进程能否加载该 dylib
    NSString *dlerr = nil;
    BOOL e5 = [self lsbgPreflight:LSBG_DYLIB_PATH err:&dlerr];
    [r addObject:@{@"t":@"5. dylib 可被加载（构建层）", @"ok":@(e5),
                   @"d": e5 ? @"本机 arm64e 进程可加载，构建 OK" : (dlerr ?: @"dlopen_preflight 失败")}];

    // 6 共享目录可写（用独立测试文件，绝不动 diag.plist）
    NSString *probe = [LSBG_MEDIA_ROOT stringByAppendingPathComponent:@"写测试.txt"];
    BOOL e6 = [@"ok" writeToFile:probe atomically:YES encoding:NSUTF8StringEncoding error:nil];
    if (e6) [fm removeItemAtPath:probe error:nil];
    [r addObject:@{@"t":@"6. 共享目录可写", @"ok":@(e6),
                   @"d": e6 ? LSBG_MEDIA_ROOT : @"目录不可写"}];

    // 7 素材库目录可写
    BOOL e7 = [fm createDirectoryAtPath:LSBG_MEDIA_LIB_DIR withIntermediateDirectories:YES attributes:nil error:nil];
    [r addObject:@{@"t":@"7. 素材库目录可写", @"ok":@(e7), @"d": e7 ? LSBG_MEDIA_LIB_DIR : @"无法创建素材库目录"}];

    // 8 仅检查已启用场景；关闭场景不要求预选素材。
    NSArray *locs = @[LSBG_LOC_MSG, LSBG_LOC_OPT, LSBG_LOC_CLR, LSBG_LOC_LOCK, LSBG_LOC_HOME, LSBG_LOC_CC];
    NSMutableArray *miss = [NSMutableArray array];
    NSMutableArray *okDesc = [NSMutableArray array];
    for (NSString *loc in locs) {
        if (![LSBGGetPref(LSBGLocationKey(loc, @"Enabled")) boolValue]) continue;
        NSString *cur = LSBGLocationCurrentPath(loc);
        BOOL ok = ([cur isKindOfClass:[NSString class]] && cur.length && [fm fileExistsAtPath:cur]);
        if (ok) [okDesc addObject:[NSString stringWithFormat:@"%@✓", LSBGLocationName(loc)]];
        else [miss addObject:LSBGLocationName(loc)];
    }
    BOOL e8 = miss.count == 0;
    [r addObject:@{@"t":@"8. 已启用场景的素材（共六场景）", @"ok":@(e8),
                   @"d": e8 ? (okDesc.count ? [okDesc componentsJoinedByString:@" "] : @"所有场景均关闭，无需预选素材。")
                            : [NSString stringWithFormat:@"未选素材：%@——回设置主页对应位置点「切换素材」。", [miss componentsJoinedByString:@"、"]]}];

    // 9 插件运行状态
    NSString *d9; BOOL ok9 = NO;
    NSString *stage = [hb[@"lastStage"] isKindOfClass:[NSString class]] ? hb[@"lastStage"] : nil;
    if (![hb[@"loadedAt"] length] && ![hb[@"updatedAt"] length]) {
        d9 = @"没读到插件心跳：刚装完没注销时正常。先 respring 一次，再点「重新检测」。";
    } else {
        ok9 = YES;
        if ([stage isEqualToString:@"home-applied"]) d9 = @"插件正常运行，桌面背景已挂载！";
        else if ([stage hasPrefix:@"home-disabled"]) d9 = @"插件正常运行，桌面背景开关是「关」的。";
        else if ([stage hasPrefix:@"home-waiting-media"]) d9 = @"插件正常运行，桌面背景还没选素材。";
        else d9 = [NSString stringWithFormat:@"插件正常运行（阶段：%@）", stage ?: @"(无)"];
        if ([hb[@"lockStage"] length]) d9 = [d9 stringByAppendingFormat:@"\n锁屏背景：%@", hb[@"lockStage"]];
        id lockOp = hb[@"lockOpacity"];
        if ([lockOp respondsToSelector:@selector(floatValue)]) {
            float lo = [lockOp floatValue];
            d9 = [d9 stringByAppendingFormat:@"\n锁屏不透明度：%.0f%%", lo * 100.0f];
            if (lo < 0.15f) {
                ok9 = NO;
                d9 = [d9 stringByAppendingString:@" ← 过低！叠加系统壁纸等于看不见，这就是「没反应」——回设置主页把「背景不透明度」拖到 100%"];
            }
        }
        if ([hb[@"cardStage"] length]) d9 = [d9 stringByAppendingFormat:@"\n通知卡片：%@", hb[@"cardStage"]];
        if ([hb[@"hooks"] length]) d9 = [d9 stringByAppendingFormat:@"\n运行时挂钩：%@", hb[@"hooks"]];
        if ([hb[@"migrated"] respondsToSelector:@selector(stringValue)])
            d9 = [d9 stringByAppendingFormat:@"\n旧插件收编：偏好命中 %@ 处（装 2.0.1 后自动恢复以前的背景）", [hb[@"migrated"] stringValue]];
    }
    if ([hb[@"updatedAt"] length]) d9 = [d9 stringByAppendingFormat:@"\n最后心跳：%@", hb[@"updatedAt"]];
    if ([hb[@"homeRunState"] length]) d9 = [d9 stringByAppendingFormat:@"\n桌面运行状态：%@", hb[@"homeRunState"]];
    id ticksV = hb[@"ticks"];
    if ([ticksV respondsToSelector:@selector(stringValue)])
        d9 = [d9 stringByAppendingFormat:@"\n轮询跳数 ticks=%@（等 5s 再点「重新检测」应变大，证明轮询活着）", [ticksV stringValue]];
    id winLV = hb[@"winL"], wpLV = hb[@"wpL"], hsLV = hb[@"hsL"];
    if ([winLV respondsToSelector:@selector(stringValue)] && [wpLV respondsToSelector:@selector(stringValue)])
        d9 = [d9 stringByAppendingFormat:@"\n窗口层级：我方 winL=%@，系统壁纸 wpL=%@（%@），主屏 hsL=%@——我方应夹在壁纸与主屏之间",
              [winLV stringValue], [wpLV stringValue],
              [hb[@"wpCls"] isKindOfClass:[NSString class]] ? hb[@"wpCls"] : @"?",
              [hsLV respondsToSelector:@selector(stringValue)] ? [hsLV stringValue] : @"?"];
    if ([hb[@"hbAt"] length]) d9 = [d9 stringByAppendingFormat:@"\n全量心跳：%@", hb[@"hbAt"]];
    if ([hb[@"media"] length]) d9 = [d9 stringByAppendingFormat:@"\n桌面当前素材：%@", hb[@"media"]];
    if ([hb[@"config"] length]) d9 = [d9 stringByAppendingFormat:@"\n配置：%@", hb[@"config"]];
    if ([hb[@"windows"] length]) d9 = [d9 stringByAppendingFormat:@"\n窗口清单：%@", hb[@"windows"]];
    if ([hb[@"lastError"] length]) d9 = [d9 stringByAppendingFormat:@"\n最后异常：%@", hb[@"lastError"]];
    [r addObject:@{@"t":@"9. 插件运行状态", @"ok":@(ok9), @"d": d9}];

    return r;
}

- (NSComparisonResult)lsbgCompareVersion:(NSString *)a with:(NSString *)b {
    if (![a isKindOfClass:[NSString class]] || ![b isKindOfClass:[NSString class]]) return NSOrderedSame;
    NSArray *aa = [a componentsSeparatedByString:@"."];
    NSArray *bb = [b componentsSeparatedByString:@"."];
    for (NSInteger i = 0; i < MAX(aa.count, bb.count); i++) {
        NSInteger x = i < aa.count ? [aa[i] integerValue] : 0;
        NSInteger y = i < bb.count ? [bb[i] integerValue] : 0;
        if (x != y) return x < y ? NSOrderedAscending : NSOrderedDescending;
    }
    return NSOrderedSame;
}

- (BOOL)lsbgHasArm64e:(NSString *)path detail:(NSString **)detail {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (d.length < 8) { if (detail) *detail = @"文件太小"; return NO; }
    const uint8_t *b = (const uint8_t *)d.bytes;
    uint32_t magic = ((uint32_t)b[0]<<24)|((uint32_t)b[1]<<16)|((uint32_t)b[2]<<8)|b[3];
    if (magic == 0xfeedfacf) {
        uint32_t cput = ((uint32_t)b[4]<<24)|((uint32_t)b[5]<<16)|((uint32_t)b[6]<<8)|b[7];
        uint32_t csub = ((uint32_t)b[8]<<24)|((uint32_t)b[9]<<16)|((uint32_t)b[10]<<8)|b[11];
        NSString *info = [NSString stringWithFormat:@"单架构 cputype=0x%x cpusubtype=0x%x", cput, csub];
        if (detail) *detail = info;
        return (cput == 0x0100000Cu && (csub & 0x00FFFFFFu) == 2u);
    }
    if (magic != 0xcafebabe) { if (detail) *detail = [NSString stringWithFormat:@"非 fat（magic=0x%x）", magic]; return NO; }
    uint32_t n = ((uint32_t)b[4]<<24)|((uint32_t)b[5]<<16)|((uint32_t)b[6]<<8)|b[7];
    NSMutableArray *list = [NSMutableArray array];
    BOOL found = NO;
    for (uint32_t i = 0; i < n; i++) {
        size_t off = 8 + (size_t)i * 20;
        if (off + 12 > d.length) break;
        uint32_t cput = ((uint32_t)b[off]<<24)|((uint32_t)b[off+1]<<16)|((uint32_t)b[off+2]<<8)|b[off+3];
        uint32_t csub = ((uint32_t)b[off+4]<<24)|((uint32_t)b[off+5]<<16)|((uint32_t)b[off+6]<<8)|b[off+7];
        uint32_t sub  = csub & 0x00FFFFFFu;
        NSString *name = (cput == 0x0100000Cu) ? (sub == 2u ? @"arm64e" : @"arm64") : [NSString stringWithFormat:@"type0x%x", cput];
        [list addObject:[NSString stringWithFormat:@"%@(sub=0x%x)", name, csub]];
        if (cput == 0x0100000Cu && sub == 2u) found = YES;
    }
    if (detail) *detail = [list componentsJoinedByString:@" + "];
    return found;
}

- (BOOL)lsbgPreflight:(NSString *)path err:(NSString **)err {
    int ok = dlopen_preflight([path fileSystemRepresentation]);
    if (ok != 1) {
        const char *e = dlerror();
        if (err) *err = e ? [NSString stringWithUTF8String:e] : @"dlopen_preflight 返回失败";
        return NO;
    }
    return YES;
}

@end
