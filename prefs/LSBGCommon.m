// LSBGCommon.m — 偏好面板公共基类、素材库、相册选择器与小组件
#import "LSBGCommon.h"
#import <PhotosUI/PhotosUI.h>
#import <notify.h>
#import <objc/runtime.h>
#import <math.h>

@class LSBGPickerRunner;

NSString *const LSBG_LOC_MSG  = @"msg";
NSString *const LSBG_LOC_OPT  = @"opt";
NSString *const LSBG_LOC_CLR  = @"clr";
NSString *const LSBG_LOC_LOCK = @"lock";
NSString *const LSBG_LOC_HOME = @"home";
NSString *const LSBG_LOC_CC   = @"cc";

static NSUserDefaults *LSBGDefaults(void) {
    static NSUserDefaults *d = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ d = [[NSUserDefaults alloc] initWithSuiteName:LSBG_PREFS_DOMAIN]; });
    return d;
}

static LSBGPickerRunner *gPickerRunner = nil;

id LSBGGetPref(NSString *key) {
    if (!key.length) return nil;
    return [LSBGDefaults() objectForKey:key];
}

void LSBGSetPref(NSString *key, id value) {
    if (!key.length) return;
    if (value == nil) [LSBGDefaults() removeObjectForKey:key];
    else [LSBGDefaults() setObject:value forKey:key];
    [LSBGDefaults() synchronize];
}

#pragma mark - 位置键

NSString *LSBGLocationKey(NSString *loc, NSString *suffix) {
    return [NSString stringWithFormat:@"%@%@", loc, suffix];
}

NSString *LSBGLocationCurrentPath(NSString *loc) {
    id v = LSBGGetPref(LSBGLocationKey(loc, @"Path"));
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

void LSBGSetLocationPath(NSString *loc, NSString *path) {
    LSBGSetPref(LSBGLocationKey(loc, @"Path"), path);
}

NSString *LSBGLocationVolumeKey(NSString *loc) {
    return LSBGLocationKey(loc, @"Volume");
}

float LSBGLocationVolume(NSString *loc) {
    id value = LSBGGetPref(LSBGLocationVolumeKey(loc));
    if (![value respondsToSelector:@selector(floatValue)]) return 0.5f;
    float volume = [value floatValue];
    if (!isfinite(volume)) return 0.5f;
    return fminf(1.0f, fmaxf(0.0f, volume));
}

void LSBGSetLocationVolume(NSString *loc, float volume) {
    if (!isfinite(volume)) volume = 0.5f;
    LSBGSetPref(LSBGLocationVolumeKey(loc), @(fminf(1.0f, fmaxf(0.0f, volume))));
}

NSString *LSBGLocationName(NSString *loc) {
    if ([loc isEqualToString:LSBG_LOC_MSG])  return @"消息背景";
    if ([loc isEqualToString:LSBG_LOC_OPT])  return @"选项按钮背景";
    if ([loc isEqualToString:LSBG_LOC_CLR])  return @"清除按钮背景";
    if ([loc isEqualToString:LSBG_LOC_LOCK]) return @"锁屏整体背景";
    if ([loc isEqualToString:LSBG_LOC_HOME]) return @"桌面背景";
    if ([loc isEqualToString:LSBG_LOC_CC])   return @"控制中心背景";
    return @"背景";
}

NSString *LSBGLocationDesc(NSString *loc) {
    @try {
        NSString *cur = LSBGLocationCurrentPath(loc);
        if (![cur isKindOfClass:[NSString class]] || !cur.length) return @"尚未选择素材";
        NSString *name = cur.lastPathComponent;
        NSString *kind = ([cur.pathExtension.lowercaseString isEqualToString:@"mp4"] ||
                          [cur.pathExtension.lowercaseString isEqualToString:@"mov"] ||
                          [cur.pathExtension.lowercaseString isEqualToString:@"m4v"]) ? @"video" : @"image";
        for (NSDictionary *it in LSBGLibraryItems()) {
            if ([it[@"path"] isEqualToString:cur]) { name = it[@"name"]; kind = it[@"kind"]; break; }
        }
        NSDictionary *fake = @{@"kind": kind, @"path": cur, @"date": @""};
        return [NSString stringWithFormat:@"%@（%@）", name, LSBGItemDesc(fake)];
    } @catch (NSException *e) { return @"尚未选择素材"; }
}

#pragma mark - 素材库

static NSString *LSBGNowString(void) {
    static NSDateFormatter *f = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [[NSDateFormatter alloc] init];
        f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    });
    return [f stringFromDate:[NSDate date]];
}

NSString *LSBGFormatSize(long long bytes) {
    if (bytes < 0) return @"?";
    if (bytes < 1024) return [NSString stringWithFormat:@"%lld B", bytes];
    if (bytes < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", bytes / 1024.0];
    if (bytes < 1024LL * 1024 * 1024) return [NSString stringWithFormat:@"%.1f MB", bytes / 1024.0 / 1024.0];
    return [NSString stringWithFormat:@"%.2f GB", bytes / 1024.0 / 1024.0 / 1024.0];
}

NSArray *LSBGLibraryItems(void) {
    @try {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:LSBG_LIB_FILE];
        NSArray *items = d[@"items"];
        if ([items isKindOfClass:[NSArray class]]) {
            NSFileManager *fm = [NSFileManager defaultManager];
            NSMutableArray *alive = [NSMutableArray array];
            for (NSDictionary *it in items) {
                if (![it isKindOfClass:[NSDictionary class]]) continue;
                NSString *p = it[@"path"];
                if ([p isKindOfClass:[NSString class]] && p.length && [fm fileExistsAtPath:p]) [alive addObject:it];
            }
            [alive sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                return [b[@"date"] ?: @"" compare:a[@"date"] ?: @""];
            }];
            if (alive.count != items.count) LSBGLibrarySave(alive);
            return alive;
        }
    } @catch (NSException *e) {}
    return @[];
}

void LSBGLibrarySave(NSArray *items) {
    @try {
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithContentsOfFile:LSBG_LIB_FILE];
        if (!d) d = [NSMutableDictionary dictionary];
        [d setObject:items ?: @[] forKey:@"items"];
        [d writeToFile:LSBG_LIB_FILE atomically:YES];
    } @catch (NSException *e) {}
}

NSDictionary *LSBGLibraryItem(NSString *itemID) {
    if (!itemID.length) return nil;
    for (NSDictionary *it in LSBGLibraryItems()) {
        if ([it[@"id"] isEqualToString:itemID]) return it;
    }
    return nil;
}

NSString *LSBGLibraryAddFile(NSString *srcPath, NSString *kind) {
    @try {
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:LSBG_MEDIA_LIB_DIR withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *ext = srcPath.pathExtension.lowercaseString;
        if (!ext.length) ext = [kind isEqualToString:@"image"] ? @"jpg" : @"mp4";
        NSString *itemID = [[NSUUID UUID] UUIDString];
        NSString *dest = [LSBG_MEDIA_LIB_DIR stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.%@", itemID, ext]];
        [fm removeItemAtPath:dest error:nil];
        NSError *e = nil;
        if (![fm moveItemAtPath:srcPath toPath:dest error:&e]) return nil;
        NSString *name = [srcPath.lastPathComponent stringByDeletingPathExtension];
        if ([name hasPrefix:@".import-"]) name = @"新素材";
        NSDictionary *item = @{@"id": itemID, @"name": name.length ? name : @"未命名",
                               @"kind": kind, @"path": dest, @"date": LSBGNowString()};
        NSMutableArray *items = [LSBGLibraryItems() mutableCopy];
        [items addObject:item];
        LSBGLibrarySave(items);
        return itemID;
    } @catch (NSException *e) { return nil; }
}

NSString *LSBGLibraryAddExistingFile(NSString *path, NSString *kind) {
    @try {
        NSString *itemID = [[NSUUID UUID] UUIDString];
        NSString *name = [path.lastPathComponent stringByDeletingPathExtension];
        NSDictionary *item = @{@"id": itemID, @"name": name.length ? name : @"未命名",
                               @"kind": kind, @"path": path, @"date": LSBGNowString()};
        NSMutableArray *items = [LSBGLibraryItems() mutableCopy];
        [items addObject:item];
        LSBGLibrarySave(items);
        return itemID;
    } @catch (NSException *e) { return nil; }
}

BOOL LSBGLibraryRename(NSString *itemID, NSString *newName) {
    @try {
        newName = [newName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!newName.length) newName = @"未命名";
        if (newName.length > 60) newName = [newName substringToIndex:60];
        NSMutableArray *items = [LSBGLibraryItems() mutableCopy];
        BOOL changed = NO;
        for (NSInteger i = 0; i < (NSInteger)items.count; i++) {
            NSDictionary *it = items[i];
            if ([it[@"id"] isEqualToString:itemID]) {
                NSMutableDictionary *m = [it mutableCopy];
                [m setObject:newName forKey:@"name"];
                items[i] = m;
                changed = YES;
                break;
            }
        }
        if (changed) LSBGLibrarySave(items);
        return changed;
    } @catch (NSException *e) { return NO; }
}

BOOL LSBGLibraryReplaceFile(NSString *itemID, NSString *srcPath, NSString *kind) {
    @try {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSMutableArray *items = [LSBGLibraryItems() mutableCopy];
        NSInteger idx = -1;
        for (NSInteger i = 0; i < (NSInteger)items.count; i++) {
            if ([items[i][@"id"] isEqualToString:itemID]) { idx = i; break; }
        }
        if (idx < 0) return NO;
        NSMutableDictionary *m = [items[idx] mutableCopy];
        NSString *oldPath = m[@"path"];
        NSString *ext = srcPath.pathExtension.lowercaseString;
        if (!ext.length) ext = [kind isEqualToString:@"image"] ? @"jpg" : @"mp4";
        NSString *newPath = [LSBG_MEDIA_LIB_DIR stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.%@", itemID, ext]];
        NSError *e = nil;
        if ([newPath isEqualToString:oldPath]) {
            [fm removeItemAtPath:newPath error:nil];
            if (![fm moveItemAtPath:srcPath toPath:newPath error:&e]) return NO;
        } else {
            if (![fm moveItemAtPath:srcPath toPath:newPath error:&e]) return NO;
            [fm removeItemAtPath:oldPath error:nil];
        }
        [m setObject:newPath forKey:@"path"];
        [m setObject:kind forKey:@"kind"];
        [m setObject:LSBGNowString() forKey:@"date"];
        items[idx] = m;
        LSBGLibrarySave(items);

        // 换的正是某处位置的当前素材 → 路径可能变了，跟着更新
        for (NSString *loc in @[LSBG_LOC_MSG, LSBG_LOC_OPT, LSBG_LOC_CLR, LSBG_LOC_LOCK, LSBG_LOC_HOME, LSBG_LOC_CC]) {
            NSString *cur = LSBGLocationCurrentPath(loc);
            if ([cur isEqualToString:oldPath]) LSBGSetLocationPath(loc, newPath);
        }
        return YES;
    } @catch (NSException *e) { return NO; }
}

void LSBGLibraryDelete(NSString *itemID) {
    @try {
        NSMutableArray *items = [LSBGLibraryItems() mutableCopy];
        NSInteger idx = -1;
        for (NSInteger i = 0; i < (NSInteger)items.count; i++) {
            if ([items[i][@"id"] isEqualToString:itemID]) { idx = i; break; }
        }
        if (idx < 0) return;
        NSString *path = items[idx][@"path"];
        [items removeObjectAtIndex:idx];
        LSBGLibrarySave(items);
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        // 哪处位置正在用它 → 清空（进入「等素材」状态）
        for (NSString *loc in @[LSBG_LOC_MSG, LSBG_LOC_OPT, LSBG_LOC_CLR, LSBG_LOC_LOCK, LSBG_LOC_HOME, LSBG_LOC_CC]) {
            NSString *cur = LSBGLocationCurrentPath(loc);
            if ([cur isKindOfClass:[NSString class]] && [cur isEqualToString:path]) LSBGSetLocationPath(loc, nil);
        }
    } @catch (NSException *e) {}
}

NSString *LSBGItemDesc(NSDictionary *item) {
    if (![item isKindOfClass:[NSDictionary class]]) return @"";
    NSString *kind = [item[@"kind"] isEqualToString:@"video"] ? @"视频" : @"图片";
    NSString *size = @"";
    @try {
        NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:item[@"path"] error:nil];
        if (attr) size = LSBGFormatSize([attr fileSize]);
    } @catch (NSException *e) {}
    NSString *date = item[@"date"] ?: @"";
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@", kind];
    if (size.length) [s appendFormat:@" · %@", size];
    if (date.length >= 16) [s appendFormat:@" · %@", [date substringFromIndex:5]];
    return s;
}

#pragma mark - 小提示（toast）

void LSBGToastShow(NSString *text) {
    if (!text.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            static UILabel *gToast = nil;
            UIWindow *win = [UIApplication sharedApplication].keyWindow;
            if (!win) win = [UIApplication sharedApplication].windows.firstObject;
            if (!win) return;
            if (!gToast) {
                gToast = [[UILabel alloc] initWithFrame:CGRectZero];
                gToast.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.72];
                gToast.textColor = [UIColor whiteColor];
                gToast.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
                gToast.textAlignment = NSTextAlignmentCenter;
                gToast.layer.cornerRadius = 10;
                gToast.layer.masksToBounds = YES;
                gToast.numberOfLines = 0;
                gToast.alpha = 0;
            }
            gToast.text = text;
            CGRect f = CGRectZero;
            f.size = [text boundingRectWithSize:CGSizeMake(win.bounds.size.width - 120, CGFLOAT_MAX)
                                        options:NSStringDrawingUsesLineFragmentOrigin
                                     attributes:@{NSFontAttributeName: gToast.font}
                                        context:nil].size;
            f.size.width += 36; f.size.height += 22;
            gToast.frame = f;
            gToast.center = CGPointMake(win.bounds.size.width / 2, win.bounds.size.height / 2);
            if (gToast.superview != win) [win addSubview:gToast];
            [win bringSubviewToFront:gToast];
            [UIView animateWithDuration:0.2 animations:^{ gToast.alpha = 1; }];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [UIView animateWithDuration:0.3 animations:^{ gToast.alpha = 0; }];
            });
        } @catch (NSException *e) {}
    });
}

#pragma mark - 相册选择器

@interface LSBGPickerRunner : NSObject <PHPickerViewControllerDelegate>
@property (nonatomic, weak)   UIViewController *vc;
@property (nonatomic, copy)   NSString *kind;
@property (nonatomic, copy)   LSBGPickDone done;
@property (nonatomic, strong) UIAlertController *hud;
@end

@implementation LSBGPickerRunner

- (void)start {
    @try {
        PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
        cfg.filter = [self.kind isEqualToString:@"image"] ? [PHPickerFilter imagesFilter] : [PHPickerFilter videosFilter];
        cfg.selectionLimit = 1;
        PHPickerViewController *p = [[PHPickerViewController alloc] initWithConfiguration:cfg];
        p.delegate = self;
        UIViewController *vc = self.vc;
        if (!vc || !vc.isViewLoaded || !vc.view.window) {
            [self finish:nil error:[NSError errorWithDomain:@"LSBG" code:1
                userInfo:@{NSLocalizedDescriptionKey: @"页面已关闭，请重试"}]];
            return;
        }
        if (vc.presentedViewController) {
            __weak typeof(self) w = self;
            [vc.presentedViewController dismissViewControllerAnimated:NO completion:^{
                __strong typeof(w) s = w; if (!s || !s.vc) return;
                [s.vc presentViewController:p animated:YES completion:nil];
            }];
        } else {
            [vc presentViewController:p animated:YES completion:nil];
        }
    } @catch (NSException *e) {
        [self finish:nil error:[NSError errorWithDomain:@"LSBG" code:9 userInfo:@{NSLocalizedDescriptionKey: e.reason ?: @"打开相册失败"}]];
    }
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    @try {
        PHPickerResult *res = results.firstObject;
        UIViewController *vc = self.vc;
        if (!res) {
            [picker dismissViewControllerAnimated:YES completion:nil];
            [self finish:nil error:[NSError errorWithDomain:@"LSBG" code:2 userInfo:@{NSLocalizedDescriptionKey: @"未选择素材"}]];
            return;
        }
        NSItemProvider *ip = res.itemProvider;
        BOOL isImage = [self.kind isEqualToString:@"image"];
        NSString *type = isImage ? @"public.image" : @"public.movie";
        if (![ip hasItemConformingToTypeIdentifier:type]) {
            [picker dismissViewControllerAnimated:YES completion:^{
                [self finish:nil error:[NSError errorWithDomain:@"LSBG" code:3
                    userInfo:@{NSLocalizedDescriptionKey: isImage ? @"选择的不是图片。" : @"选择的不是视频。"}]];
            }];
            return;
        }
        __weak typeof(self) w = self;
        [picker dismissViewControllerAnimated:YES completion:^{
            __strong typeof(w) s = w;
            if (!s || !s.vc) return;
            [s showHUD:@"正在导入素材…\n大视频可能需要几秒"];
        }];
        [ip loadFileRepresentationForTypeIdentifier:type completionHandler:^(NSURL *url, NSError *error) {
            NSString *dest = nil;
            NSError *err = error;
            if (url && !err) {
                @try {
                    NSFileManager *fm = [NSFileManager defaultManager];
                    [fm createDirectoryAtPath:LSBG_MEDIA_LIB_DIR withIntermediateDirectories:YES attributes:nil error:nil];
                    dest = [LSBG_MEDIA_LIB_DIR stringByAppendingPathComponent:[NSString stringWithFormat:@".import-%@", [NSUUID UUID].UUIDString]];
                    [fm removeItemAtPath:dest error:nil];
                    if (![fm copyItemAtPath:[url path] toPath:dest error:&err]) dest = nil;
                } @catch (NSException *e) {
                    dest = nil;
                    err = [NSError errorWithDomain:@"LSBG" code:4 userInfo:@{NSLocalizedDescriptionKey: e.reason ?: @"导入异常"}];
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(w) s = w;
                if (!s) return;
                [s hideHUD];
                [s finish:dest error:err];
            });
        }];
    } @catch (NSException *e) {
        [self finish:nil error:[NSError errorWithDomain:@"LSBG" code:9 userInfo:@{NSLocalizedDescriptionKey: e.reason ?: @"导入异常"}]];
    }
}

- (void)finish:(NSString *)dest error:(NSError *)error {
    gPickerRunner = nil;
    LSBGPickDone done = self.done;
    if (done) done(dest, error);
}

- (void)showHUD:(NSString *)text {
    @try {
        UIViewController *vc = self.vc;
        if (!vc || !vc.isViewLoaded || !vc.view.window) return;
        UIAlertController *old = self.hud;
        self.hud = nil;
        __weak typeof(self) w = self;
        void (^present)(void) = ^{
            __strong typeof(w) s = w;
            if (!s || !s.vc || !s.vc.isViewLoaded || !s.vc.view.window) return;
            @try {
                UIAlertController *a = [UIAlertController alertControllerWithTitle:nil
                                                                         message:[text stringByAppendingString:@"\n\n\n"]
                                                                  preferredStyle:UIAlertControllerStyleAlert];
                s.hud = a;
                [s.vc presentViewController:a animated:YES completion:^{
                    @try {
                        if (s.hud != a) return;
                        UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
                        sp.translatesAutoresizingMaskIntoConstraints = NO;
                        [a.view addSubview:sp];
                        [NSLayoutConstraint activateConstraints:@[
                            [sp.centerXAnchor constraintEqualToAnchor:a.view.centerXAnchor],
                            [sp.bottomAnchor constraintEqualToAnchor:a.view.bottomAnchor constant:-16]
                        ]];
                        [sp startAnimating];
                    } @catch (NSException *e) {}
                }];
            } @catch (NSException *e) {}
        };
        if (old) [old dismissViewControllerAnimated:NO completion:present];
        else present();
    } @catch (NSException *e) {}
}

- (void)hideHUD {
    @try {
        UIAlertController *hud = self.hud;
        self.hud = nil;
        if (hud) [hud dismissViewControllerAnimated:NO completion:nil];
    } @catch (NSException *e) {}
}

@end

void LSBGRunPicker(UIViewController *vc, NSString *kind, LSBGPickDone done) {
    @try {
        gPickerRunner = [[LSBGPickerRunner alloc] init];
        gPickerRunner.vc = vc;
        gPickerRunner.kind = kind;
        gPickerRunner.done = done;
        [gPickerRunner start];
    } @catch (NSException *e) {
        if (done) done(nil, [NSError errorWithDomain:@"LSBG" code:9 userInfo:@{NSLocalizedDescriptionKey: e.reason ?: @"打开相册失败"}]);
    }
}

#pragma mark - 老用户迁移

void LSBGMigrateIfNeeded(void) {
    @try {
        NSFileManager *fm = [NSFileManager defaultManager];
        // 旧 DesktopWallpaper（com.yourname.desktopwallpaper）的「当前桌面背景」收编到 homePath
        NSString *cur = LSBGLocationCurrentPath(LSBG_LOC_HOME);
        if ((!cur || !cur.length)) {
            NSDictionary *old = [NSDictionary dictionaryWithContentsOfFile:
                @"/var/mobile/Library/Preferences/com.yourname.desktopwallpaper.plist"];
            NSString *mode = old[@"homeMode"];
            NSString *p = [mode isEqualToString:@"image"] ? old[@"homeImage"] : old[@"homePath"];
            if ([p isKindOfClass:[NSString class]] && p.length && [fm fileExistsAtPath:p]) {
                LSBGSetLocationPath(LSBG_LOC_HOME, p);
                id v = old[@"homeVolume"];
                if (v && !LSBGGetPref(LSBG_KEY_HOME_VOLUME)) LSBGSetPref(LSBG_KEY_HOME_VOLUME, v);
            }
        }

        // 2.0.1：收编旧「锁屏背景通知」(com.hchdjej.lsmv 等)——素材进素材库，各处当前背景只补空位
        NSArray *kw = @[@"锁屏", @"背景", @"通知", @"壁纸",
                        @"lockscreen", @"lockbg", @"notify", @"lsmv", @"lnb", @"wallpaper", @"background"];
        NSMutableSet *domains = [NSMutableSet setWithArray:@[
            @"com.hchdjej.lsmv", @"com.hchdjej.lsmvprefs", @"com.hchdjej.LockScreenBGNotify",
            @"LockScreenBGNotify", @"lsmv", @"LNB", @"com.hchdjej.lnb"]];
        for (NSString *dir in @[@"/var/jb/var/mobile/Library/Preferences", @"/var/mobile/Library/Preferences"]) {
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
        NSArray *exts = @[@"png", @"jpg", @"jpeg", @"webp", @"gif", @"mp4", @"mov", @"m4v", @"heic", @"bmp", @"tiff"];
        NSMutableDictionary *assign = [NSMutableDictionary dictionary];
        for (NSString *dom in domains) {
            NSMutableDictionary *pairs = [NSMutableDictionary dictionary];
            NSString *fp = nil;
            for (NSString *c in @[[NSString stringWithFormat:@"/var/jb/var/mobile/Library/Preferences/%@.plist", dom],
                                  [NSString stringWithFormat:@"/var/mobile/Library/Preferences/%@.plist", dom]])
                if ([fm fileExistsAtPath:c]) { fp = c; break; }
            if (fp) {
                NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:fp];
                for (NSString *k in d) {
                    id v = d[k];
                    if ([v isKindOfClass:[NSString class]] && [exts containsObject:[v pathExtension].lowercaseString])
                        pairs[k] = v;
                }
            }
            for (NSString *k in pairs) {
                NSString *p = pairs[k];
                if (![fm fileExistsAtPath:p]) continue;
                NSString *pe = p.pathExtension.lowercaseString;
                NSString *kind = ([pe isEqualToString:@"mp4"] || [pe isEqualToString:@"mov"] || [pe isEqualToString:@"m4v"]) ? @"video" : @"image";
                BOOL has = NO;
                for (NSDictionary *it in LSBGLibraryItems()) if ([it[@"path"] isEqualToString:p]) { has = YES; break; }
                if (!has) LSBGLibraryAddExistingFile(p, kind);
                NSString *low = k.lowercaseString;
                NSString *loc = nil;
                if ([low containsString:@"lock"] || [low containsString:@"锁屏"]) loc = LSBG_LOC_LOCK;
                else if ([low containsString:@"home"] || [low containsString:@"desktop"] || [low containsString:@"桌面"]) loc = LSBG_LOC_HOME;
                else if ([low containsString:@"clear"] || [low containsString:@"delete"] || [low containsString:@"清除"]) loc = LSBG_LOC_CLR;
                else if ([low containsString:@"option"] || [low containsString:@"opt"] || [low containsString:@"选项"]) loc = LSBG_LOC_OPT;
                else if ([low containsString:@"msg"] || [low containsString:@"message"] || [low containsString:@"card"] ||
                         [low containsString:@"notif"] || [low containsString:@"通知"] || [low containsString:@"横幅"] ||
                         [low containsString:@"banner"]) loc = LSBG_LOC_MSG;
                if (loc && !assign[loc]) assign[loc] = p;
            }
        }
        for (NSString *loc in assign) {
            NSString *have = LSBGLocationCurrentPath(loc);
            if ([have isKindOfClass:[NSString class]] && have.length) continue;   // 用户已设，不覆盖
            if (![fm fileExistsAtPath:assign[loc]]) continue;
            LSBGSetLocationPath(loc, assign[loc]);
        }
        // 旧插件素材目录里的文件也收进素材库（目录名命中关键词）
        for (NSString *root in @[@"/var/mobile/Documents", @"/var/mobile/Library"]) {
            for (NSString *sub in [fm contentsOfDirectoryAtPath:root error:nil]) {
                NSString *low = sub.lowercaseString;
                BOOL hit = NO;
                for (NSString *k in kw) if ([low containsString:k]) { hit = YES; break; }
                if (!hit) continue;
                NSString *dir = [root stringByAppendingPathComponent:sub];
                BOOL isDir = NO;
                if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) continue;
                NSDirectoryEnumerator *e = [fm enumeratorAtPath:dir];
                NSString *f; NSInteger n = 0;
                while ((f = [e nextObject])) {
                    if (n >= 40) break;
                    if ([f hasPrefix:@"."]) continue;
                    if (![exts containsObject:f.pathExtension.lowercaseString]) continue;
                    NSString *full = [dir stringByAppendingPathComponent:f];
                    NSString *fe = full.pathExtension.lowercaseString;
                    NSString *kind = ([fe isEqualToString:@"mp4"] || [fe isEqualToString:@"mov"] || [fe isEqualToString:@"m4v"]) ? @"video" : @"image";
                    BOOL has = NO;
                    for (NSDictionary *it in LSBGLibraryItems()) if ([it[@"path"] isEqualToString:full]) { has = YES; break; }
                    if (!has) LSBGLibraryAddExistingFile(full, kind);
                    n++;
                }
            }
        }
    } @catch (NSException *e) {}
}

#pragma mark - 基类

@implementation LSBGBaseListController

- (PSSpecifier *)lsbgGroup:(NSString *)name footer:(NSString *)footer {
    PSSpecifier *g = [PSSpecifier groupSpecifierWithName:name];
    if (footer) [g setProperty:footer forKey:@"footerText"];
    return g;
}

- (PSSpecifier *)lsbgSwitch:(NSString *)name key:(NSString *)key {
    return [self lsbgSwitch:name key:key defaultValue:@NO];
}
- (PSSpecifier *)lsbgSwitch:(NSString *)name key:(NSString *)key defaultValue:(id)def {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name
                                                    target:self
                                                       set:@selector(setPreferenceValue:specifier:)
                                                       get:@selector(readPreferenceValue:)
                                                    detail:nil
                                                      cell:PSSwitchCell
                                                      edit:nil];
    [s setProperty:LSBG_PREFS_DOMAIN forKey:@"defaults"];
    [s setProperty:key forKey:@"key"];
    [s setProperty:def ?: @NO forKey:@"default"];
    return s;
}

- (PSSpecifier *)lsbgSlider:(NSString *)name key:(NSString *)key min:(float)min max:(float)max def:(float)def {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name
                                                    target:self
                                                       set:@selector(setPreferenceValue:specifier:)
                                                       get:@selector(readPreferenceValue:)
                                                    detail:nil
                                                      cell:PSSliderCell
                                                      edit:nil];
    [s setProperty:LSBG_PREFS_DOMAIN forKey:@"defaults"];
    [s setProperty:key forKey:@"key"];
    [s setProperty:@(def) forKey:@"default"];
    [s setProperty:@(min) forKey:@"min"];
    [s setProperty:@(max) forKey:@"max"];
    return s;
}

- (PSSpecifier *)lsbgButton:(NSString *)name action:(SEL)action {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name
                                                    target:self
                                                       set:nil
                                                       get:nil
                                                    detail:nil
                                                      cell:PSButtonCell
                                                      edit:nil];
    [s setButtonAction:action];
    return s;
}

- (PSSpecifier *)lsbgLink:(NSString *)name detailClass:(NSString *)cls {
    return [PSSpecifier preferenceSpecifierNamed:name
                                          target:self
                                             set:nil
                                             get:nil
                                          detail:NSClassFromString(cls)
                                            cell:PSLinkCell
                                            edit:nil];
}

// 任何偏好变化都通知 SpringBoard 立即重读。滑杆拖动会连续触发 → 限流 0.4s
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    @try {
        static NSDate *lastNotify = nil;
        NSDate *now = [NSDate date];
        if (!lastNotify || [now timeIntervalSinceDate:lastNotify] > 0.4) {
            lastNotify = now;
            [[self class] lsbgNotifyChanged];
        }
    } @catch (NSException *e) {}
}

+ (void)lsbgNotifyChanged {
    notify_post(LSBG_CHANGED_NOTIFICATION_C);
}

+ (void)lsbgNotifyRebuild {
    notify_post(LSBG_REBUILD_NOTIFICATION_C);
}

@end

#pragma mark - 安全弹窗（任意 UIViewController）

@implementation UIViewController (LSBGSafe)

- (void)lsbgAlert:(NSString *)title msg:(NSString *)msg {
    @try {
        if (!self.isViewLoaded || !self.view.window) return;
        if (self.presentedViewController) {
            __weak typeof(self) w = self;
            [self.presentedViewController dismissViewControllerAnimated:NO completion:^{
                [w lsbgAlert:title msg:msg];
            }];
            return;
        }
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
    } @catch (NSException *e) {}
}

@end
