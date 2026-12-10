// LSBGShared.h — 锁屏背景通知·合集 2.0 配置常量（tweak 与设置面板共用）
#ifndef LSBG_SHARED_H
#define LSBG_SHARED_H

// ===== 配置域 =====
#define LSBG_PREFS_DOMAIN_C      "com.wxk.lockscreenbg"
#define LSBG_CHANGED_NOTIFICATION_C "com.wxk.lockscreenbg/changed"
#define LSBG_REBUILD_NOTIFICATION_C "com.wxk.lockscreenbg/rebuild"
#define LSBG_PREFS_DOMAIN        @"com.wxk.lockscreenbg"

// ===== 路径 =====
// RootHide 使用其自己的 jbroot() 解析隐藏根路径；普通 rootless 使用 Theos rootless.h。
#if __has_include(<roothide.h>)
#import <roothide.h>
#define LSBG_JB_PATH(path) jbroot(path)
#else
#import <rootless.h>
#define LSBG_JB_PATH(path) ROOT_PATH_NS(path)
#endif
#define LSBG_MEDIA_ROOT  @"/var/mobile/Documents/桌面壁纸"
#define LSBG_DIAG_FILE   @"/var/mobile/Documents/桌面壁纸/diag.plist"
#define LSBG_DYLIB_PATH  LSBG_JB_PATH(@"/Library/MobileSubstrate/DynamicLibraries/LockScreenBG.dylib")
#define LSBG_FILTER_PLIST LSBG_JB_PATH(@"/Library/MobileSubstrate/DynamicLibraries/LockScreenBG.plist")

#pragma mark - 偏好键（每处位置：启用 / 声音 / 音量 / 当前素材路径）
// 消息背景（锁屏/横幅通知卡片）
#define LSBG_KEY_MSG_ENABLED @"msgEnabled"
#define LSBG_KEY_MSG_SOUND   @"msgSound"
#define LSBG_KEY_MSG_VOLUME  @"msgVolume"
#define LSBG_KEY_MSG_PATH    @"msgPath"
// 选项按钮背景（通知左滑「选项」按钮）
#define LSBG_KEY_OPT_ENABLED @"optEnabled"
#define LSBG_KEY_OPT_SOUND   @"optSound"
#define LSBG_KEY_OPT_VOLUME  @"optVolume"
#define LSBG_KEY_OPT_PATH    @"optPath"
// 清除按钮背景（通知左滑「清除」按钮 + 列表清除按钮）
#define LSBG_KEY_CLR_ENABLED @"clrEnabled"
#define LSBG_KEY_CLR_SOUND   @"clrSound"
#define LSBG_KEY_CLR_VOLUME  @"clrVolume"
#define LSBG_KEY_CLR_PATH    @"clrPath"
// 锁屏整体背景（动态壁纸）
#define LSBG_KEY_LOCK_ENABLED @"lockEnabled"
#define LSBG_KEY_LOCK_SOUND   @"lockSound"
#define LSBG_KEY_LOCK_VOLUME @"lockVolume"
#define LSBG_KEY_LOCK_PATH    @"lockPath"
#define LSBG_KEY_LOCK_OPACITY @"lockOpacity"   // 0.0 ~ 1.0（默认 1.0；2.0.2 新增，直射 alpha）
// 桌面背景（主屏壁纸）
#define LSBG_KEY_HOME_ENABLED @"homeEnabled"
#define LSBG_KEY_HOME_SOUND   @"homeSound"
#define LSBG_KEY_HOME_VOLUME  @"homeVolume"   // 0.0 ~ 1.0（默认 0.5）
#define LSBG_KEY_HOME_PATH    @"homePath"
// 控制中心背景
#define LSBG_KEY_CC_ENABLED   @"ccEnabled"
#define LSBG_KEY_CC_SOUND     @"ccSound"
#define LSBG_KEY_CC_VOLUME    @"ccVolume"
#define LSBG_KEY_CC_PATH      @"ccPath"

// 总开关（默认开；关闭时所有 enabled 强制失效）
#define LSBG_KEY_MASTER_ENABLED @"masterEnabled"

#define LSBG_KEY_DEBUG @"debug"

#pragma mark - 素材库（设置面板侧管理：记录 / 命名 / 切换 / 替换）
#define LSBG_MEDIA_LIB_DIR @"/var/mobile/Documents/桌面壁纸/素材库"
#define LSBG_LIB_FILE      @"/var/mobile/Documents/桌面壁纸/素材库.plist"

#endif
