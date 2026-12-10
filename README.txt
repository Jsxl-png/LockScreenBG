锁屏背景通知·合集 (LockScreenBG) 3.0.0 — 源码工程
==========================================================

包名: com.saoqiang.lockscreenbg
版本: 3.0.0
架构: Rootless + RootHide（arm64 + arm64e 双架构）
适配目标: iOS/iPadOS 15.0–17.3（未完成全机型实测）

【目录结构】
  Makefile              工程主 Makefile（tweak + prefs 子工程）
  LockScreenBG.plist    tweak 注入目标（SpringBoard 等）
  src/Tweak.xm          tweak 核心：六处背景挂载/播放/声音/总开关
  src/LSBGShared.h      tweak 与设置面板共用的偏好键/路径常量
  prefs/                设置面板（PreferenceLoader bundle）
    LSBGRootListController.m   设置主页（总开关 + 六处分组）
    LSBGPickerController.m     切换素材页（缩略图/点选/添加/左滑改名替换删除）
    LSBGMaterialsController.m  素材库页
    LSBGDiagnosticController.m 诊断页
    LSBGCommon.m/.h            数据层（素材库读写/相册导入/公共 UI 组件）
    Resources/                 图片资源（头像/动漫背景/分组图标）
  layout/DEBIAN/        deb 包控制文件（control / postinst）
  layout/Library/...    PreferenceLoader 入口 plist
  packages/*.deb  由对应方案构建的安装包（不随源码预置旧 deb）

【本版功能】
  - 总开关：一键关闭六处背景与全部声音，重开恢复原设置
  - 六处「切换素材」页均支持：缩略图预览、点选即用、右上 + 添加、
    左滑改名 / 替换 / 删除（控制中心场景也可分配素材）
  - 消息卡片 / 选项按钮 / 清除按钮 / 锁屏背景 / 桌面背景 / 控制中心背景，各自独立开关/素材/声音/音量

【编译方式】
  需要 Theos 与相应 iOS SDK；本仓库只允许 Rootless / RootHide，不支持 rootful：
    THEOS=/path/to/theos make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless
    THEOS=/path/to/roothide-theos make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide
  也可使用 ./build-packages.sh rootless 或 roothide。
  GitHub Actions 会在 macOS runner 上分别构建两种包，产物为 Actions artifact。

  Rootless / RootHide 均已在 GitHub Actions 完成实际编译、签名和打包。
  构建记录：https://github.com/Jsxl-png/LockScreenBG/actions/runs/48480906576
  测试版下载：https://github.com/Jsxl-png/LockScreenBG/releases/tag/v3.0.0-beta.1
  两种包均已核对 SHA-256、安装目录、arm64/arm64e 切片和签名载荷。
  尚未进行设备安装与运行验证；15.0–17.3 是适配目标，不代表全设备实测。

【安装】
  直接安装由 GitHub Actions 对应方案构建的 deb（Rootless 或 RootHide 环境）。
  包名 com.saoqiang.lockscreenbg，可直接覆盖旧版，用户配置不丢失。

  偏好域保持 com.wxk.lockscreenbg（历史原因），升级不会丢配置。
