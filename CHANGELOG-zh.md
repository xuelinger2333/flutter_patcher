# 更新日志

[English](CHANGELOG.md) | **简体中文**

## 未发布

### 升级 flutter_patcher 或 Flutter 后，仍可为已上线的 App 打补丁

**变更** · CLI · flutter_patcher 1.1.5

- 之前：每个已上线的 App 都要用构建它时的 flutter_patcher 版本打补丁，否则报 `PATCH_NATIVE_CHANGE`；升级 Flutter 后，要自己用 `--flutter-sdk` 指定旧版本。
- 现在：升级依赖后，直接为任何用 1.1.0 或更新版本构建的 App 打补丁。`patch` 自动使用构建该 App 的 Flutter，本机没有时下载一次。
- 只有 flutter_patcher 命令行用到的包（`args`、`yaml` 等）、开发依赖，以及 App 从未用到的包有版本变化时，不再影响补丁：之前会被拒绝，或使补丁变大。
- 第三方插件和原生代码的检查不变。

文档：[在 1.1 之间升级](doc/upgrading-zh.md#在-11-之间升级)

### `patch` 直接说明补丁为什么这么大

**变更** · CLI · flutter_patcher 1.1.5

- 之前：`patch` 只输出一行很长的 JSON，补丁携带依赖包的原因要到报告中找。
- 现在：在终端中用几行文字说明大小、原因、文件位置和下一步。脚本中的输出仍是 JSON；加 `--json` 时终端中也是。
- 每个命令的 `--help` 只列出对它有用的选项，`flutter_patcher --help` 说明每个命令的用途。原来的选项都仍然接受。

### 支持 Flutter 3.50.2、3.50.3 和 3.50.4

**新增** · 引擎、工具 · flutter_patcher 1.1.5

### 补丁代码的错误堆栈可以显示行号

**新增** · CLI、工具 · flutter_patcher 1.1.5

- 之前：错误堆栈中，来自字节码补丁的代码只有文件名和函数名，没有行号。
- 现在：`patch --source-positions` 会加入行号表。补丁会因此变大，所以默认关闭：在一个有 5,840 个函数的模块上，字节码增大了 32%。补丁不包含源码文本。
- 用 1.1.2 或更新版本构建的已发布宿主不需要重新构建就能用上；用 1.1.0、1.1.1 构建的宿主照常打补丁，但可能用不上。

### 字节码补丁更小

**变更** · 工具 · flutter_patcher 1.1.5

- 之前：字节码补丁会完整携带它导入的每个库，包括从未用到的部分。
- 现在：`patch` 不再携带补丁执行不到的代码。例如把一个 Material 组件页面编译进补丁，字节码从 6.4 MB 减到 1.2 MB。能打哪些补丁没有变化：检查仍然针对完整代码；如果删减出错，补丁会像以前一样完整写入。
- 用 1.1.2 或更新版本构建的已发布宿主不需要重新构建就能用上；用 1.1.0、1.1.1 构建的宿主照常打补丁，但可能用不上。

### 没有 `cupertino_icons` 的应用也能打补丁

**修复** · CLI · flutter_patcher 1.1.5

- 之前：字节码补丁需要携带依赖包、而应用没有依赖 `cupertino_icons` 时，`patch` 可能报 `FONT_SUBSET_FAILED`：Cupertino 组件引用了这个字体，但宿主本来也没有它。
- 现在：宿主引用了但同样缺少的字体，`patch` 不再要求提供。只有补丁用到的字体缺失时，仍然会报错。

### 接口很大时 `patch` 更快

**变更** · 工具 · flutter_patcher 1.1.5

- 之前：`patch` 有一项检查会为每个继承来的成员把整份宿主接口扫描一遍。一个携带 35 个包的补丁，编译需要 129 秒。
- 现在：改为直接查找。同一个补丁编译只需 29 秒，生成的字节码相同。
- 用 1.1.2 或更新版本构建的已发布宿主不需要重新构建就能用上；用 1.1.0、1.1.1 构建的宿主照常打补丁，但可能用不上。

### 删除维护者命令 `interface`

**删除** · CLI · flutter_patcher 1.1.5

- 之前：`interface` 单独检查一份宿主接口。文档从未介绍过它的用法，`build` 也不使用它，而 `doctor` 每次都要准备它需要的文件。
- 现在：运行这个命令会报 `USAGE_ERROR`，`doctor` 不再有 `yaml_cache` 检查。`build` 仍然为每个宿主生成接口。

### 不再读取 1.0 之前的基线

**删除** · CLI · flutter_patcher 1.1.5

- 之前：`build` 和 `patch` 还会在基线存储中查找 1.0 开发版的记录格式。正式版从未写出过这种格式。
- 现在：只读取当前格式，少一次存储请求。`BASELINE_RELEASE_AMBIGUOUS` 不再出现。

## 1.1.4

1.1.4 让依赖很多的应用可以构建字节码宿主，宿主也更小；bundle id 带连字符的 iOS 应用可以构建宿主。

### 依赖很多的应用 `build` 失败

**修复** · CLI、工具 · 2026-12-10 · flutter_patcher 1.1.4

- 之前：应用的纯 Dart 依赖很多时（例如生成的 API 客户端），构建字节码宿主报 `BASELINE_INVALID: Invalid JSON object: interface_detailed.json`。这个文件列出补丁可以使用宿主的哪些代码，它超过了 64 MB，而 CLI 会把它整个读入。
- 现在：CLI 不再读取这个文件和 `compiler_interface.json`，只像其他基线文件一样记录它们的哈希，`patch` 仍然校验哈希。工具把这个文件写成一行。

### 字节码宿主保留的纯 Dart 依赖代码更少

**变更** · 工具 · 2026-12-10 · flutter_patcher 1.1.4

- 之前：对纯 Dart 依赖，宿主除了保留应用代码用到的部分，还保留各个依赖自身以及彼此之间用到的部分，也就是每个依赖的大部分代码。
- 现在：宿主保留应用代码用到的部分。在一个调用了 `googleapis` 十个构造函数的应用上实测（Android，arm64）：`libapp.so` 从 55.2 MB 降到 38.9 MB。
- 补丁如果用到纯 Dart 依赖中宿主代码从未用过的东西，就不再是 lean 补丁：`patch` 会生成 whole 补丁，它携带这些依赖，体积更大（同一个应用上是 6.5 MB，lean 补丁是 0.5 MB）。层级仍由 `patch` 自动选择，原来能生成的补丁现在都能生成。
- 这项变更随工具生效，工具由每次 `build` 下载：从现在起用 1.1.3 构建的宿主也是如此。已经构建的宿主照旧打补丁，能用的仍是它当时保留的部分。

文档：[两种补丁策略](doc/architecture-zh.md#两种补丁策略)

### 应用对构造函数做 tear-off 时，每个补丁都携带依赖

**修复** · 工具 · 2026-12-10 · flutter_patcher 1.1.4

- 之前：应用里只写出纯 Dart 依赖的某个构造函数而不调用它时（`items.map(Item.new)`、`create: Api.new`），任何补丁都成不了 lean 补丁，只改一个字符串也不行，`patch` 每次都生成 whole 补丁。
- 现在：此后构建的宿主像保留被调用的构造函数一样保留它，补丁是 lean 补丁。更早构建的宿主需要重新构建才生效。

### bundle id 带连字符时 `build ios` 失败

**修复** · CLI、iOS 插件、Android 插件 · 2026-12-10 · flutter_patcher 1.1.4

- 之前：bundle id 带连字符（`com.example.my-app`）或某一段以数字开头时，`build ios` 报 `BUILD_FAILED: Build failed (FormatException)`。CLI 和两个插件都按 Android application id 的规则检查这个 id。
- 现在：id 按平台自己的写法接受。`build` 仍然要求构建出的应用就是这个 id，宿主也仍然只在 id 是它自己的时才使用宿主策略；原来那条规则要保证的就是这两点。
- 两个平台上都不可能出现的 id（带空格、引号）报 `BUILD_CONFIG_INVALID`，并写出这个 id。

## 1.1.3

1.1.3 让字节码补丁可以使用 Flutter 和宿主保留的插件的全部代码，支持 pub workspace 中的应用和用 Cargokit 构建的插件，并修复了字节码补丁的三个故障。

### 字节码补丁可以使用宿主从未用过的 Flutter 代码

**新增** · CLI、引擎、tools · 2026-11-27 · flutter_patcher 1.1.3

- 之前：对字节码宿主保留的包（Flutter、含原生代码的插件及其依赖），补丁只能使用宿主自身代码用到的部分。补丁里新增一个应用从未用过的控件会被拒绝。
- 现在：用 1.1.3 构建的宿主完整保留这些包。补丁可以调用、继承、覆盖它们的任何公开接口，也可以当类型使用；私有成员只能调用，不能覆盖。
- 范围是这些包中被宿主代码引入的库（直接引入，或经由其他库引入）：应用引入了 `material.dart`，整个 Material 就都在。宿主里没有任何代码引入的库不在宿主中，补丁也不能新增它。
- 应用里的类如果用了这样的 super 参数：父类默认值是 Flutter 私有类的常量（如继承 `RichText` 并写 `super.textScaler`），之前这个应用完全打不了补丁；在 1.1.3 的宿主上可以。
- 对当前构建的平台没有代码的保留包（Android 宿主里只支持 Windows 的插件，以及只有它依赖的包）仍按原来的方式保留。
- 宿主会变大，也会略慢。在一个大型应用上实测（Android，arm64）：`libapp.so` 从 32 MB 增到 74 MB，每帧构建耗时增加约 8%。小应用增加约 25 MB。
- 1.1.3 之前构建的宿主照旧打补丁，可用范围仍是它们当时保留的部分。

文档：[能更新什么](doc/architecture-zh.md#能更新什么)

### 字节码补丁读取宿主包的 static 字段导致应用崩溃

**修复** · 工具 · 2026-11-26 · flutter_patcher 1.1.3

- 之前：补丁代码读取留在宿主里的包（插件及其依赖；lean 补丁下的任何依赖）的 static 字段时，应用可能崩溃。字段初始值取决于构建环境时
  （`kDebugMode ? Observer() : null`、`Platform.isIOS ? 1 : 2`），应用启动即崩溃，报
  `Unable to find function get:<字段名>`，设备退回已安装的版本。字段初始值引用常量时（`static final limit = kLimit;`），
  补丁代码第一次读到该字段时崩溃。
- 现在：补丁按宿主实际保存字段的方式读取。已发布的宿主不需要重新构建：`patch` 会用新的工具编译。
- 补丁代码给这类包的 `static late final` 字段赋值时，`patch` 以 `PATCH_UNSAFE` 失败，因为宿主无法接受来自补丁的这种赋值。之前是应用启动即崩溃。

### 依赖没有 `lib/` 目录时 `patch` 失败

**修复** · CLI · 2026-11-26 · flutter_patcher 1.1.3

- 之前：需要携带依赖的字节码补丁（依赖有改动，或较小的补丁装不下相关代码），只要有一个依赖没有 `lib/` 目录（例如
  `cupertino_icons`），就以 `PATCH_FAILED: Directory listing failed` 失败。
- 现在：这类包原样携带，不含代码。

### 依赖的库文件以注解开头时 `patch` 失败

**修复** · CLI · 2026-11-27 · flutter_patcher 1.1.3

- 之前：需要携带依赖的字节码补丁，只要依赖里有库文件在 `library` 或 `import` 行之前写了注解（`@internal library;`，riverpod 3.1
  就有），就以 `PATCH_TOOL_FAILED: Module still imports the original application package` 失败。
- 现在：这类库文件的导入与其他文件一样处理。

### 网络失败时 `build` 和 `patch` 使用了旧的工具列表

**变更** · CLI · 2026-11-27 · flutter_patcher 1.1.3

- 之前：无法下载制品索引时，`build` 和 `patch` 打印 `WARNING: ARTIFACT_CHECK_SKIPPED`，然后用本机缓存的索引继续。
  宿主可能是用已经修复过的旧工具构建的，修复到不了它。
- 现在：以 `ARTIFACT_INDEX_UNREACHABLE` 失败。能构建成功的宿主，用的一定是当前工具。`--offline` 仍使用缓存的索引。

### 插件内部自带一个包时 `build` 失败

**修复** · CLI · 2026-11-27 · flutter_patcher 1.1.3

- 之前：复制以 path 方式引用的依赖时，其中每个自带 `pubspec.yaml` 的目录都被漏掉。用 Cargokit 构建的插件会运行构建脚本旁边的
  Dart 包（`cargokit/build_tool`），因此 Gradle 步骤因找不到该目录而失败。
- 现在：这类依赖整个复制，只排除构建产物。

### Pub workspace 中 `build` 失败

**修复** · CLI · 2026-11-27 · flutter_patcher 1.1.3

- 之前：应用的 `pubspec.yaml` 写有 `resolution: workspace` 时，`build` 以
  `BUILD_STEP_FAILED: pub-get failed (exit 66)` 失败：构建副本里只有应用，没有它所属的 workspace。
- 现在：从 workspace 根目录整个复制，应用在副本中的原位置构建。`build` 和 `patch` 读取 workspace 的锁文件和包配置。
- 改动了 workspace 中其他包的补丁会携带依赖，与改动任何依赖的补丁相同。

## 1.1.2

1.1.2 支持 Flutter 3.50.0 和 3.50.1；可以把宿主构建成 Android App Bundle，即 Google Play 收的包格式；宿主代码也可以在运行时构造 `IconData`。

### Flutter 3.50.0 和 3.50.1

**新增** · CLI、引擎、工具 · 2026-11-22 · flutter_patcher 1.1.2

- 支持 Flutter 3.50.0 和 3.50.1（Dart 3.14），Android 和 iOS 均可，3.47.0 到 3.47.9 继续支持。宿主换用这两个版本需要重新发布到应用商店，换用任何 Flutter 版本都是如此。
- 构建 bytecode 宿主时，在记录完构建输入之后，把补丁运行时包加进构建副本的 `pubspec.yaml` 和 lockfile。从 Dart 3.14 起，`flutter build` 的 pub 步骤会丢掉只写在包配置里的这个包。你的项目不会被改动；如果其他已锁定的包会因此变化，`build` 以 `BUILD_STEP_FAILED` 失败。

文档：[环境要求](README-zh.md#环境要求)

### `build appbundle`

**新增** · CLI · 2026-11-22 · flutter_patcher 1.1.2

- `build appbundle` 用 `flutter build appbundle` 构建 Android App Bundle（`app-release.aab`）。它接受
  `build android` 的全部选项，生成的是同一个宿主：策略、宿主策略和所有补丁都与 APK 相同，都用
  `patch android` 打补丁。
- `flutter build appbundle` 要求 App Bundle 里有 `libflutter.so.sym`。flutter_patcher 的引擎发布不带符号表，
  这个文件放的是已裁剪的引擎库本身，只有导出符号，所以 Google Play 的原生崩溃报告里，引擎内部的调用栈没有函数名。
- `doctor --apk` 也接受 `.aab`。

文档：[build](doc/cli-zh.md#build)

### 宿主只含 arm64-v8a 的原生代码

**变更** · CLI、Android · 2026-11-22 · flutter_patcher 1.1.2

- Flutter 的 Gradle 插件会给宿主加上 Flutter 支持的全部架构，所以插件的原生库（包括本插件的
  `libpatcher_boot.so`）会被打进 `armeabi-v7a` 和 `x86_64` 目录，而引擎只有 `arm64-v8a`。这些架构的设备
  能安装，启动即崩溃。现在 `build` 只打包 `arm64-v8a`；包里有其他架构的原生代码时报
  `BUILD_APK_INVALID`。
- `libpatcher_boot.so` 按 16 KB 内存页对齐，满足 Google Play 对 64 位原生代码的要求。

文档：[在 1.1 之间升级](doc/upgrading-zh.md#在-11-之间升级)

### `build --no-tree-shake-icons`

**新增** · CLI · 2026-11-22 · flutter_patcher 1.1.2

- 用 `--no-tree-shake-icons` 构建的宿主带整份图标字体，代码可以在运行时构造 `IconData`，例如码点由服务端下发。
  `flutter build` 裁剪图标字体时，遇到这种代码会构建失败。宿主因此变大，完整的 MaterialIcons 约 1.6 MB。
- 设置保存在基线中，该宿主的每个补丁都沿用：补丁代码也可以在运行时构造 `IconData`，只在字体文件改变时携带字体。
  flutter_patcher 1.1.1 不能给这种宿主打补丁。

文档：[图标字体](doc/cli-zh.md#图标字体)

### `flutter build` 选项不再需要 `--`

**变更** · CLI · 2026-11-22 · flutter_patcher 1.1.2

- `build` 转给 `flutter build` 的选项（例如 `--android-project-arg`）和其他选项一样直接写，`build --help` 会列出它们。
  `--` 会被忽略，所以为 1.1.1 写的命令照常可用。

文档：[编译期变量和 `flutter build` 选项](doc/cli-zh.md#编译期变量和-flutter-build-选项)

### Riverpod 3 应用的字节码补丁启动即失败

**修复** · 工具 · 2026-11-22 · flutter_patcher 1.1.2

- 之前：如果应用代码里有 Riverpod 3 生成的 provider（`.g.dart`），补丁启动时报
  `NoSuchMethodError: ... has no instance method '_addListener'`，设备退回已安装的版本。Riverpod
  会在应用的 provider 上调用其基类的私有成员，而宿主没有为补丁中的类列出任何私有成员。
- 现在：宿主会列出各个包在应用的类上调用的私有成员，`libapp.so` 因此增大几个百分点。补丁中的类继承了宿主未列出的
  宿主成员时（私有成员也算），`patch` 改为以 `PATCH_UNSAFE` 失败。
- 修复在新发布的编译工具中。在此之前构建的宿主不会改变：Riverpod 3 应用需要重新构建并发布宿主。

## 1.1.1

1.1.1 让 `build` 和 `patch` 接受编译期变量（`--dart-define`）。日常开发仍然使用 `flutter run` 和
`flutter build`；只有构建宿主和生成补丁时才用到 flutter_patcher。

### `build` 接受编译期变量和 `flutter build` 选项

**新增** · CLI · 2026-11-12 · flutter_patcher 1.1.1

- `build` 接受 `--dart-define`（`-D`）和 `--dart-define-from-file`（JSON 或 `.env`），合并方式与
  `flutter build` 相同。变量名和值以明文保存在基线中。
- `--` 之后的选项传给 `flutter build`，只接受不影响补丁的选项，例如 `--android-project-arg`；其他选项报
  `BUILD_CONFIG_INVALID`。
- `flutter build` 自己设置的变量（`FLUTTER_APP_FLAVOR`、`FLUTTER_BUILD_NAME`、`FLUTTER_BUILD_NUMBER`、
  `FLUTTER_VERSION` 等）由 `build` 设置并保存在基线中，不能传入。

文档：[编译期变量和 `flutter build` 选项](doc/cli-zh.md#编译期变量和-flutter-build-选项)

### 补丁可以修改或新增编译期变量

**新增** · CLI · 2026-11-12 · flutter_patcher 1.1.1

- `patch` 接受 `--dart-define` 和 `--dart-define-from-file`：传入的变量是本补丁修改或新增的，没有传入的
  变量是宿主构建时的值。不能删除变量。
- 每个补丁都从宿主构建时的值出发，与之前的补丁无关。变量的改动是补丁的一部分，随补丁被撤回、回滚或
  取代而失效。
- 没有 Dart 源码读取传入的变量时报 `PATCH_DEFINE_UNREAD`。只改变量、不改源码也能生成补丁。
- 报告中的 `defines` 列出修改和新增的变量名。

文档：[patch](doc/cli-zh.md#patch)

### 补丁沿用宿主的构建输入

**变更** · CLI · 2026-11-12 · flutter_patcher 1.1.1

- 之前：补丁编译时只有 `FLUTTER_APP_FLAVOR`；SO 策略的补丁重新构建时，`FLUTTER_BUILD_NAME` 取当前
  `pubspec.yaml` 中的 `version`；`patch` 需要传入宿主的 `--target`。
- 现在：入口文件、编译期变量、`flutter build` 自己设置的变量和 `--` 之后的选项都保存在基线中，两种
  策略的补丁都用它们编译。`patch` 不需要 `--target`；传入的 `--target` 与宿主不同，或宿主构建时
  `pubspec.yaml` 中没有 `version` 而现在有，报 `PATCH_BUILD_INPUTS_MISMATCH`。宿主和补丁都在关闭
  Flutter 功能开关 `windowing` 和 `accessibility_evaluations` 的情况下构建。
- 要保持之前的行为：1.1.1 中没有办法。用 1.1.0 构建的宿主继续用 flutter_patcher 1.1.0 打补丁。

文档：[patch](doc/cli-zh.md#patch)

### `isAvailable`；`checkUpdate` 在不接收补丁的 App 中返回没有更新

**变更** · 运行时 · 2026-11-12 · flutter_patcher 1.1.1

- 之前：在用 `flutter run` 启动或用 `flutter build` 构建的 App 中，`checkUpdate` 抛出
  `PatcherException`。
- 现在：`checkUpdate` 返回没有更新，不发送请求。新增的 `FlutterPatcher.isAvailable` 说明本 App 能否接收
  补丁。`patchTarget` 和 `inspectPatch` 仍然抛出异常。
- 要保持之前的行为：先检查 `isAvailable`。

文档：[isAvailable](doc/api-reference-zh.md#isavailable)

### 字节码补丁中的 `fromEnvironment` 读到了未定义的值

**修复** · CLI · 2026-11-12 · flutter_patcher 1.1.1

- 之前：字节码补丁编译时没有任何编译期变量，补丁所含的库中直接调用的 `String.fromEnvironment`、
  `bool.fromEnvironment` 和 `int.fromEnvironment` 得到默认值，包括 `dart.vm.product` 和
  `FLUTTER_APP_FLAVOR`。通过 Flutter 框架读取的常量（如 `kReleaseMode`、`appFlavor`）不受影响。SO 策略
  不受影响。
- 现在：字节码补丁用宿主的变量编译。修复在新发布的编译工具中，用 1.1.1 构建的宿主使用它；用 1.1.0
  构建的宿主继续用 1.1.0 打补丁，不包含这项修复。

### 1.1.1 中的其他变更

**变更** · CLI · 2026-11-12 · flutter_patcher 1.1.1

- 已用 1.1.0 上线的宿主继续用 flutter_patcher 1.1.0 打补丁：在该版本的代码中，`pubspec.yaml` 保持依赖
  `flutter_patcher: 1.1.0`。插件是宿主的一部分，升级依赖之后为它打补丁会报 `PATCH_NATIVE_CHANGE`。

## 1.1.0

1.1.0 让补丁变成一个文件。`patch` 为每个宿主写出一个文件，App 用任何方式拿到它并交给插件，插件校验后安装，
下次冷启动生效。自行下发只需要 `build` 和 `patch`。已上线的 1.0.0 宿主不受影响，见下文“从 1.0 升级”。

### 补丁是一个 `.fptc` 文件

**变更** · CLI · 2026-11-10 · flutter_patcher 1.1.0

`patch` 为每个宿主写出一个文件，例如 `1-arm64-v8a.fptc`，并在 `file` 中给出它的完整路径，同时给出 `seq`
和 `signed`。

- 之前：`patch` 写出未签名的补丁，`publish` 把它变成签名清单和对象，设备从 `url` 获取。
- 现在：补丁文件（FPTC v1）由 146 字节的文件头（魔数、版本、宿主指纹、序号、payload 长度、payload 的
  SHA-256、Ed25519 签名或全 0）和其后的补丁 ZIP 组成。设备只安装正好属于本宿主、内容完整、宿主有公钥时
  由它签名、且序号大于所有已接受文件的文件；每次冷启动还会再次检查已安装的补丁。flavor 和渠道为默认值时
  文件命名为 `<version_code>-<abi>.fptc`，否则为 `<version_code>-<flavor>-<channel>-<abi>.fptc`，例如
  `3-paid-beta-arm64-v8a.fptc`；flavor 和渠道只含字母、数字和 `_`，`build` 拒绝其他字符。宿主已签名而
  本机没有它的私钥时，`file` 为 `null`：运行 `keys import` 后重新 patch，或由 `publish` 封装该输出。
- 要保持之前的行为：1.1 中没有办法。用 1.0.0 构建的宿主继续用 flutter_patcher 1.0.0+1 和清单协议。

文档：[补丁文件](doc/cli-zh.md#补丁文件)

### 签名是可选的

**变更** · CLI · 2026-11-10 · flutter_patcher 1.1.0

`build` 不需要密钥。

- 之前：`build` 需要 `keys init` 生成的密钥。
- 现在：除非 `flutter_patcher.yaml` 中 `trust.enabled` 为 `true`，否则 `build` 构建不签名宿主并输出
  `WARNING: UNSIGNED`。不签名宿主安装本构建的任何文件，所以能把文件交给 App 的一方就能在 App 中执行代码；
  内置下载器只接受 HTTPS，以及指向设备本机的明文 HTTP。宿主保持构建时的模式。
- 要保持之前的行为：在构建上线版本之前设置 `trust.enabled: true`。

文档：[3. 开启签名](doc/production-playbook-zh.md#3-开启签名)

### 只用一把密钥为补丁文件签名

**变更** · CLI · 2026-11-10 · flutter_patcher 1.1.0

补丁密钥是唯一的密钥。

- 之前：项目有 root、publisher 和 patch 三把密钥，root 密钥可以在不发新版本的情况下更换 publisher 密钥。
- 现在：`init` 生成补丁密钥，`keys export`、`import`、`status` 只处理补丁密钥。`flutter_patcher.yaml` 的 `trust` 只读取
  `patch`；1.0 写入的 `root` 和 `publisher` 被忽略。1.0 的密钥包和密钥库目录仍然可用，只使用其中的补丁密钥。
  `signing.command` 总是以 `FLUTTER_PATCHER_SIGN_ROLE=patch` 签名。现在只需要补丁私钥就能在签名宿主上安装
  恶意补丁；在 1.0 中需要补丁密钥和 publisher 密钥，而两者在同一个密钥包中。没有密钥轮换：补丁密钥丢失或
  泄露后，用它构建的宿主需要发布新版本。

文档：[keys](doc/cli-zh.md#keys)

### `publish` 是可选的，并在发布时为文件编号

**变更** · CLI · 2026-11-10 · flutter_patcher 1.1.0

`publish` 用发布时编号的序号重新封装补丁输出，把 `<fileName>` 写在存储的根目录下。

- 之前：`publish` 读取 `url` 上该版本的清单，按 1、2、3 为补丁编号，签名后提交清单；被中断的发布在下次
  运行时继续。
- 现在：存储为 `file://`（默认 `.flutter_patcher/updates`）或 `s3://`。只有序号更大时才替换那里的文件
  （否则报 `PUBLISH_SEQUENCE_CONFLICT`）；同一个补丁报 `already_published`；发布过程中文件被改动时报
  `PUBLISH_CONFLICT`；非交互环境下没有 `--yes` 时只预览。签名宿主取不到私钥时，在写入任何内容之前报
  `KEYS_NOT_FOUND`。`--seq <n>` 指定序号，默认是当前的 Unix 秒。`publish` 不再读取 `url`。

文档：[publish](doc/cli-zh.md#publish)

### `serve` 只提供 `patch` 写出的文件，不再发布

**变更** · CLI · 2026-11-10 · flutter_patcher 1.1.0

`serve` 只是开发辅助工具。

- 之前：`serve` 发布每个新补丁，并提供给 USB 连接的 Android 设备。
- 现在：它在 `127.0.0.1:8686`（USB 连接的 Android 设备通过 `adb reverse`）按原样提供 `patch` 为每个宿主
  写出的最新文件，补丁或撤回文件都可以，并在约 2 秒内发现每次新的 `patch`。它应答 `checkUpdate` 发出的
  `Range` 请求。它不写存储、不编号、不签名，`store` 是什么都能用。某个宿主的最新输出没有文件时，它说明
  原因，不为该宿主提供任何文件；运行 `keys import` 后重新 patch。

文档：[serve](doc/cli-zh.md#serve)

### `checkUpdate` 只读取一个文件的前 146 字节

**变更** · 运行时 · 2026-11-10 · flutter_patcher 1.1.0

`checkUpdate()` 对 `<url>/<fileName>` 发出一个 `Range` 请求。

- 之前：插件获取并校验签名清单。
- 现在：该地址没有文件（`404`）即为没有更新。既没有传入也没有构建时写入的 `url` 时，`checkUpdate` 抛出
  `PatcherException`。`checkUpdate` 和 `applyPatch` 保留为可选的下载器；插件不再自行获取其他任何内容。

文档：[`checkUpdate`](doc/api-reference-zh.md#checkupdate)

### 补丁版本号是 Unix 秒

**变更** · 运行时 · 2026-11-10 · flutter_patcher 1.1.0

文件以封装时的时间编号。

- 之前：`currentVersion`、`PatchInfo.version`、`PatchBootDiagnostic.patchVersion` 以及
  `BlacklistEntry.version` 中的序号显示 1、2、3。
- 现在：它们显示 Unix 秒，所以在界面上显示它们的 App 会显示新的数字。

文档：[`currentVersion`](doc/api-reference-zh.md#currentversion)

### `init` 为项目做准备，`trust.enabled` 打开签名

**变更** · CLI · 2026-11-10 · flutter_patcher 1.1.0

`dart run flutter_patcher init` 为项目做一次性准备：生成配置项全部注释掉的 `flutter_patcher.yaml`，生成
补丁密钥并写入 `trust.enabled: false`，并对 `build` 会拒绝的情况给出警告。

- 之前：`keys init` 生成补丁密钥和这个文件，此后构建的宿主都是签名宿主。
- 现在：`init` 取代 `keys init`；运行 `keys init` 会报 `USAGE_ERROR`，并提示改用 `init`。只有设置
  `trust.enabled: true` 之后才开始签名。再次运行时，`init` 保留已有的文件和密钥。
- 要保持之前的行为：有密钥而没有 `trust.enabled` 的 `flutter_patcher.yaml`（1.0 写出的格式）仍然签名。

文档：[init](doc/cli-zh.md#init)

### App 可以安装自行获取的补丁文件

**新增** · 运行时 · 2026-11-10 · flutter_patcher 1.1.0

- `FlutterPatcher.applyPatchBytes(bytes)` 和 `applyPatchFile(path)`：安装 App 用任何方式拿到的补丁文件，
  或应用撤回文件。
- `FlutterPatcher.patchTarget`：本宿主安装的文件名、构建号、flavor、渠道、ABI、策略和指纹，是否签名，以及
  已接受的最大序号，供由服务端选择文件的 App 使用。
- `FlutterPatcher.inspectPatch(header)`：根据文件的前 146 字节判断它对本宿主是否是新文件。

文档：[自定义下发](doc/advanced-zh.md#由自家服务端自定义下发)

### 撤回文件让设备恢复到安装包自带的版本

**新增** · CLI · 2026-11-10 · flutter_patcher 1.1.0

`patch android|ios --withdraw` 以与补丁文件相同的文件名写出该宿主的撤回文件：应用它的设备丢弃自己的补丁，
运行安装包自带的版本。它只需要基线，不编译任何内容。`publish --withdraw` 把撤回文件写入存储，发布
`patch --withdraw` 的输出也是如此。

文档：[补丁下发回滚](doc/production-playbook-zh.md#补丁下发回滚)

### 签名清单的 Dart API 已删除

**变更** · 运行时 · 2026-11-10 · flutter_patcher 1.1.0

这是不兼容的改动，是在次版本中有意为之：签名清单协议已被移除，没有可以对应的新接口。

- 之前：存在 `SignedManifest`、`SignedUpdateResult`、`FlutterPatcher.fetchSignedManifest`、
  `applySignedManifest` 和 `updatePublicationTrust`。
- 现在：用到它们的代码编译失败。改用 `applyPatchBytes` 或 `applyPatchFile` 处理补丁文件，或使用
  `checkUpdate` 和 `applyPatch`。

文档：[从 1.0 升级](doc/upgrading-zh.md)

### `trust` 命令、发布清理及其错误码已删除

**变更** · CLI · 2026-11-10 · flutter_patcher 1.1.0

对用到它们的脚本，这是不兼容的改动。

- 之前：存在 `trust sign`、`trust publish`、`publish --production --request`、`keys import --rotate`、
  `keys init --role` 和 `keys export --without-root`。
- 现在：CLI 报未知命令或未知选项（`USAGE_ERROR`）。清理存储时，直接删除其中的文件。以下错误码不再输出：
  `PUBLISH_BUSY`、`PUBLISH_CATALOG_FULL`、`PUBLISH_CATALOG_INVALID`、`PUBLISH_COMMIT_UNKNOWN`、
  `PUBLISH_DELETE_UNKNOWN`、`PUBLISH_MANIFEST_CONFLICT`、`PUBLISH_OBJECT_CHANGED`、`PUBLISH_PATCH_INVALID`、
  `PUBLISH_RETENTION_STALE`、`PUBLISH_TARGET_MISMATCH`、`PUBLISH_UPLOAD_FAILED`、`PUBLISH_URL_INVALID`、
  `PUBLISH_URL_UNREACHABLE`，以及所有 `TRUST_*`。
- 要保持之前的行为：用 1.0.0 构建的宿主继续使用 flutter_patcher 1.0.0+1。

文档：[1.1 中删除的内容](doc/cli-zh.md#11-中删除的内容)

### `build` 输出简短的摘要

**变更** · CLI · 2026-11-10 · flutter_patcher 1.1.0

- 之前：`build` 输出完整报告。
- 现在：输出 `app`（要安装的 APK 或 IPA）、`application_id`、`version_code`、`strategy`、`signed`、
  `fingerprint` 和 `report`，即 App 旁边的完整报告 `build.json` 的路径。

文档：[build](doc/cli-zh.md#build)

### 1.1.0 中的其他变更

**变更** · CLI · 2026-11-10 · flutter_patcher 1.1.0

- 宿主策略改为 schema 2：`application_id`、`version_code`、`flavor`、`channel`、`abi`、`strategy` 和
  `fptc_key`（补丁公钥；不签名宿主为 `-`）。
- Android 插件自己声明了联网权限。新建 Flutter App 的 release 构建没有这项权限；App 不再需要为
  `checkUpdate` 添加它。
- `build` 和 `doctor --project` 不再对含 CRLF 换行符的 Dart 源码给出警告（`CRLF_DART_SOURCES`）。只有当
  生成补丁的检出与宿主的换行符不同时，换行符才有影响；此时 `PATCH_NATIVE_CHANGE` 说明原生文件只有换行符
  不同，并列出这些文件。
- `flutter_patcher.yaml` 中没有 `url` 时，`build` 不再给出警告 `URL_LOCAL`，因为 App 可以用
  `checkUpdate(url: …)` 传入地址。`url` 仍然可选，作为 `checkUpdate()` 的默认地址。
- 设备第一次作为 1.1 宿主启动时，删除 1.0 保存的签名清单状态（Android 上的
  `noBackupFilesDir/flutter_patcher_auth/`，iOS 上插件目录中的 `auth/`）。

文档：[错误码与排障](doc/troubleshooting-zh.md#所有文件都显示有改动)

### 从 1.0 升级

- 已上线的 1.0.0 宿主继续用 1.0.0+1 打补丁：用 flutter_patcher 1.0.0+1 为它们生成、发布和撤回补丁。在
  1.1 上为 1.0 的基线运行 `patch` 会报 `PATCH_BASELINE_INCOMPATIBLE`。
- 项目照常工作：命令、`flutter_patcher.yaml` 和密钥库都不需要改动。下一次 `build` 构建 1.1 宿主，用现有的
  补丁密钥签名。
- 存储中的 1.0 文件（`manifests/`、`objects/`、`catalog.json`）1.1 既不读也不写，继续为 1.0 宿主服务；
  1.1 的文件与它们并列放在存储根目录。未完成的 1.0 发布
  （`.dart_tool/flutter_patcher/publish-pending.json`）会被 1.1 忽略；用 1.0.0+1 完成它。
- 替换对已删除 API 的调用：App 自行获取的文件用 `applyPatchBytes` 或 `applyPatchFile`，URL 上的文件用
  `checkUpdate` 和 `applyPatch`。

文档：[从 1.0 升级](doc/upgrading-zh.md)

## 1.0.0+1

### Fixed

- pub.dev 上的 1.0.0 包漏掉了 `lib/src/cli/build/`，导致命令行工具无法运行，pub.dev 的静态分析也失败。
  1.0.0+1 包含全部源码文件，其他没有变化；请使用 1.0.0+1 代替已撤回的 1.0.0。

## 1.0.0

1.0.0 围绕签名更新和四条命令的工作流重建了 flutter_patcher。使用 0.1.x 的 App
需要重新构建并发布一次；0.1.x 的补丁和 `pack` 工具不能用于 1.0.0 的宿主。见
[快速上手](doc/getting-started-zh.md)。

### Added

- **支持 iOS。** 在 Apple Silicon Mac 上用 `build ios` 构建 iOS 宿主；`patch ios`
  可在 Linux、Windows 或 macOS 上运行。
- **字节码补丁**：Android 的默认策略、iOS 唯一的策略。补丁只包含改动的代码，由引擎
  内置的解释器执行，未改动的代码仍以机器码运行。纯 Dart 依赖和资源也可以更新。
  `build android --strategy so` 保留 0.1.x 替换 `libapp.so` 的方式，并同样使用签名更新。
- **命令行工具随本包发布**：`dart run flutter_patcher <命令>`，版本始终等于 App 解析到的
  插件版本。在项目中，常规流程不需要任何参数：
  - `keys init` 生成 root、publisher、patch 三对密钥：私钥保存在用户的密钥库中，公钥写入
    `flutter_patcher.yaml`；`keys export`、`keys import`、`keys status`
    用于迁移和查看密钥；
  - `build android|ios` 构建宿主并归档基线，宿主策略（包名、版本号、密钥等）自动生成，
    并写入设备下载补丁的地址 `url`；
  - `patch android|ios` 与线上版本的基线对比，生成未签名的补丁，并拒绝补丁无法携带的
    改动（原生代码、FFI、删除资源等），给出原因。它不需要私钥，也不访问发布存储；补丁
    序号由 `publish` 分配，同一版本依次为 1、2、3……，也可用 `--seq` 指定；
  - `publish` 编号前先读取 `url` 上该版本的清单，本地记录丢失后序号也能接着往上走；预览后
    签名并把补丁写入发布存储；`publish --withdraw` 撤回该版本已发布的全部补丁；提交过程中被
    中断的发布会在下次运行时自动续上；
  - `serve` 在开发时自动发布新补丁，并提供给 USB 连接的 Android 设备；
  - `doctor` 检查工具链。
- **签名更新。** 设备只安装用你的密钥签名、正好对应其包名、版本号、flavor、渠道和
  ABI、且序号大于已接受序号的补丁；撤回同样需要签名。存储和 CDN 不需要被信任。
  root 密钥可以在不发新版的情况下更换 publisher 密钥（`trust sign`、`trust publish`、
  `updatePublicationTrust`）。
- **私钥不在项目中。** `publish`、`serve` 和 `trust sign` 依次从 `--key-file`、环境变量
  `FLUTTER_PATCHER_KEYS`（CI 的 secret）、外部签名命令 `signing.command`（KMS 或签名服务）
  和密钥库获取每把私钥，并与项目的公钥核对。
- `applySignedManifest` 和 `fetchSignedManifest`（以及 `SignedManifest`、`SignedUpdateResult`），
  供自行分发清单和补丁的 App 使用。
- `PatchBootStatus.bytecodeBootFailed` 和 `soBootFailed`：启动失败但尚未达到熔断阈值。
- 引擎和工具来自不可变的产物 release，并记录在每个基线中，已上线的 App 始终可以用
  构建时的那一套继续打补丁。

### Changed

- 需要 Flutter 3.47.0（Dart 3.13.0）及以上，支持 Flutter 3.47.0 – 3.47.9。
- `checkUpdate()` 检查 `build` 从 `flutter_patcher.yaml` 写进 App 的 `url`（没填时是 `serve`
  提供补丁的 `http://127.0.0.1:8686`）；`checkUpdate(url: ...)` 检查别的地址。它在那里校验
  签名清单。把它返回的 `PatchInfo` 原样传给 `applyPatch`。
- Android 插件不再自行应用 Kotlin Gradle 插件：在 AGP 9 上由 AGP 内置的 Kotlin 编译，
  在 AGP 8 上使用 App 自己的 Kotlin 插件。两种情况下 Kotlin 都以 JVM 17 为目标。
- 补丁只在 Android 9（API 28）及以上、App 的主进程中生效；Android 7–8 上 App 按原包运行。
- 只通过 HTTPS 获取更新，开发时允许设备本机回环地址的 HTTP；不跟随重定向。
- `lastBootDiagnostic` 返回本次启动的记录：在带补丁的启动首帧之前调用时会等待首帧，最多 10 秒。
- `BlacklistEntry.version` 以 `<宿主指纹>:<序号>:<补丁 SHA-256>` 标识补丁。

### Removed

- 0.1.x 的更新流程：`dart run flutter_patcher:pack` 与 mock server；`applyPatchBytes`；
  `init` 与 `checkUpdate` 的 `publicKeyBase64`、`strictSignature`、`headers` 参数；
  `PatchInfo.patchUrl`、`md5`、`signature`、`targetVersionCode`、`fromJson`、`toJson`；
  `PatchCheckResult.fromJson` 与 JSON 更新检查协议。未用 `flutter_patcher build` 构建的
  App 只运行原始代码，在其上调用 `checkUpdate` 会抛出 `PatcherException`。
- 1.0.0 宿主不会报告的取值：`PatchApplyError.md5Mismatch`、`unsupportedAbi`、
  `assetPackageInvalid`；`PatchBootStatus.droppedSignatureInvalid`、`droppedMd5Mismatch`、
  `droppedMetaCorrupted`；`BlacklistEntry.md5`。黑名单条目的 `reason` 始终是 `BOOT_CRASH`。
- `FlutterPatcher.reportBootSuccess()`：插件在首帧时由原生代码确认启动成功。

### 从 0.1.x 迁移

1. 把 Flutter 升级到 3.47，依赖改为 `flutter_patcher: ^1.0.0`。
2. 运行 `dart run flutter_patcher keys init`，并用 `keys export --out <文件>` 备份私钥。
3. 用 `dart run flutter_patcher build android` 构建 App 并发布。
4. 在 `flutter_patcher.yaml` 中把 `url` 设为发布存储对外提供访问的地址，调用 `checkUpdate()`
   （见[生产部署](doc/production-playbook-zh.md)），之后用 `patch` 和 `publish` 发布补丁。

## 0.1.4

### Fixed

- 修复宿主 App 启用 AGP 9 内置 Kotlin 时 Android 构建失败的问题，报错为
  `Failed to apply plugin 'kotlin-android'`，随后是
  `project ':flutter_patcher' does not specify compileSdk`。用 Flutter
  3.44 新建或迁移过来的项目会带上 AGP 9，因而受影响。
  `android/build.gradle` 现在会判断宿主是否真的启用了内置 Kotlin，只在
  确实存在对应 DSL 的一侧应用 Kotlin Gradle Plugin 及 jvmTarget 配置：
  应用了 KGP 时用 `kotlinOptions`，内置 Kotlin 下用
  `kotlin { compilerOptions }`。

  判据是内置 Kotlin 是否生效，而不是 AGP 主版本号。AGP 9 宿主若用
  `android.builtInKotlin=false` 关掉内置 Kotlin（Flutter 3.44 模板生成的
  就是这个默认值），插件仍需自带 KGP，与 AGP 8 宿主完全一致，走的还是
  原来那条路径。

  本次改动仅影响构建期，不改变任何运行时行为。补丁完全兼容：为 0.1.3
  产出的 payload 在 0.1.4 上安装与启动的行为完全一致，无需重新打包。

- 最低支持的 Flutter 与 AGP 版本没有变化。AGP 8 宿主的构建与此前完全相同。

### Known issues

- AGP 9 宿主下 Flutter 仍会打印 `WARNING: Your app uses the following
  plugins that apply Kotlin Gradle Plugin (KGP): flutter_patcher`。Flutter
  Gradle Plugin 靠文本匹配 `android/build.gradle` 来判断，看不到那行
  `apply plugin` 已经被条件包住。该警告可以忽略，并且这行字面量必须保留：
  Flutter Gradle Plugin 一旦在某个插件里匹配不到 KGP 声明，就会自己给该
  插件应用 `kotlin-android`，在内置 Kotlin 下会直接构建失败。
- Flutter 3.44 自带的 Gradle plugin 不支持 `android.newDsl=true`，会在任何
  插件被求值之前就应用失败。请保持模板默认的 `android.newDsl=false`。

## 0.1.3

### Added

- 新增 Android 冷启动 Flutter 资源热更新。资源（图片、字体、JSON，凡是
  `Image.asset(...)` 或 `rootBundle.load(...)` 能拿到的内容）可以和 Dart
  代码一起通过同一个 `patch.zip` 打包热更。
- `dart run flutter_patcher:pack` 新增 `--assets`。可以内联传入
  （`--assets a,b`），也可以用 `@` 前缀指向 UTF-8 文本文件
  （`--assets @patch-assets.txt`，每行一个 path，`#` 开头为注释）；内联与
  `@file` 可在同一个参数里混用。每个 path 都必须先在新 APK 的
  `pubspec.yaml` `assets:` 下登记 —— `--assets` 只是告诉 `pack`：从这些
  已编入 APK 的资源里挑哪些放进 `patch.zip`。运行时在**安装阶段**把它们
  overlay 到 APK 的 Flutter 资源 bundle 之上。

### Changed

- `dart run flutter_patcher:pack` 现在恒定输出 `dist/patch.zip` +
  `dist/manifest.json`（外层 `schemaVersion: 2`、`payload: patch.zip`），
  无论是否传 `--assets`。纯 Dart 补丁的 `patch.zip` 内仅含 `manifest.json` +
  `lib/<abi>/libapp.so`，内部 manifest 不包含 `assets` 块。原先的裸 `.so`
  输出形态已下线。
- Android runtime 识别 ZIP payload、安装 overlay asset package、生成私有
  `flutter_assets.apk`，并在带资源时通过 patched `FlutterJNI` AssetManager
  启动 Flutter；纯 Dart 的 `patch.zip` 会跳过资源 overlay，安装时表现与纯
  代码补丁一致。
- `mock_server --dist` 读取 `manifest.payload`，按声明分发对应文件。

### 兼容性

- 0.1.0–0.1.2 时代产出的裸 `.so` 补丁仍能在 0.1.3 设备上安装（runtime 保留
  了一条不在文档中暴露的 legacy 安装路径）；但 pack CLI 不再生成该格式。
  在 0.1.3+ 宿主 APK 上发布的新补丁应统一为 `patch.zip`。

## 0.1.2

### Added

- 新增 `dart run flutter_patcher:mock_server`，用于本地测试
  `checkUpdate -> applyPatch` 流程。

### Changed

- 改进 README 顶部结构，增加 TL;DR、适合 / 不适合场景、商店政策提醒和本地
  mock server 说明。
- 更新 pub.dev package description 和 topics。
- 新增 GitHub social preview 图片：`doc/social-preview.png`。

## 0.1.1+1

### Fixed

- 修正 README 安装片段中的版本号为 `^0.1.1`。
- 将英文 CHANGELOG 作为 pub.dev 展示版本，中文版本保留为 `CHANGELOG-zh.md`。

## 0.1.1

### Changed

- `PatchInfo.md5` 改为可选。空字符串表示跳过下载完整性校验，并同时跳过签名校验。
- `validatePatchArgs` 接受空 md5；非空 md5 仍要求 32 位 hex。
- 黑名单在未下发 md5 时可按 version 维度做下载前检查；入黑名单时仍记录实际 md5。
- `meta.json` 的 `effectiveMd5` 始终使用下载后实际计算的 md5。
- 放宽 Dart SDK 与运行时依赖约束，减少宿主项目依赖冲突。

## 0.1.0

首次公开发布，Android-only beta。

### Added

- 冷启动热更新：在 Android 启动早期加载补丁 `libapp.so`。
- MD5 + 可选 Ed25519 签名校验。
- 崩溃熔断 / 自动回滚 / 本地黑名单。
- `FlutterPatcher.applyProgress` 进度事件流。
- `dart run flutter_patcher:pack` 打包工具。

### Known limitations

- 仅 Android。
- 严格 Ed25519 模式需要 Android API 33+。
- 仅支持完整补丁，不支持二进制差分。
