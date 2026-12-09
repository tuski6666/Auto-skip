# AutoSkipSample（自有版权极简假开屏测试样例 App）

`AutoSkipSample` 是本仓库自研、零第三方依赖、纯 Objective-C + UIKit 编写的极简测试 App（Bundle ID：`com.tuski6666.autoskipsample`，目标架构 `arm64`，`iOS 15.0+`）。

## 设计目的：10 分钟隔离“环境故障 vs 目标 App 故障”

首次在 **LiveContainer + SideStore 二合一** 中启用 `AutoSkipMVP.dylib` 时，建议先安装本样例：
1. **未注入状态验证**：直接启动，会展示一个 5 秒模拟开屏广告页（右上角带标准 `UIButton`「跳过 5」倒计时），可等待 5 秒自然结束或手动点击右上角「跳过」进入主页（冷启动卡片将显示 `ℹ️ 未检测到 AutoSkipMVP.dylib（对照模式）`），底部可点击「预览原版 5 秒开屏（对照效果）」。
2. **已注入状态验证**：在 LiveContainer 中为 `AutoSkipSample` 启用含 `AutoSkipMVP.dylib` 的 **Tweak Folder** 后冷启动：
   - 若开屏在 ~0.3 秒内被自动点掉并弹出顶部灵动胶囊（`AutoSkip · 已跳过开屏`），主页顶部冷启动卡片将锁定显示 `✅ 冷启动验收通过（已自动跳过，耗时 X.XXs）`，说明 **LiveContainer + `AutoSkipMVP.dylib` 运行环境 100% 正常**；
   - 后续点击主页底部的「预览原版 5 秒开屏（对照效果）」仅在下方独立展示「最近一次对照预览」结果，绝不覆盖冷启动验收结果；
   - 若某第三方 App 无法跳过而 `AutoSkipSample` 正常跳过，则可确认问题出在目标 App 的特殊框架/风控/广告 SDK，而非你的侧载环境。

## macOS 本地编译

```bash
bash SampleApp/scripts/build_sample_ipa.sh
```

产出位于 `SampleApp/build/AutoSkipSample.ipa`（无证书 ad-hoc 签名、`cryptid` 未加密，仅包含自有版权极简演示代码）。
