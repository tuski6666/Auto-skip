# AutoSkipSample（自有版权极简假开屏测试样例 App）

`AutoSkipSample` 是本仓库自研、零第三方依赖、纯 Objective-C + UIKit 编写的极简测试 App（Bundle ID：`com.tuski6666.autoskipsample`，目标架构 `arm64`，`iOS 15.0+`）。

## 设计目的：10 分钟隔离“环境故障 vs 目标 App 故障”

首次在 **LiveContainer + SideStore 二合一** 中启用 `AutoSkipMVP.dylib` 时，建议先安装本样例：
1. **未注入状态验证**：直接启动，会展示一个 5 秒模拟开屏广告页（右上角带标准 `UIButton`「跳过 5」倒计时），5 秒后自动进入「测试通过」主页，底部可点击「重新触发开屏」。
2. **已注入状态验证**：在 LiveContainer 中为 `AutoSkipSample` 启用含 `AutoSkipMVP.dylib` 的 **Tweak Folder** 后冷启动：
   - 若开屏在 ~0.3 秒内被自动点掉并弹出顶部灵动胶囊（`AutoSkip · 已跳过开屏`），说明 **LiveContainer + `AutoSkipMVP.dylib` 运行环境 100% 正常**；
   - 若某第三方 App 无法跳过而 `AutoSkipSample` 正常跳过，则可确认问题出在目标 App 的特殊框架/风控/广告 SDK，而非你的侧载环境。

## macOS 本地编译

```bash
bash SampleApp/scripts/build_sample_ipa.sh
```

产出位于 `SampleApp/build/AutoSkipSample.ipa`（无证书 ad-hoc 签名、`cryptid` 未加密，仅包含自有版权极简演示代码）。
