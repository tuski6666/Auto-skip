# FixSiriCrash

轻量级 iOS 兼容动态库（纯 Objective-C + ARC，零第三方依赖，编译目标 `arm64` / iOS 15.0+），面向 **LiveContainer / SideStore / Sideloadly** 等使用免费 Apple ID 证书侧载运行 App 的环境：对因缺少 `com.apple.developer.siri` entitlement 而触发崩溃的 `Intents.framework` 部分调用进行兼容性降级（相关 Siri 语音功能将不可用）：

```text
*** Terminating app due to uncaught exception 'NSInternalInconsistencyException',
reason: 'Use of the class <INPreferences> from an app requires the entitlement com.apple.developer.siri'
```

与 `AutoSkipMVP.dylib` 职责完全解耦，可独立按需启用。

> **隐私声明**：`FixSiriCrash.dylib` **完全本地离线运行**，不主动发起任何网络请求、不设遥测上报、不收集或上传任何用户数据（宿主 App 与侧载工具自身的联网行为由各自决定）。  
> **合规定位**：本组件以 [MIT 协议](../LICENSE) 开源，仅用于个人设备兼容性研究，**不提供、不分发、不托管任何第三方 App 或 `.ipa` 安装包**。  
> **实测提示**：在 iPhone 15 Pro Max / iOS 27.3 beta 上实测，美团搭配 `FixSiriCrash.dylib` 可避免上述 `INPreferences` 启动闪退并进入首页；宿主存在其他风控限制，未验证后续业务功能，不建议作为侧载主力目标。

## 目录结构

```text
FixSiriCrash/
├── src/
│   └── FixSiriCrash.m        # 核心 Hook 实现（constructor 早期挂载、安全方法探测、@try/@catch 降级）
├── scripts/
│   └── build_dylib.sh        # macOS 下直编 arm64 dylib（-weak_framework Intents）并校验 install_name
└── README.md                 # 原理说明、获取方式与 LiveContainer 使用指南
```

## 核心防护机制

1. **极早期加载与动态兜底**：在 `__attribute__((constructor))` 阶段尽早探测 `INPreferences`，若宿主尚未加载则尝试 `dlopen("/System/Library/Frameworks/Intents.framework/Intents", RTLD_LAZY)`，并监听 `NSBundleDidLoadNotification` 兜底动态加载场景。
2. **无副作用方法探测**：使用 `class_copyMethodList` 遍历类与元类（`object_getClass(cls)`）精准定位方法并校验参数/返回值类型编码，避免触发 `+resolveClassMethod:` / `+resolveInstanceMethod:` 副作用。
3. **双层权限保护（兼容具备 Siri 权限的环境）**：
   - 启动时通过 `SecTaskCopyValueForEntitlement` 检测进程是否包含 `com.apple.developer.siri`，缺失时激活安全降级模式；
   - 若权限状态未知或首次调用原实现抛出 `NSException`，`@try-@catch` 自动拦截并切换至安全降级模式；若进程已具备权限且原实现正常返回，则直接透传原行为。
4. **全链路拦截覆盖**：
   - **`INPreferences`**：类方法 `+siriAuthorizationStatus`、`+requestSiriAuthorization:`、`+siriLanguageCode`、`+sharedPreferences`（异常或降级时返回安全占位实例避免 Swift/ObjC 强解包空指针崩溃），以及实例方法 `siriAuthorizationStatus` / `_siriAuthorizationStatus` / `requestSiriAuthorization:` / `siriLanguageCode`（返回 `INSiriAuthorizationStatusDenied = 2`、主线程异步回调 `handler(2)` 或 `nil`）。
   - **`INVocabulary`**：`+sharedVocabulary` 异常降级返回 `nil`；`setVocabularyStrings:ofType:`、`setVocabulary:ofType:`、`removeAllVocabularyStrings` 异常时安全忽略。
   - **`INInteraction`**：`donateInteractionWithCompletion:` 异常或降级时主线程回调 `NSError`，避免链式调用二次闪退。

## 获取 `FixSiriCrash.dylib`

### 方式一：GitHub Releases / Actions 下载（推荐）

1. 前往仓库 **[Releases](https://github.com/tuski6666/Auto-skip/releases)** 页面直接下载 `FixSiriCrash.dylib`（附带 `SHA256SUMS.txt` 校验文件；产物为未签名 `iOS arm64 / 15.0+` 动态库，由 LiveContainer 加载时签名）；
2. 或打开仓库 **Actions → Build AutoSkipMVP Dylib**，进入最新一次绿色成功运行详情页底部的 **Artifacts** 下载 **`FixSiriCrash-dylib`**。

### 方式二：在 macOS 本地手动编译

```bash
bash FixSiriCrash/scripts/build_dylib.sh
```

输出产物位于 `FixSiriCrash/build/FixSiriCrash.dylib`（`arm64`，iOS 15.0+，`install_name` 为 `@rpath/FixSiriCrash.dylib`）。

## LiveContainer / Sideloadly 使用方式

1. **LiveContainer（推荐）**：在 LiveContainer 的 **Tweaks** 管理页新建文件夹并导入 `FixSiriCrash.dylib`，在目标 App 设置中将 **Tweak Folder** 指向该文件夹（放入全局 `Tweaks` 目录则作用于所有容器 App）。
2. **Sideloadly（备选）**：在 **Advanced Options → Inject dylibs/frameworks** 中按需添加 `FixSiriCrash.dylib`。
3. 如需排查运行日志，可在 Mac 上连接手机打开「控制台（Console.app）」，过滤关键字 **`[FixSiriCrash]`** 查看初始化状态、挂载的方法列表及拦截记录；对外分享任何 Console 日志前请先检查并剔除本机隐私信息。
