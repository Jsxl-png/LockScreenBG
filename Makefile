# 锁屏背景通知·合集（LockScreenBG）3.0.0
# 一个插件 = 消息卡片背景 + 选项按钮背景 + 清除按钮背景 + 锁屏整体背景 + 桌面背景 + 控制中心背景
# 六处背景共用同一个素材库（/var/mobile/Documents/桌面壁纸/素材库），开关全进设置面板。
#
# 架构要点（全部来自本机已验证的成熟工程 / 旧版 1.0.8 逆向实证）：
#  - 卡片背景：旧版 LSMVApplyCard 实证——DFS 找 ShortLook/Seamless/LongLook 内容视图，
#    背景插在系统材质（MTMaterialView，类名含 Material/VisualEffect/Blur）上方，
#    动态遮罩（系统材质 hidden+alpha0，圆角取系统最大值 + continuous 曲线）
#  - 按钮背景：标题含「选项/option」走 opt，「清除/删除/clear/delete」走 clr，圆角 13
#  - 钩子：影子钩（class_addMethod 到类自己 + 手动转调父类 orig），
#    等价 Logos/MSHookMessageEx——未自声明 layoutSubviews 的类也能钩（2.0.1 的教训）
#  - 锁屏背景：2.0.6 改自建独立窗口（层级在系统壁纸之上、封面窗口之下，
#    不随封面 presentation 变化动——挂 CSCoverSheetView 时下拉通知中心/
#    控制中心会被摘下重插 AVPlayerLayer，「先停一下再播放」的根因）+
#    CSCoverSheetViewController viewWillDisappear: 即时隐藏（2.0.2 修「收回慢」）+
#    不透明度直射 alpha（2.0.2 修「透明度不准」）+ 解锁态预创建实例（2.0.5/2.0.6 秒播）
#  - 桌面背景：DesktopWallpaper 2.3.6 的自建独立窗口 + 三层分离（显示/播放/声音）
#  - 定时器：GCD dispatch_source 主队列（2.3.6 教训：NSTimer 挂错 run loop 永不触发）
#  - 配置读取：真实 plist 文件优先、CFPreferences 兜底（rootless 双架构视图不一致）
#  - 旧版素材库与当前背景自动迁移；素材库支持六处场景分配。
#
# Rootless（Dopamine / ElleKit）与 RootHide（roothide Bootstrap）双方案；禁止 rootful。
TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless
ifeq ($(filter $(THEOS_PACKAGE_SCHEME),rootless roothide),)
$(error THEOS_PACKAGE_SCHEME must be rootless or roothide; rootful is unsupported)
endif

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LockScreenBG
LockScreenBG_FILES = src/Tweak.xm
LockScreenBG_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -w
LockScreenBG_FRAMEWORKS = UIKit Foundation AVFoundation CoreMedia CoreImage CoreVideo ImageIO QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs
include $(THEOS)/makefiles/aggregate.mk
