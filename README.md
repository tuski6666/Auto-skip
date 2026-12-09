# AutoSkipMVP v0.3.0

中立、通用的**未越狱 iOS 进程内自动化与开屏广告静音开源框架**（纯 Objective-C + ARC，零第三方依赖），面向 **LiveContainer / SideStore / Sideloadly** 等自签/容器侧载环境的个人设备体验优化与兼容性研究。

> **隐私声明**：本项目的动态库（`AutoSkipMVP.dylib`、`FixSiriCrash.dylib`）与本地静态扫描工具（`tools/scan_ipa_sdks.py`）均**完全本地离线运行**，**不主动发起任何网络请求、不设遥测上报、不收集或上传任何用户数据**（宿主 App 与侧载工具自身的联网行为由各自决定）。  
> **合规声明**：本仓库以 [MIT 协议](LICENSE) 公开发布项目源码、编译产物（`.dylib`）与配置示例（`rules.example.json`），**不提供、不分发、不托管任何第三方商业 App 的 `.ipa` 安装包或砸壳文件**。请仅用于个人合法获取的测试包或自研 App 兼容性研究。

---

## 实机效果演示

<p align="center">
  <img src="docs/demo.gif" width="300" alt="AutoSkipMVP 实机效果演示" />
</p>

<p align="center">
  <sub>真机实测演示（已脱敏）：冷启动自动拦截百度网盘商业开屏 SDK（<code>AutoSkip · 已静音 22 次广告</code>）并跳过哔哩哔哩开屏广告（<code>AutoSkip · 已跳过开屏</code>）。<br/>完整视频：<a href="docs/demo.mp4"><code>docs/demo.mp4</code></a></sub>
</p>

---

## 1 分钟极速上手（LiveContainer）

### 1. 从 Releases 下载

前往本仓库 **[GitHub Releases](https://github.com/tuski6666/Auto-skip/releases)** 下载最新版本（`v0.3.0`）的 Assets：
- 必选：**`AutoSkipMVP.dylib`**（未签名 `iOS arm64` 动态库，最低支持 `iOS 15.0`，由 LiveContainer 加载时自动签名）
- 可选：**`rules.example.json`**（仅当需要关闭顶部胶囊提醒或自定义规则时下载）
- 按需：**`FixSiriCrash.dylib`**（仅当目标 App 因缺少 Siri 权限触发 `INPreferences` 启动闪退时再按需下载）
- 校验：`SHA256SUMS.txt`（下载后可在同目录执行 `shasum -a 256 -c SHA256SUMS.txt` 核对完整性）

### 2. 放入 LiveContainer 启用

1. 在 LiveContainer 的 **Tweaks** 管理页新建一个文件夹，通过「文件」App 或导入功能放入 `AutoSkipMVP.dylib`（仅遇 Siri 权限闪退时再按需放入 `FixSiriCrash.dylib`）。
2. 在 LiveContainer 中长按目标 App → 打开设置 → 将 **Tweak Folder** 指向刚才创建的文件夹。
   > 说明：若直接放入全局 `Tweaks` 目录，则会对所有容器内 App 生效。
3. **冷启动**目标 App 即可生效（无需重新签名打包 `.ipa`）。如需移除，取消该 App 的 Tweak Folder 选择或删除对应 `.dylib` 后冷启动即可。

### 3. 开关顶部胶囊提醒（`showToast`）

- **默认开启**：仅当本次激活周期内实际触发 L2 静音或 L3 跳过时，才会在灵动岛/安全区下方弹出极简半透明深色胶囊（`userInteractionEnabled = NO`，不拦截任何手势，停留约 `1.6s` 自动滑出消失；同周期内多次拦截原地聚合计数，如 `AutoSkip · 已静音 22 次广告`）。未发生拦截时不显示。
- **如需关闭**：在 LiveContainer 中打开目标 App 数据目录的 **`Documents/AutoSkip/`**，新建或编辑 `rules.json`（也可将 `rules.example.json` 改名为 `rules.json` 放入并修改对应字段），写入以下最小配置后冷启动一次即可（可在 `report.txt` 中确认 `showToast=0`）：
  ```json
  {
    "showToast": false
  }
  ```

### 4. 使用 `report.txt` 反馈新 App（⚠️ 隐私提醒）

当遇到未跳过的开屏广告时，请打开目标 App 数据目录的 **`Documents/AutoSkip/report.txt`**：
1. `report.txt` 固定控制在 12 行以内，已过滤沙盒 UUID 绝对路径，汇总引擎版本、Bundle ID、L2 探测/静音计数、L3 命中摘要及未知 `*Splash*` 类名。
2. **请先预览文件内容，确认仅提交你愿意公开的诊断字段**（例如确认 Bundle ID、App 版本、时间戳可公开），再复制到 GitHub Issue，并附带复现步骤与 LiveContainer 版本。
3. **⚠️ 切勿直接公开 `autoskip.log`**：该详细流水日志可能包含容器沙盒 UUID 绝对路径，仅供本机排查使用，请勿上传至公开 Issue 或截图分享。

---

## 真机实测兼容清单

以下记录基于 **iPhone 15 Pro Max / iOS 27.3 beta**（LiveContainer 侧载环境，`v0.3.0` 对应源码实测观测结果，实际表现可能随宿主版本与广告下发策略变化）：

| 目标 App | 实测状态 | 观测记录与备注 |
| --- | :---: | --- |
| **百度网盘** | ✅ | 冷启动触发 **L2 商业开屏 SDK 静音（实测单次启动静音 22 次）+ L3 兜底**，开屏广告被拦截/跳过 |
| **汽水音乐** | ✅ | 冷启动触发 **L3 视图引擎**快速命中跳过控件 |
| **哔哩哔哩** | ✅ | 冷启动触发 **L3 视图引擎**命中 `BusinessSplashSkipButton` 跳过 |
| **美团** | ⚠️ | 实测搭配 `FixSiriCrash.dylib` 可避免 `INPreferences` 启动闪退并进入首页；宿主存在其他风控限制，未验证后续业务功能，**不建议作为侧载主力目标** |

---

## 核心架构与能力（v0.3.0）

AutoSkipMVP 采用 **L2 静音 + L3 兜底 + 脱敏体检反馈** 三层轻量架构：

1. **L2 商业开屏 SDK 静音层（`AutoSkipSDKBlocker`）**
   - 在动态库早期加载阶段通过 `objc/runtime` 探测已加载的主流商业开屏 SDK：
     - 穿山甲 / Pangle：`BUSplashAd`、`CSJSplashAd`、`BUSplashAdView`
     - 百青藤 / 百度：`BaiduMobAdSplash`
     - 美数：`MSSplashAd`、`MSSplashScreenView`
     - 优量汇 / 腾讯：`GDTSplashAd`
     - 快手：`KSSplashAdView`、`KSAdSplashManager`
   - 仅当确认宿主 `delegate` 存在且响应已知失败/关闭回调时，才在主线程异步派发标准失败/关闭回调；否则放行原实现并交由 L3 兜底，尽量避免无回调导致界面卡死。
   - **L2 日志去重聚合**：同一 L2 事件在 3 秒时间窗口内自动折叠计数输出（例如 `... (folded x10 repeats in 0.85s)`）。
   - **非阻塞顶部灵动胶囊提醒（`AutoSkipToast`）**：穿透事件窗口（`pointInside:NO`、`hitTest:nil`），通过 `accessibilityIdentifier` 与窗口类型双重标记避免被 L3 自扫描。

2. **L3 极速视图兜底引擎（`AutoSkipEngine`）**
   - 监听应用激活与 `UIWindowDidBecomeVisibleNotification`（`30ms` 防重入节流），在前 `6.0s` 窗口内以 `80ms` 间隔扫描可见窗口。
   - 分层触发：优先调用 `UIControl` 的 `TouchUpInside`，其次在 `enableGestureTap` 开启时派发单指单击 `UITapGestureRecognizer`，命中后立即停扫并进入 `2.0s` 冷却。
   - 支持通过 `Documents/AutoSkip/rules.json` 热加载自定义参数、精确词、正则、排除词与 `disabledBundleIDs`。

3. **脱敏体检单与安全未知类探针**
   - 自动维护 `Documents/AutoSkip/report.txt`（12 行以内，路径字段经过脱敏过滤）。
   - 在低优先级后台串行队列（`QOS_CLASS_UTILITY`）使用 `objc_copyImageNames` / `objc_copyClassNamesForImage` 仅扫描非系统镜像（跳过 `/System/`、`/usr/lib/`、`/Developer/`），筛选包含 `Splash` / `AdSplash` 且不在已知 L2 列表中的类名（最多前 15 个），**仅读取元数据名称，不触发任何类的 `+initialize` 或 `+load`**。

4. **独立兼容组件：`FixSiriCrash.dylib`**
   - 面向免费 Apple ID 侧载环境，对缺少 `com.apple.developer.siri` entitlement 时触发崩溃的 `Intents.framework`（`INPreferences` / `INVocabulary` / `INInteraction`）部分调用进行兼容性降级，使 App 免于启动即闪退（相关 Siri 语音功能将不可用）。与 `AutoSkipMVP.dylib` 完全解耦，可按需注入。

---

## 仓库结构

```text
.
├── LICENSE                             # MIT 开源许可证
├── .github/workflows/build-dylib.yml   # macOS Intel runner (macos-15-intel) 交叉编译 iOS arm64 + v* Tag 自动发版
├── docs/                               # README 实机演示动图与脱敏视频（demo.gif / demo.mp4）
├── AutoSkipMVP/
│   ├── src/
│   │   ├── AutoSkipEngine.m            # L3 引擎、日志聚合、report.txt 生成与未知 *Splash* 探针
│   │   ├── AutoSkipSDKBlocker.h
│   │   ├── AutoSkipSDKBlocker.m        # L2 商业开屏 SDK 探测与安全回调静音
│   │   ├── AutoSkipToast.h
│   │   └── AutoSkipToast.m             # 非阻塞顶部灵动胶囊聚合提醒（防自扫描、可配置开关）
│   ├── config/rules.example.json       # 可选自定义规则模板
│   ├── scripts/build_dylib.sh          # macOS 本地编译脚本
│   └── README.md                       # AutoSkipMVP 详细参数与日志排障说明
├── FixSiriCrash/
│   ├── src/FixSiriCrash.m              # Intents/Siri 缺失权限兼容性降级库
│   ├── scripts/build_dylib.sh
│   └── README.md
└── tools/
    └── scan_ipa_sdks.py                # 纯 Python 3 本地批量 IPA 广告 SDK 与 *Splash* 类普查工具
```

---

## 进阶用法：其他获取方式、侧载与本地扫描

### 其他获取 `.dylib` 产物方式

- **GitHub Actions Artifacts**：前往仓库 **Actions → Build AutoSkipMVP Dylib**，进入任意绿色成功运行的构建详情页底部 **Artifacts** 下载 `AutoSkipMVP-dylib` 与 `FixSiriCrash-dylib`。
- **macOS 本地编译**：
  ```bash
  bash AutoSkipMVP/scripts/build_dylib.sh
  bash FixSiriCrash/scripts/build_dylib.sh
  ```

### 备选侧载方案：Sideloadly 注入

1. 打开 **Sideloadly**，连接设备并拖入个人合法测试或自研的未加密/已脱壳 `.ipa`。
2. 展开 **Advanced Options**：
   - 在 **Inject dylibs/frameworks** 中添加 `AutoSkipMVP.dylib`（如遇 Siri 权限闪退可一并添加 `FixSiriCrash.dylib`）。
   - **务必勾选 `File Sharing`（`UIFileSharingEnabled`）**，否则无法在「文件」App 中直接读取 `AutoSkip/report.txt` 与放入 `rules.json`。
3. 签名安装后信任开发者证书并冷启动测试。

### 本地批量扫描 `.ipa`（辅助社区适配优先级）

使用纯 Python 3 标准库脚本 `tools/scan_ipa_sdks.py`（支持 Windows / macOS / Linux，流式读取且完全本地离线运行）：

```bash
# 扫描单个 .ipa
python3 tools/scan_ipa_sdks.py /path/to/app.ipa

# 批量扫描目录并导出 Markdown 统计报告（分享前请先检查报告中的本地文件路径或 Bundle 信息）
python3 tools/scan_ipa_sdks.py /path/to/ipas/ -m sdk_survey.md -v
```

脚本会统计每个 App 命中的已支持 L2 SDK、未被覆盖的商业广告 SDK（如 GroMore、TopOn/AnyThink、Sigmob/Wind、Google AdMob、京东联盟、阿里妈妈等）以及高频疑似 `*Splash*` 类名。
