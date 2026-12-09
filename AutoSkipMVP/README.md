# AutoSkipMVP v0.2

通用 iOS 进程内开屏广告自动跳过动态库（纯 Objective-C + ARC，无第三方依赖），适用于未越狱高版本 iOS 侧载注入场景。

**v0.2 升级亮点（L2 安全静音 + L3 极速兜底）**：
- **L2 头部商业广告 SDK 安全静音层**（`enableSDKBlocker`，默认开启）：动态探测进程内已加载的主流开屏 SDK（穿山甲 `BUSplashAd`/`CSJSplashAd`/`BUSplashAdView`、百青藤 `BaiduMobAdSplash`、美数 `MSSplashAd`/`MSSplashScreenView`、优量汇 `GDTSplashAd`、快手 `KSSplashAdView`/`KSAdSplashManager`）。仅当确认 `delegate` 存在且响应已知失败/关闭回调时，才在主线程异步派发标准失败/关闭回调并静音开屏，大幅减少“闪一下”；若未匹配到已知回调，自动安全放行原方法交由 L3 兜底，绝不卡死启动页。
- **L3 视图引擎提速**：默认扫描间隔降至 `0.08s`（80ms），窗口延长至 `6.0s`，并新增监听 `UIWindowDidBecomeVisibleNotification` 在开屏窗口显现当帧即时触发扫描（带 30ms 防重入节流）。

## 目录结构

```text
AutoSkipMVP/
├── src/
│   ├── AutoSkipEngine.m        # L3 核心引擎（生命周期+窗口显现监听、80ms极速扫描、规则热加载、分层安全点击、沙盒日志）
│   ├── AutoSkipSDKBlocker.h    # L2 商业广告 SDK 安全静音层接口
│   └── AutoSkipSDKBlocker.m    # L2 主流开屏 SDK 动态探测与安全回调静音实现
├── config/
│   └── rules.example.json      # 自定义规则示例（可复制到手机“文件”App 中使用）
├── scripts/
│   └── build_dylib.sh          # macOS 下使用 xcrun clang 直编 arm64 dylib 并校验 install_name
└── README.md                   # 编译、Sideloadly 注入与真机验收指南
```

根目录工作流文件：`.github/workflows/build-dylib.yml`。

---

## 第一步：推送到 GitHub 自动编译并下载 `.dylib`

### 上传目录结构自查（网页端上传必看）

如果你是把本地 `GITHUB/` 目录下的文件上传到 GitHub，请上传 **`GITHUB/` 里面的内容到仓库根目录**（不要多套一层，也不要漏传文件），上传后在 GitHub 仓库主页应能看到：

```text
仓库根目录/
├── .github/workflows/build-dylib.yml   # 必须在仓库根目录，否则 Actions 无法识别
└── AutoSkipMVP/
    ├── src/AutoSkipEngine.m            # 必须存在
    ├── src/AutoSkipSDKBlocker.h        # 必须存在
    ├── src/AutoSkipSDKBlocker.m        # 必须存在
    ├── scripts/build_dylib.sh          # 必须存在
    ├── config/rules.example.json
    └── README.md
```

> 提示：工作流会自动依次探测 `AutoSkipMVP/scripts/build_dylib.sh`、`scripts/build_dylib.sh` 及 4 层深度内的 `build_dylib.sh`。若触发后提示找不到脚本，请直接查看 Actions 日志打印出的当前目录树，核对是否漏传了 `scripts/build_dylib.sh` 或 `src/AutoSkipEngine.m`。

### 触发编译与下载产物

1. 将上述文件推送到你的 GitHub（任意分支 `push` 均会自动触发，也可以在 GitHub 网页手动触发）：
   - 打开 GitHub 仓库 → **Actions** → **Build AutoSkipMVP Dylib**。
   - 若未自动触发，可点击右侧 **Run workflow** 手动运行。
2. 等待 `macos-latest` 任务完成后，进入该次运行详情页底部的 **Artifacts** 区域。
3. 下载 **`AutoSkipMVP-dylib`** 压缩包，解压后即可得到 `AutoSkipMVP.dylib`。

---

## 第二步：使用 Sideloadly 注入目标 App（以百度网盘为例）

1. 准备好未加密/砸壳的目标 App `.ipa`（例如百度网盘 `.ipa`）和上一步下载的 `AutoSkipMVP.dylib`。
2. 打开 **Sideloadly**，连接 iPhone 并拖入 `.ipa`。
3. 展开 **Advanced Options（高级选项）**：
   - 找到 **Inject dylibs/frameworks**，点击添加 **`AutoSkipMVP.dylib`**。
   - **务必勾选 `File Sharing`（即 `UIFileSharingEnabled`）**！勾选后才能在 iPhone 自带的「文件」App 中直接看到该 App 沙盒里的 `AutoSkip/` 目录，从而查看 `autoskip.log` 日志和放入自定义 `rules.json`。
4. 填写 Apple ID 完成签名并安装到手机（首次使用新签名证书需在手机 **设置 → 通用 → VPN与设备管理** 中信任开发者）。

---

## 第三步：真机验收与日志排查

1. **冷启动测试**：打开注入后的百度网盘或汽水音乐，观察开屏广告是否无闪屏或极速跳过（L2 命中主流 SDK 时直接静音回调；未命中时由 L3 前 6.0 秒每 0.08 秒 + 窗口显现当帧扫描兜底，命中一次后立即停止扫描并进入 2 秒冷却）。
2. **查看诊断日志**：
   - 打开 iPhone 自带的 **「文件」App → 我的 iPhone → 目标 App → `AutoSkip`**。
   - 打开 **`autoskip.log`**，重点检查以下日志：
     - `Initialized v0.2 in bundle='...'`：确认 v0.2 动态库已成功加载；
     - `L2 SDK detection (enableSDKBlocker=1): detected=[...] hooked=[...]`：查看当前 App 实际探测并挂载的商业广告 SDK 类清单；
     - `L2 muted (...)` 或 `L2 pass-through (...)`：查看 L2 是成功安全静音，还是安全放行交给 L3 兜底；
     - `Rules source: ...`：确认当前生效的是内置默认规则还是 `rules.json`；
     - `Hit UIControl:` 或 `Hit GestureView:`：查看 L3 命中控件的类名、文本、坐标尺寸及触发结果。
   - 单文件体积超过 256 KB 时会自动重置轮转，不会无限占用空间。

---

## 第四步：可选自定义规则（`rules.json`）

无需配置即可直接使用内置通用规则（支持 `跳过`、`跳过广告`、`Skip` 及常见倒计时组合，并默认限制最大控件尺寸 `180x80` pt 防止误点全屏广告）。

如需针对特定 App 调整参数或加入禁用名单：

1. 将本仓库中的 `AutoSkipMVP/config/rules.example.json` 复制并重命名为 **`rules.json`**。
2. 根据需要修改字段：
   - `enabled`: 全局总开关（`true` / `false`）
   - `scanDuration` / `scanInterval` / `cooldownSeconds`: 扫描窗口时长、轮询间隔、冷却时间（秒）
   - `maxWidth` / `maxHeight`: 候选控件最大允许宽高（pt）
   - `enableGestureTap`: 是否允许 L3 触发 `UITapGestureRecognizer`（`true` / `false`）
   - `enableSDKBlocker`: 是否启用 L2 商业广告 SDK 安全静音层（默认 `true`；如某 App 出现兼容异常，可单独改为 `false` 退回纯 L3 视图跳过）
   - `disabledBundleIDs`: 按 Bundle ID 禁用自动跳过的列表
   - `exactTexts` / `regexPatterns` / `excludeTexts`: 精确文本、正则模式与排除词列表
3. 通过「文件」App 将 `rules.json` 放入目标 App 的 **`AutoSkip/rules.json`** 目录（对应沙盒 `Documents/AutoSkip/rules.json`）。下次启动或切回前台时会自动热加载；若 JSON 格式有误，会自动安全回退到内置默认规则并在 `autoskip.log` 中记录原因。
