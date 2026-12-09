# AutoSkipMVP v0.3

`AutoSkipMVP.dylib` 是本仓库的核心进程内开屏广告静音与自动跳过动态库（纯 Objective-C + ARC，零第三方依赖，编译目标 `arm64` / iOS 15.0+）。

> **合规定位**：本组件仅用于在用户个人设备上开展未越狱 iOS 自动化与广告 SDK 兼容性研究，不分发任何第三方 App 或 `.ipa` 文件。

---

## v0.3 更新要点

- **引擎版本升级为 `v0.3`**：初始化日志输出 `Initialized v0.3 in bundle='...'`。
- **非阻塞顶部灵动胶囊提醒（`AutoSkipToast`）**：发生 L2 静音或 L3 跳过时，在灵动岛/安全区下方弹出极简半透明深色胶囊（`userInteractionEnabled = NO`，停留约 1.6s 自动消失）；同一激活周期多次拦截自动原地聚合刷新（如 `AutoSkip · 已静音 22 次广告` / `AutoSkip · 已跳过开屏`），绝不刷屏且 100% 免被 L3 自扫描；未发生拦截时不显示，可通过 `rules.json` 的 `showToast`（默认 `true`）关闭。
- **L2 高频日志去重聚合**：对 3 秒窗口内连续触发的同类 L2 事件（如重复调用 `CSJSplashAd.loadAdData`）自动折叠并汇总输出 `... (folded xN repeats in X.XXs)`，保持 `autoskip.log` 简洁可读，同时精确累计真实静音总次数。
- **自动维护脱敏体检单 `Documents/AutoSkip/report.txt`**：
  - 始终控制在 10~15 行以内，**不包含沙盒 UUID 绝对路径或用户隐私**；
  - 记录版本、Bundle ID、App/iOS 版本、生效配置源、L2 探测/Hook/静音总数、L3 命中次数与最近命中摘要、以及未知疑似开屏类探针结果。
- **安全未知类探针（Unknown `*Splash*` Probe）**：
  - 在低优先级后台串行队列（`QOS_CLASS_UTILITY`）执行 `objc_copyImageNames` 与 `objc_copyClassNamesForImage`，仅扫描宿主与非系统动态库镜像（自动跳过 `/System/`、`/usr/lib/`、`/Developer/` 及自身插件），筛选包含 `Splash` / `AdSplash` 且不在已知 L2 列表中的前 15 个候选类名；
  - **纯元数据名称读取，绝不调用任何类的 `+initialize` 或 `+load`**。

---

## 目录结构

```text
AutoSkipMVP/
├── src/
│   ├── AutoSkipEngine.m        # L3 视图扫描引擎、日志聚合、report.txt 维护、未知 *Splash* 探针
│   ├── AutoSkipSDKBlocker.h    # L2 商业广告 SDK 安全静音层接口
│   ├── AutoSkipSDKBlocker.m    # L2 主流开屏 SDK 动态探测与安全回调静音实现
│   ├── AutoSkipToast.h         # 非阻塞顶部灵动胶囊提醒接口
│   └── AutoSkipToast.m         # 顶部灵动胶囊聚合提醒与防自扫描实现
├── config/
│   └── rules.example.json      # 自定义规则示例（重命名为 rules.json 放入 AutoSkip/ 目录生效）
├── scripts/
│   └── build_dylib.sh          # macOS 下使用 xcrun clang 直编 arm64 dylib 并校验 install_name
└── README.md
```

---

## 安装与注入

### 主力推荐：LiveContainer 3 步启用

1. 从仓库 **Releases**（或 **Actions** 最新成功运行的 `AutoSkipMVP-dylib` Artifact）获取 `AutoSkipMVP.dylib`。
2. 打开 iPhone「文件」App，将 `AutoSkipMVP.dylib` 放入 LiveContainer 的 `Tweaks` 目录（或目标 App 专属 Tweaks 目录）。
3. 启动目标 App，在 `Documents/AutoSkip/` 下即可查看自动生成的 `report.txt` 与 `autoskip.log`。

### 备选：Sideloadly 注入

1. 在 **Sideloadly** 中拖入你自己的测试 `.ipa`，展开 **Advanced Options**。
2. 在 **Inject dylibs/frameworks** 添加 `AutoSkipMVP.dylib`，并**勾选 `File Sharing`（`UIFileSharingEnabled`）**。
3. 完成签名安装并冷启动目标 App。

---

## 真机实测兼容清单（iPhone 15 Pro Max / iOS 27.3 beta）

| App | 状态 | 说明 |
| --- | :---: | --- |
| **百度网盘** | ✅ | L2 四大 SDK 静音（单次启动静音 22 次）+ L3 兜底 |
| **汽水音乐** | ✅ | L3 视图引擎跳过 |
| **哔哩哔哩** | ✅ | L3 视图引擎命中 `BusinessSplashSkipButton` 跳过 |
| **美团** | ⚠️ | 需搭配 `FixSiriCrash.dylib` 过 Siri 闪退，但存在强网络风控，不建议作为主力目标 |

---

## 诊断文件说明（`Documents/AutoSkip/`）

1. **`report.txt`（推荐直接复制反馈 Issue）**
   - 包含引擎版本、Bundle ID、L2 探测列表、L2 静音总数、L3 命中摘要及 `Unknown Splash Candidates`；
   - 已脱敏处理，不含沙盒绝对路径。
2. **`autoskip.log`（详细流水日志，上限 256 KB 自动轮转）**
   - 包含 `Initialized v0.3`、`L2 SDK detection`、聚合后的 `L2 muted` / `L2 pass-through`、`Hit UIControl` / `Hit GestureView` 及 `Unknown *Splash* probe` 详情。
3. **`rules.json`（可选热加载配置）**
   - 将 `config/rules.example.json` 复制并重命名为 `rules.json` 放入 `Documents/AutoSkip/` 即可生效：
     - `enabled`：总开关（`true` / `false`）
     - `enableSDKBlocker`：是否启用 L2 商业开屏 SDK 安全静音层（默认 `true`）
     - `showToast`：是否启用非阻塞顶部灵动胶囊提醒（默认 `true`）
     - `scanDuration` / `scanInterval` / `cooldownSeconds`：L3 扫描窗口（默认 `6.0s`）、轮询间隔（默认 `0.08s`）、冷却时长（默认 `2.0s`）
     - `maxWidth` / `maxHeight`：候选跳过控件最大宽高限制（默认 `180x80` pt）
     - `enableGestureTap`：是否允许 L3 触发 `UITapGestureRecognizer`（默认 `true`）
     - `disabledBundleIDs`：按 Bundle ID 禁用列表
     - `exactTexts` / `regexPatterns` / `excludeTexts`：精确文本、正则模式与排除词列表
