# 自救神器

自定义按键触发安全模式拯救手机

- 作者：Ntonia
- 分类：工具
- 版本：1.0.0
- 环境：Dopamine 无根（rootless, iphoneos-arm64）/ 隐根（RootHide, iphoneos-arm64e），iOS 15.0–17.3.1
- 注入 SpringBoard，设置在系统「设置 > 自救神器」

## 设置项

- **启用自救神器**：总开关，默认开。关时不触发。
- **触发方式**：同时按住 / 连按次数，默认同时按住。
- **同时按住的按键**：音量加 / 音量减可多选，默认音量加+音量减。
  选中的键全部同时按下才开始计时，任一松开取消，重新按满才触发；至少保留一个键。
- **秒数**：1–10 秒，步进 0.5，默认 5 秒。同时按住时是按住时长；
  连按时是连按时间窗。
- **连按**：选一个键（音量加 / 音量减，默认音量加），
  次数 2–10，默认 5 次。在秒数时间窗内按满次数触发。

默认行为：音量加+音量减同时按住 5 秒进入安全模式。
设置变更即时生效，不用注销。设置经 CFPreferences（cfprefsd）保存，
旧版直接写 plist 在设置 App 沙盒里会静默失败、改动不生效，已修。

## 逻辑

- 音量键走 `SBVolumeControl handleVolumeButtonWithType:down:` 主检测 +
  SpringBoard `_handlePhysicalButtonEvent:` 副检测，
  状态迁移幂等，双源不重复计数。所有按键事件照常传给系统，不吞原功能
  （音量键照常调音量）。
- 触发只执行一次（进程内闩锁）。无冷却、无启动宽限：退出安全模式后
  立即可再触发。按键卡住状态 12 秒自动清除；新会话按键状态从松开算起，
  注销时还按着的键不会误触发，松开重按才算。加载时发现残留哨兵文件
  会删掉并正常装钩子，不再整会话失效。
- 进入安全模式走 ElleKit 自身机制：写哨兵文件 `/var/mobile/.eksafemode` 后重启
  SpringBoard，ElleKit 注入器见哨兵文件即跳过插件注入、只加载 MobileSafety
  显示安全模式弹窗；哨兵写失败时退回 `raise(SIGABRT)`。
- 退出安全模式：在弹窗点 Exit Safe Mode。先删掉出问题的插件再退出。

## 边界（必须知道）

- SpringBoard / 整机已经卡死时插件收不到按键事件，救不了；那种情况用机型
  强制重启，再以禁用注入方式越狱删插件。
- 安全模式只停插件注入，不等于关越狱。

## 图标

Sileo 图标为夕熙选定的 8 号神父圣光风（已去掉 ➕➖），512×512 `icon.png`
随包安装到 `Library/ZiJiuShenQi/icon.png`，设置页图标同图。
`control` 的 `Icon:` 用夕熙自定义 URL：https://raw.githubusercontent.com/Ntonia-ios/repo/main/icon/%E8%87%AA%E6%95%91%E7%A5%9E%E5%99%A8.png

## 构建

`./build.sh` 本地 Linux Theos + LLVM 24 clang/lld（老 clang 的 arm64e 包进
SpringBoard 会安全模式，勿用），出无根 deb 后 `roothide-repack.sh` 转隐根，
均为 gzip。产物在 `dist/`。编译成功不等于真机可用，按真机清单验证。
