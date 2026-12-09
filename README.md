# AutoSkipMVP v0.3

中立、通用的**未越狱 iOS 进程内自动化与开屏广告静音开源框架**（纯 Objective-C + ARC，零第三方依赖），面向自签/容器侧载（LiveContainer / SideStore / Sideloadly）研究与个人设备体验优化。

> **合规声明**：本仓库仅提供开源动态库源码、编译脚本、配置示例与本地静态普查工具，**不提供、不分发、不托管任何第三方商业 App 的 `.ipa` 安装包或砸壳文件**。请仅用于个人合法获取的测试包或自研 App 兼容性研究。

---

## v0.3 核心架构与能力

AutoSkipMVP 采用 **L2 静音 + L3 兜底 + 脱敏反馈闭环** 三层轻量架构：

1. **L2 商业开屏 SDK 零闪烁静音层（`AutoSkipSDKBlocker`）**
   - 在动态库早期加载阶段纯通过 `objc/runtime` 探测已加载的主流商业开屏 SDK：
     - 穿山甲 / Pangle：`BUSplashAd`、`CSJSplashAd`、`BUSplashAdView`
     - 百青藤 / 百度：`BaiduMobAdSplash`
     - 美数：`MSSplashAd`、`MSSplashScreenView`
     - 优量汇 / 腾讯：`GDTSplashAd`
     - 快手：`KSSplashAdView`、`KSAdSplashManager`
   - 仅当确认宿主 `delegate` 存在且响应已知失败/关闭回调时，才在主线程异步派发标准失败/关闭回调；否则安全放行原实现并交由 L3 兜底，避免启动卡死。
   - **v0.3 日志去重聚合**：同一 L2 事件在 3 秒时间窗口内自动折叠计数输出（例如 `... (folded x10 repeats in 0.85s)`），避免连续刷屏。
   - **v0.3 非阻塞顶部灵动胶囊提醒（`AutoSkipToast`）**：仅当本次激活周期实际发生 L2 静音或 L3 跳过时，在灵动岛/安全区下方弹出极简半透明深色胶囊（`userInteractionEnabled = NO`，完全不阻挡操作，约 1.6s 后自动滑出消失），同一周期内多次拦截原地聚合刷新（如 `AutoSkip · 已静音 22 次广告`），绝不刷屏；可通过 `rules.json` 的 `showToast` 开关控制（默认 `true`）。

2. **L3 极速视图兜底引擎（`AutoSkipEngine`）**
   - 监听应用激活与 `UIWindowDidBecomeVisibleNotification`（30ms 防重入节流），在前 `6.0s` 窗口内以 `80ms` 间隔扫描可见窗口。
   - 分层安全触发：优先调用 `UIControl` 的 `TouchUpInside`，其次在 `enableGestureTap` 开启时安全派发单指单击 `UITapGestureRecognizer`，命中后立即停扫并进入 `2.0s` 冷却。
   - 支持通过沙盒 `Documents/AutoSkip/rules.json` 热加载自定义参数、精确词、正则、排除词与 `disabledBundleIDs`。

3. **脱敏体检单与安全未知类探针（v0.3 新增）**
   - 自动维护 **`Documents/AutoSkip/report.txt`**（固定 12 行以内，**不含沙盒 UUID 绝对路径、不含用户隐私**），汇总引擎版本、Bundle ID、iOS 版本、L2 探测与静音总数、L3 命中摘要以及未知开屏类探针结果。
   - **安全探针机制**：在低优先级后台串行队列（`QOS_CLASS_UTILITY`）使用 `objc_copyImageNames` / `objc_copyClassNamesForImage` 仅扫描非系统镜像（跳过 `/System/`、`/usr/lib/`、`/Developer/`），筛选包含 `Splash` / `AdSplash` 且不在已知 L2 列表中的类名（最多前 15 个），**绝不触发任何类的 `+initialize` 或 `+load`**。

4. **附赠兼容组件：`FixSiriCrash.dylib`**
   - 专为免费 Apple ID 侧载环境设计的轻量兼容库，解决因缺少 `com.apple.developer.siri` 权限导致的 `INPreferences` / `Intents.framework` 启动闪退。与 `AutoSkipMVP.dylib` 完全解耦，可按需注入。

---

## 仓库结构

```text
.
├── .github/workflows/build-dylib.yml   # macOS ARM64 云端编译 + v* Tag 自动发版 (含 SHA256SUMS.txt)
├── AutoSkipMVP/
│   ├── src/
│   │   ├── AutoSkipEngine.m            # L3 引擎、日志聚合、report.txt 生成与未知 *Splash* 探针
│   │   ├── AutoSkipSDKBlocker.h
│   │   ├── AutoSkipSDKBlocker.m        # L2 商业开屏 SDK 探测与安全回调静音
│   │   ├── AutoSkipToast.h
│   │   └── AutoSkipToast.m             # 非阻塞顶部灵动胶囊聚合提醒（防自扫描、可配置开关）
│   ├── config/rules.example.json       # 可选自定义规则模板
│   ├── scripts/build_dylib.sh          # macOS 本地直编脚本
│   └── README.md                       # AutoSkipMVP 详细参数与日志排障说明
├── FixSiriCrash/
│   ├── src/FixSiriCrash.m              # Intents/Siri 缺失权限兜底兼容库
│   ├── scripts/build_dylib.sh
│   └── README.md
└── tools/
    └── scan_ipa_sdks.py                # 纯 Python 3 本地批量 IPA 广告 SDK 与 *Splash* 类普查工具
```

---

## 获取 `.dylib` 产物

- **方式 A（推荐）**：前往本仓库 **Releases** 页面下载对应版本附带的 `AutoSkipMVP.dylib`、`FixSiriCrash.dylib`、`rules.example.json`，并核对 `SHA256SUMS.txt`。
- **方式 B**：前往仓库 **Actions → Build AutoSkipMVP Dylib**，进入任意绿色成功运行的构建详情页底部 **Artifacts** 下载 `AutoSkipMVP-dylib` 与 `FixSiriCrash-dylib`。
- **方式 C（macOS 本地编译）**：
  ```bash
  ./AutoSkipMVP/scripts/build_dylib.sh
  ./FixSiriCrash/scripts/build_dylib.sh
  ```

---

## 极速上手指南

### 主力推荐：LiveContainer 3 步上手

1. **放入动态库**：在 iPhone「文件」App 中打开 **LiveContainer** 的 **`Tweaks`** 目录（全局或目标 App 专属目录），放入 `AutoSkipMVP.dylib`（仅遇 Siri 权限闪退时再按需放入 `FixSiriCrash.dylib`）。
2. **开启注入并启动**：在 LiveContainer 中打开目标 App，冷启动即可生效（无需重新签名打包 `.ipa`）。
3. **查看脱敏体检单**：在「文件」App → LiveContainer 对应 App 的 **`Documents/AutoSkip/`** 下查看 `report.txt` 与 `autoskip.log`；如需自定义规则，将 `rules.example.json` 改名为 `rules.json` 放入同一目录即可热加载。

### 备选方案：Sideloadly 注入

1. 打开 **Sideloadly**，连接设备并拖入你自己的未加密/已脱壳测试 `.ipa`。
2. 展开 **Advanced Options**：
   - 在 **Inject dylibs/frameworks** 中添加 `AutoSkipMVP.dylib`（如遇 Siri 闪退可一并添加 `FixSiriCrash.dylib`）。
   - **务必勾选 `File Sharing`（`UIFileSharingEnabled`）**，否则无法在「文件」App 中直接读取 `AutoSkip/report.txt` 与放入 `rules.json`。
3. 签名安装后信任开发者证书并冷启动测试。

---

## 真机实测兼容清单

测试环境：**iPhone 15 Pro Max / iOS 27.3 beta**（LiveContainer 侧载实测记录）：

| 目标 App | 实测状态 | 表现与备注 |
| --- | :---: | --- |
| **百度网盘** | ✅ | **L2 四大 SDK 静音（实测单次启动静音 22 次）+ L3 兜底**，开屏稳定拦截/跳过 |
| **汽水音乐** | ✅ | **L3 跳过**，冷启动开屏快速命中跳过控件 |
| **哔哩哔哩** | ✅ | **L3 跳过**，真机实测命中 `BusinessSplashSkipButton` 稳定跳过 |
| **美团** | ⚠️ | **需搭配 `FixSiriCrash.dylib` 通过 Siri 闪退**，但宿主存在强网络风控，**不建议作为主力目标** |

---

## 批量 IPA 普查与社区反馈闭环

### 1. 本地批量扫描 `.ipa`（决定下一版 L2 适配优先级）

使用纯 Python 3 标准库脚本 `tools/scan_ipa_sdks.py`（支持 Windows / macOS / Linux，流式读取不占大内存）：

```bash
# 扫描单个 .ipa
python3 tools/scan_ipa_sdks.py /path/to/app.ipa

# 批量扫描目录并导出 Markdown 统计报告
python3 tools/scan_ipa_sdks.py /path/to/ipas/ -m sdk_survey.md -v
```

脚本会统计每个 App 命中的已支持 L2 SDK、未被覆盖的商业广告 SDK（如 GroMore、TopOn/AnyThink、Sigmob/Wind、Google AdMob、京东联盟、阿里妈妈等）以及高频疑似 `*Splash*` 类名。

### 2. 复制 `report.txt` 反馈新 App

当遇到未跳过的开屏广告时，请直接在手机「文件」App 打开对应 App 的 **`Documents/AutoSkip/report.txt`**，全选复制其 10~15 行脱敏体检单内容并提交 GitHub Issue（已自动剔除沙盒 UUID 路径与个人数据，请勿粘贴含账号信息的额外截图）。
