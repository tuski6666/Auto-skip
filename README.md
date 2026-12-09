# AutoSkipMVP v0.3.0

零第三方依赖、纯本地离线运行的 **iOS 进程内开屏广告静音与自动跳过动态库**（纯 Objective-C + ARC，`arm64` / `iOS 15.0+`），支持 **TrollFools / LiveContainer / Feather / Esign / Sideloadly**，**无需越狱，也不必卸载官方原版 App**。

---

## 实机效果演示

<p align="center">
  <img src="docs/demo.gif" width="300" alt="AutoSkipMVP 实机效果演示" />
</p>

<p align="center">
  <sub>真机实测演示（已脱敏）：冷启动自动拦截百度网盘商业开屏 SDK（<code>AutoSkip · 已静音 22 次广告</code>）并跳过哔哩哔哩开屏广告（<code>AutoSkip · 已跳过开屏</code>）。<br/>完整视频：<a href="docs/demo.mp4"><code>docs/demo.mp4</code></a></sub>
</p>

---

## 按你的设备选择最省事的安装方案

不必再被“必须自己砸壳 + 删掉官版”劝退。根据你手头设备的系统环境选择对应路线：

| 适用环境 | 推荐方案 | 所需文件 | 核心优势 |
| --- | --- | --- | --- |
| **高版本未越狱**<br/>（iOS 18–27，**唯一主力推荐**） | **LiveContainer + SideStore 二合一**<br/>+ 桌面快捷图标 | `AutoSkipMVP.dylib`<br/>（可选 `AutoSkipSample.ipa`） | 保留官版不冲突 · 换一次 `.dylib` 全局生效 · 自带续签闭环（详见[续签指南](docs/RENEWAL_GUIDE.md)） |
| **iOS 15–17.0**<br/>（TrollStore 巨魔用户） | **TrollFools** 直接注入 App Store 原版 | `AutoSkipMVP.dylib` | 免脱壳 IPA · 免重签 · 不删官版 · 10 秒搞定<sup>*</sup> |
| **个人签名证书用户**<br/>（无需电脑） | 手机端 **Feather / Esign** 注入 | `AutoSkipMVP.deb` 或 `.dylib` | 全程手机完成 · `.deb` 自带标准 UIKit 注入过滤配置 |
| **电脑侧载备选**<br/>（无证书 / 不用容器） | **Sideloadly** 电脑端注入 | `AutoSkipMVP.dylib` | 免费 Apple ID 可用 · 需配合个人合法测试 `.ipa` |

> <sup>*</sup> 预编译动态库默认部署目标为 `iOS 15.0+`（`arm64`），iOS 15.0–17.0 巨魔设备可直接使用；iOS 14 设备如需使用请自行调低编译脚本中的 `-miphoneos-version-min` 后本地编译。

### 三步低门槛上手底座（新手推荐按顺序走）

1. **先做本地 IPA 体检（零上传、防 iPhone Safari 内存溢出）**：打开 **[AutoSkip IPA 本地体检器](https://tuski6666.github.io/Auto-skip/inspector/)**（或仓库内 [`docs/inspector/`](docs/inspector/index.html)），在手机本地按块流式校验 `arm64`、`cryptid == 0` 脱壳状态以及 L2/L3 开屏命中预测。
2. **用自有测试样例 10 分钟验通环境**：导入仓库自研的极简 5 秒模拟开屏样例 **`AutoSkipSample.ipa`**（可从 Actions `AutoSkipSample-ipa` 下载或通过 AltSource [`docs/altsource.json`](docs/altsource.json) 获取），先确认 `AutoSkipMVP.dylib` 在 LiveContainer 中能秒跳样例开屏，快速隔离“注入环境问题 vs 目标 App 问题”。动态库版本与 SHA-256 见 [`docs/plugins.json`](docs/plugins.json)（插件仍通过 LiveContainer 原生 `Tweaks` 手动导入，不走静默更新）。
3. **配好防过期续签闭环**：阅读 **[LiveContainer + SideStore 二合一续签与恢复指南](docs/RENEWAL_GUIDE.md)**，1 分钟配置“亮屏续签快捷指令 + 第 5 天系统提醒兜底 + 过期电脑侧无损覆盖恢复”。

### 产物获取与完整性校验

前往 **[GitHub Releases](https://github.com/tuski6666/Auto-skip/releases)** 或 **[GitHub Actions 构建产物（Artifacts）](https://github.com/tuski6666/Auto-skip/actions/workflows/build-dylib.yml)** 下载：
- **`AutoSkipMVP.dylib`**：核心未签名 `arm64` 动态库（由加载器/签名工具在安装或加载时签名）。
- **`AutoSkipMVP.deb`**：标准插件包（含 `/Library/MobileSubstrate/DynamicLibraries/AutoSkipMVP.dylib` 与过滤 `com.apple.UIKit` 的 `AutoSkipMVP.plist`），专供 **Feather / Esign** 等手机端工具直接导入。
- **`FixSiriCrash.dylib`**（按需）：仅当目标 App 因缺少 Siri 权限触发 `INPreferences` 启动闪退时再附带。
- **`AutoSkipSample.ipa`**：自有版权极简 5 秒模拟开屏测试样例（纯 Objective-C + UIKit，零第三方依赖），专供 10 分钟快速验证注入环境。
- **`rules.example.json`**（可选）与 **`SHA256SUMS.txt`**：下载后可在同目录执行 `shasum -a 256 -c SHA256SUMS.txt` 校验完整性。

---

## 分路线极简上手步骤

### 路线 A：LiveContainer + SideStore 二合一（iOS 18–27 未越狱唯一主力推荐）

1. 按社区标准流程安装 **LiveContainer + SideStore 二合一**；建议先导入自研样例 **`AutoSkipSample.ipa`** 跑通环境。
2. 在 LiveContainer 的 **Tweaks** 管理页新建文件夹并导入 `AutoSkipMVP.dylib`（直接放入全局 `Tweaks` 目录则换一次 `.dylib` 对容器内所有 App 生效；仅遇 Siri 权限闪退时再按需放入 `FixSiriCrash.dylib`）。
3. 长按目标 App → 打开设置 → 将 **Tweak Folder** 指向该文件夹；利用 LiveContainer 原生「添加到主屏幕」功能生成独立桌面图标。
4. **务必配置续签兜底**：参考 **[二合一专属续签与恢复指南](docs/RENEWAL_GUIDE.md)**，设置亮屏续签快捷指令与第 5 天提醒事项兜底，避免 iOS 27 后台刷新假成功导致第 7 天过期。

### 路线 B：TrollStore + TrollFools（iOS 15–17.0 巨魔设备）

1. 在巨魔设备上安装 **TrollFools**。
2. 打开 TrollFools，直接选中 **App Store 官方原版 App** → 点击注入 → 导入 `AutoSkipMVP.dylib`。
3. **冷启动**目标 App 即可生效。无需脱壳 IPA、无需重签、不丢原版推送与更新；如需关闭直接在 TrollFools 中移除插件。

### 路线 C：Feather / Esign 手机端注入（个人签名证书，无需电脑）

1. 在手机端 **Feather** 或 **Esign** 中导入 `AutoSkipMVP.deb`（或直接导入 `AutoSkipMVP.dylib`）。
2. 选择个人合法测试 `.ipa` → 在注入/插件选项中勾选 `AutoSkipMVP`（如遇 Siri 闪退按需追加 `FixSiriCrash.dylib`）→ 签名安装。
3. 如需修改 `rules.json` 或查看 `report.txt`，请在签名配置中开启文件共享（`UIFileSharingEnabled`）。

### 路线 D：Sideloadly 电脑侧载备选

1. 打开 **Sideloadly**，连接设备并拖入个人合法测试或自研的未加密/已脱壳 `.ipa`。
2. 展开 **Advanced Options**：在 **Inject dylibs/frameworks** 添加 `AutoSkipMVP.dylib`（按需附带 `FixSiriCrash.dylib`），并**务必勾选 `File Sharing`（`UIFileSharingEnabled`）**。
3. 签名安装并信任证书后冷启动测试。

---

## 核心特性与工作原理

AutoSkipMVP 采用 **L2 零闪烁静音 + L3 极速跳过 + 灵动胶囊提醒** 三层轻量架构：

1. **L2 商业开屏 SDK 零闪烁静音（`AutoSkipSDKBlocker`）**
   - 在动态库加载早期通过 `objc/runtime` 探测主流商业开屏 SDK：
     - 穿山甲 / Pangle：`BUSplashAd`、`CSJSplashAd`、`BUSplashAdView`
     - 百青藤 / 百度：`BaiduMobAdSplash`
     - 美数：`MSSplashAd`、`MSSplashScreenView`
     - 优量汇 / 腾讯：`GDTSplashAd`
     - 快手：`KSSplashAdView`、`KSAdSplashManager`
   - 仅在确认宿主 `delegate` 存在且响应已知失败/关闭回调时，才在主线程异步派发标准回调，否则安全放行交由 L3 兜底，避免无回调导致白屏卡死；同时在 3 秒窗口内对高频重复事件折叠计数（`folded xN repeats`）。
2. **L3 极速视图兜底引擎（`AutoSkipEngine`）**
   - 监听应用激活与 `UIWindowDidBecomeVisibleNotification`（`30ms` 防重入节流），在前 `6.0s` 窗口内以 `80ms` 间隔扫描可见窗口。
   - 优先调用 `UIControl` 的 `TouchUpInside`，必要时（`enableGestureTap` 开启）派发单指单击 `UITapGestureRecognizer`，命中后立即停扫并进入 `2.0s` 冷却。
3. **非阻塞灵动胶囊 Toast（`AutoSkipToast`）**
   - 仅在本次激活周期实际发生 L2 静音或 L3 跳过时，才在灵动岛/安全区下方短暂弹出深色半透明胶囊（`userInteractionEnabled = NO`、穿透手势事件、约 `1.6s` 自动滑出，同周期原地聚合计数如 `AutoSkip · 已静音 22 次广告`），通过窗口类型与 `accessibilityIdentifier` 避免被 L3 自扫描；未触发拦截时不显示。
4. **附赠独立补丁：`FixSiriCrash.dylib`**
   - 面向免费 Apple ID 侧载环境，对缺少 `com.apple.developer.siri` entitlement 时触发启动闪退的 `Intents.framework`（`INPreferences` / `INVocabulary` / `INInteraction`）部分调用进行兼容性降级（相关 Siri 语音功能将不可用）。与主库完全解耦，按需注入。

---

## 自定义配置与实测兼容清单

### 热加载配置（`Documents/AutoSkip/rules.json`）

在目标 App 数据目录的 **`Documents/AutoSkip/`** 下放入 `rules.json` 并冷启动即可生效（完整模板见 [`AutoSkipMVP/config/rules.example.json`](AutoSkipMVP/config/rules.example.json)）：

- **一键关闭顶部胶囊提醒**：新建或编辑 `rules.json`，仅写入以下最小内容即可（可在 `report.txt` 中确认 `showToast=0`）：
  ```json
  {
    "showToast": false
  }
  ```
- **常用可调字段**：`enabled`（总开关）、`enableSDKBlocker`（L2 开关）、`showToast`（胶囊开关）、`scanDuration`（默认 `6.0s`）、`scanInterval`（默认 `0.08s`）、`cooldownSeconds`（默认 `2.0s`）、`maxWidth` / `maxHeight`（默认 `180x80` pt）、`enableGestureTap`、`disabledBundleIDs`、`exactTexts`、`regexPatterns`、`excludeTexts`。详细说明见 [`AutoSkipMVP/README.md`](AutoSkipMVP/README.md)。

### 真机实测兼容清单

以下记录基于 **iPhone 15 Pro Max / iOS 27.3 beta**（LiveContainer 环境，`v0.3.0` 实测结果，实际表现可能随宿主版本与广告策略变化）：

| 目标 App | 实测状态 | 观测记录与备注 |
| --- | :---: | --- |
| **百度网盘** | ✅ | 冷启动触发 **L2 商业开屏 SDK 静音（单次启动静音 22 次）+ L3 兜底**，开屏广告被拦截/跳过 |
| **汽水音乐** | ✅ | 冷启动触发 **L3 视图引擎**快速命中跳过控件 |
| **哔哩哔哩** | ✅ | 冷启动触发 **L3 视图引擎**命中 `BusinessSplashSkipButton` 跳过 |
| **美团** | ⚠️ | 搭配 `FixSiriCrash.dylib` 可避免 `INPreferences` 启动闪退并进入首页；宿主存在其他风控限制，未验证后续业务功能，**不建议作为侧载主力目标** |

---

## 如何反馈新 App 适配

### 1. 导出脱敏体检单 `report.txt`（⚠️ 严禁公开 `autoskip.log`）

遇到未跳过的开屏广告时，打开目标 App 数据目录的 **`Documents/AutoSkip/report.txt`**：
- `report.txt` 固定控制在 12 行以内，已过滤沙盒 UUID 绝对路径，汇总引擎版本、Bundle ID、L2 探测/静音计数、L3 命中摘要，以及后台串行队列（`QOS_CLASS_UTILITY`）仅通过元数据读取的未知 `*Splash*` 类名（最多前 15 个，**不触发任何类的 `+initialize` 或 `+load`**）。
- **提交 Issue 前请务必先预览文件内容，确认仅复制你愿意公开的字段**，并附带复现步骤与注入方式（TrollFools / LiveContainer / Feather 等）。
- **⚠️ 严禁公开或上传 `autoskip.log`**：该本地流水日志可能包含容器沙盒 UUID 绝对路径，仅供本机排查使用。

### 2. 本地批量 `.ipa` SDK 普查工具（`tools/scan_ipa_sdks.py`）

纯 Python 3 标准库流式扫描脚本（支持 Windows / macOS / Linux，完全本地离线运行），可快速统计单个或整批 `.ipa` 命中的已支持 L2 SDK、未覆盖商业广告 SDK（GroMore、TopOn/AnyThink、Sigmob/Wind、Google AdMob、京东联盟、阿里妈妈等）及高频疑似 `*Splash*` 类名：

```bash
# 扫描单个 .ipa
python3 tools/scan_ipa_sdks.py /path/to/app.ipa

# 批量扫描目录并导出 Markdown 报告（分享前请检查并剔除本地敏感路径或包信息）
python3 tools/scan_ipa_sdks.py /path/to/ipas/ -m sdk_survey.md -v
```

---

## 项目结构、本地编译与合规声明

### 仓库结构

```text
.
├── LICENSE                             # MIT 开源许可证
├── .github/workflows/
│   ├── build-dylib.yml                 # macOS Runner 编译 dylib/.deb/AutoSkipSample.ipa + 生成清单 + Tag 发版
│   └── deploy-pages.yml                # GitHub Pages 自动构建与部署（IPA 体检页 + AltSource/插件清单）
├── docs/
│   ├── index.html                      # GitHub Pages 工具箱入口
│   ├── inspector/                      # 纯前端本地 IPA 体检器（File.slice 流式 ZIP + Mach-O + SDK 预测）
│   ├── RENEWAL_GUIDE.md                # LiveContainer + SideStore 二合一专属续签、第 5 天提醒与无损恢复指南
│   ├── altsource.json                  # AltSource 源（仅托管自有版权 AutoSkipSample.ipa）
│   ├── plugins.json                    # 轻量插件清单（版本、SHA-256 与手动 Tweaks 导入说明）
│   └── demo.gif / demo.mp4             # README 实机演示动图与脱敏视频
├── SampleApp/
│   ├── src/                            # 自研自有版权 5 秒模拟开屏测试 App（纯 ObjC + UIKit）
│   ├── resources/Info.plist
│   ├── scripts/build_sample_ipa.sh     # macOS 无证书编译并打包 AutoSkipSample.ipa
│   └── README.md
├── AutoSkipMVP/
│   ├── src/
│   │   ├── AutoSkipEngine.m            # L3 引擎、日志聚合、report.txt 生成与未知 *Splash* 探针
│   │   ├── AutoSkipSDKBlocker.h
│   │   ├── AutoSkipSDKBlocker.m        # L2 商业开屏 SDK 探测与安全回调静音
│   │   ├── AutoSkipToast.h
│   │   └── AutoSkipToast.m             # 非阻塞顶部灵动胶囊聚合提醒（防自扫描、可配置开关）
│   ├── config/rules.example.json       # 可选自定义规则模板
│   ├── scripts/
│   │   ├── build_dylib.sh              # macOS 本地编译 AutoSkipMVP.dylib
│   │   └── package_deb.sh              # macOS/Linux 标准 ar+tar 打包 AutoSkipMVP.deb
│   └── README.md                       # 参数明细与日志排障说明
├── FixSiriCrash/
│   ├── src/FixSiriCrash.m              # Intents/Siri 缺失权限兼容性降级库
│   ├── scripts/build_dylib.sh
│   └── README.md
└── tools/
    ├── scan_ipa_sdks.py                # 纯 Python 3 本地批量 IPA 广告 SDK 与 *Splash* 类普查工具
    └── generate_manifests.py           # 生成 altsource.json 与 plugins.json 清单
```

### macOS 本地编译与打包

```bash
bash AutoSkipMVP/scripts/build_dylib.sh
bash AutoSkipMVP/scripts/package_deb.sh
bash FixSiriCrash/scripts/build_dylib.sh
bash SampleApp/scripts/build_sample_ipa.sh
```

### 隐私承诺与开源合规免责声明

- **隐私承诺（100% 离线）**：本项目的动态库（`AutoSkipMVP.dylib`、`FixSiriCrash.dylib`）、本地扫描工具（`tools/scan_ipa_sdks.py`）以及网页端 **[IPA 本地体检器](docs/inspector/index.html)** 均**完全本地离线运行**，**不主动发起任何网络请求、不设遥测上报、不收集或上传任何用户数据**（宿主 App 与侧载工具自身的联网行为由各自决定）。
- **开源合规与免责声明**：本仓库以 [MIT 协议](LICENSE) 公开发布项目源码、构建脚本、配置示例（`rules.example.json`）、自有版权极简测试样例（`SampleApp` / `AutoSkipSample.ipa`）及自研编译产物（`.dylib` / `.deb`），**不提供、不分发、不托管任何第三方商业 App 的 `.ipa` 安装包或砸壳文件**。请仅用于个人合法获取的测试包或自研 App 兼容性研究。
