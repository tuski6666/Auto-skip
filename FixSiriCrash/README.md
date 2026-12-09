# FixSiriCrash

轻量级 iOS 兼容动态库（纯 Objective-C + ARC，零第三方依赖），专门修复使用免费 Apple ID 证书在 **LiveContainer / SideStore / Sideloadly** 等环境中侧载运行 App 时，因缺少 `com.apple.developer.siri` entitlement 导致的 `Intents.framework` 启动闪退：

```text
*** Terminating app due to uncaught exception 'NSInternalInconsistencyException',
reason: 'Use of the class <INPreferences> from an app requires the entitlement com.apple.developer.siri'
```

与 `AutoSkipMVP.dylib` 职责完全解耦，可独立按需启用。

> **实测提示**：在 iPhone 15 Pro Max / iOS 27.3 beta 上实测，美团搭配 `FixSiriCrash.dylib` 可成功绕过 Siri 权限闪退并进入界面，但宿主自身存在强网络风控，不建议作为侧载主力目标。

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
3. **双层权限保护（兼容真有权限环境）**：
   - 启动时通过 `SecTaskCopyValueForEntitlement` 检测进程是否包含 `com.apple.developer.siri`，缺失时直接激活安全降级模式；
   - 若权限状态未知或首次调用原实现抛出 `NSException`，`@try-@catch` 自动拦截并永久切换至安全降级模式，不破坏真正具备 Siri 权限的 App。
4. **全链路拦截覆盖**：
   - **`INPreferences`**：类方法 `+siriAuthorizationStatus`、`+requestSiriAuthorization:`、`+siriLanguageCode`、`+sharedPreferences`（异常或降级时返回安全占位实例避免 Swift/ObjC 强解包空指针崩溃），以及实例方法 `siriAuthorizationStatus` / `_siriAuthorizationStatus` / `requestSiriAuthorization:` / `siriLanguageCode`（安全返回 `INSiriAuthorizationStatusDenied = 2`、主线程异步回调 `handler(2)` 或 `nil`）。
   - **`INVocabulary`**：`+sharedVocabulary` 异常降级返回 `nil`；`setVocabularyStrings:ofType:`、`setVocabulary:ofType:`、`removeAllVocabularyStrings` 异常时安全忽略。
   - **`INInteraction`**：`donateInteractionWithCompletion:` 异常或降级时主线程回调 `NSError`，避免链式调用二次闪退。

## 获取 `FixSiriCrash.dylib`

### 方式一：GitHub Releases / Actions 下载（推荐）

1. 前往仓库 **Releases** 页面直接下载 `FixSiriCrash.dylib`（附带 `SHA256SUMS.txt` 校验文件）；
2. 或打开仓库 **Actions → Build AutoSkipMVP Dylib**，进入最新一次绿色成功运行详情页底部的 **Artifacts** 下载 **`FixSiriCrash-dylib`**。

### 方式二：在 macOS 本地手动编译

```bash
chmod +x FixSiriCrash/scripts/build_dylib.sh
./FixSiriCrash/scripts/build_dylib.sh
```

输出产物位于 `FixSiriCrash/build/FixSiriCrash.dylib`（`arm64`，iOS 15.0+，`install_name` 为 `@rpath/FixSiriCrash.dylib`）。

## LiveContainer / Sideloadly 使用方式

1. **LiveContainer（推荐）**：在 iPhone「文件」App 中将 `FixSiriCrash.dylib` 放入目标 App 专属（或全局）的 `Tweaks` 目录；在具备 Siri 权限的 App 中会自动放行原实现。
2. **Sideloadly（备选）**：在 **Advanced Options → Inject dylibs/frameworks** 中按需添加 `FixSiriCrash.dylib`。
3. 如需排查运行日志，可在 Mac 上连接手机打开「控制台（Console.app）」，过滤关键字 **`[FixSiriCrash]`** 查看初始化状态、挂载的方法列表及拦截记录。
