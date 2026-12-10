// LSBGCommon.h — 偏好面板公共基类、素材库与读写工具（锁屏背景通知·合集 2.0）
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>
#import "../src/LSBGShared.h"

id  LSBGGetPref(NSString *key);
void LSBGSetPref(NSString *key, id value);

#pragma mark - 六处位置（键名见 LSBGShared.h）
// 位置标识 → 偏好键前缀
extern NSString *const LSBG_LOC_MSG;   // @"msg"
extern NSString *const LSBG_LOC_OPT;   // @"opt"
extern NSString *const LSBG_LOC_CLR;   // @"clr"
extern NSString *const LSBG_LOC_LOCK;  // @"lock"
extern NSString *const LSBG_LOC_HOME;  // @"home"
extern NSString *const LSBG_LOC_CC;    // @"cc"

NSString *LSBGLocationKey(NSString *loc, NSString *suffix);   // loc+suffix（如 @"msgPath"）
NSString *LSBGLocationCurrentPath(NSString *loc);             // 当前素材路径（可能为 nil）
void     LSBGSetLocationPath(NSString *loc, NSString *path);  // 设置当前素材
NSString *LSBGLocationVolumeKey(NSString *loc);               // locVolume
float    LSBGLocationVolume(NSString *loc);                   // 0.0 ~ 1.0，默认 0.5
void     LSBGSetLocationVolume(NSString *loc, float volume);
NSString *LSBGLocationName(NSString *loc);                    // 位置显示名（消息背景…）
NSString *LSBGLocationDesc(NSString *loc);                    // "名称（视频 · 12.3 MB）" / "尚未选择素材"

#pragma mark - 素材库（记录 / 命名 / 切换 / 替换，六处位置共用）
NSArray *LSBGLibraryItems(void);
void     LSBGLibrarySave(NSArray *items);
NSDictionary *LSBGLibraryItem(NSString *itemID);
NSString *LSBGLibraryAddFile(NSString *srcPath, NSString *kind);
NSString *LSBGLibraryAddExistingFile(NSString *path, NSString *kind);
BOOL     LSBGLibraryRename(NSString *itemID, NSString *newName);
BOOL     LSBGLibraryReplaceFile(NSString *itemID, NSString *srcPath, NSString *kind);
void     LSBGLibraryDelete(NSString *itemID);
NSString *LSBGFormatSize(long long bytes);
NSString *LSBGItemDesc(NSDictionary *item);
void     LSBGToastShow(NSString *text);

#pragma mark - 相册选择器
typedef void (^LSBGPickDone)(NSString *destPath, NSError *error);
void LSBGRunPicker(UIViewController *vc, NSString *kind, LSBGPickDone done);

#pragma mark - 老用户迁移（旧 DesktopWallpaper 当前背景 / 旧素材目录）
void LSBGMigrateIfNeeded(void);

@interface LSBGBaseListController : PSListController

+ (void)lsbgNotifyChanged;
+ (void)lsbgNotifyRebuild;

- (PSSpecifier *)lsbgGroup:(NSString *)name footer:(NSString *)footer;
- (PSSpecifier *)lsbgSwitch:(NSString *)name key:(NSString *)key;
- (PSSpecifier *)lsbgSwitch:(NSString *)name key:(NSString *)key defaultValue:(id)def;
- (PSSpecifier *)lsbgSlider:(NSString *)name key:(NSString *)key min:(float)min max:(float)max def:(float)def;
- (PSSpecifier *)lsbgButton:(NSString *)name action:(SEL)action;
- (PSSpecifier *)lsbgLink:(NSString *)name detailClass:(NSString *)cls;

@end

// 任意 UIViewController 都能用的安全弹窗（页面不在屏幕上不弹、不并发 present）
@interface UIViewController (LSBGSafe)
- (void)lsbgAlert:(NSString *)title msg:(NSString *)msg;
@end
