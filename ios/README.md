# 文山 iOS

Swift 规则层 + Swift 6 键盘扩展。直接复用 `swift/Sources/WenshanCore`，iOS 只负责键盘壳、共享数据和系统输入上下文。

当前可用：26 键自然码、空闲工具栏/输入候选两态顶栏、候选词块与全量候选展开（含单字/词组快筛）、长按候选取首/尾字、
首选上屏、Shift 一次性大写与双击锁定（含词中间大写 `iPhone`）、中英切换、英文候选、
数字九宫格、分类符号面板与长按符号、
`returnKeyType` 标题与高亮、收起键盘、原生连体按键气泡、删除长按按音节连发与左滑清组合/连删、空格键长按或横拖移光标、
上排字母下拉输入数字（`1`–`0`）、中下排字母下拉输入常用符号（全半角跟随模式动态切换，均带角标）、
底行「中/英」键下拉切换全角/半角标点、
单视图零死区触摸与 Touch-Down 即时提交（支持多指 Rollover 与字母边界保护）、帧级 `setMarkedText` 合并、
候选条微滑救回选词、原生按键音（`UIInputViewAudioFeedback`）、触感（需完全访问）、按屏宽分档原生几何、
本地 EMA 盲打热区校准与用户词频/自造词/短语加载。地球键只在系统要求切换输入模式时出现。标点、全半角、Shift、英文候选和自动补空格与 macOS
共用 `swift/Sources/WenshanCore`，iOS 只保留触摸按键和渲染。

展示走原生皮肤：字母页、数字页、符号面板和全部候选面板都不画自己的底板，统一露出
`UIInputView` 的系统键盘材质；开面板时键帽一起隐去，避免从透明面板后面透出来。iPhone 竖屏按屏宽分三档
（Mini/SE、Pro/标准、Max/Plus）校准总高、行间距（10–11pt）与圆角（7–8pt），键帽带细微底边阴影；
浅色与深色下功能键均略沉一档拉开层级；顶栏按钮静默态透明融入顶栏，按下显现柔和圆角底；候选条词块间带发丝分隔线，
首选候选用强调色字与极淡圆角底，强调色可在宿主 App 的「键盘」页里选；候选字号按 Dynamic Type
的 `.body` 缩放并夹到 12–24（iPad 12–32），键帽字号固定。空闲工具栏和候选条仍占同一块顶栏，输入切换时按键不跳。

打字体验：删除长按一次退一个完整音节（双拼两键），组合态左滑删除键可一次清空整段未上屏编码；
字母键按下时按缓冲位置记录真实落点，纠错按朝目标键方向的归一化投影加权，高置信度边界误触的高频整词可浮至候选前排，
确认上屏后以受边界钳制（±20%/±14%）的本地 EMA 持续校准 26 键盲打热区；成对标点自动补全并把光标放回中间，右半边已存在时只跨过；
两秒内重按 ASCII 逗号/句点/冒号转中文标点，中文标点后按空格可改回半角（默认关）。
候选长按菜单除了取首/尾字，还能把词条置顶到当前编码或删除（自造词和词频一起清）。
宿主 App 的「键盘」页还能设默认中英文、沿用上次模式、每页候选数（1–9）、强调色、
触感强度、动态字号，以及「中文标点后按空格改回半角」开关（默认关，因为它会改写已上屏的
字符）；「诊断」页开关日志、查看记录和清空日志，日志只写事件名和 `phys_footprint` 等
内存读数，超过 1 MB 轮转一份备份。
偏好存 App Group 的 UserDefaults，键盘下次出现时应用，不重建引擎会话。

底行按微信键盘/系统键盘的层级排：`123`、地球、逗号/句号小键、宽空格、`中/英`（带 `全`/`半` 角标，按住下滑切换全/半角标点）、发送/换行；
Z 行 Shift/删除比字母键宽，A 行左右各缩进半个键，上排 `q`–`p` 下拉输入 `1`–`0`，中排 `a`–`l` 和下排 `z`–`m` 下拉输入常用符号（中文全角下支持成对标点自动补全，半角/英文态自动切对应 ASCII 符号）。
中文全键盘下，标点键轻点上屏 `，`，快速双击改上屏 `。`；英文态显示 `.` / `,`（轻点 `.`、长按 `,`）。
非组合态下，长按空格或直接横向拖动空格键即可进入触控板模式移动光标（其余键帽同步淡化反馈），不干扰字母连打。
发送/搜索/完成等非默认回车键用强调色高亮，长按换行。`123` 打开三列数字九宫格，
右侧一列是删除、空格、回车和 ABC；九宫格的「符」打开分类符号面板，字母层长按 `123` 也能直接打开。
没有输入时顶栏显示「文山」、当前模式与全/半角状态以及收起键；开始输入后同一位置换成候选词块，点右侧展开键
看全部候选。

## 结构

- `Shared/AppGroup.swift`：App Group 标识和共享目录路径。
- `Shared/KeyboardSettings.swift`：本机键盘偏好（模式、页大小、强调色、字号、触感、诊断）。
- `Shared/KeyboardDiagnostic.swift`：只记事件名和内存读数的诊断日志。
- `WenshanHost/`：宿主 App。
  - `Assets.xcassets`：App 图标。`swift/Sources/icon` 生成满版 1024 图，圆角由 iOS 自己裁。
  - `ContentView.swift`：启用说明、用户数据统计/清空、测试输入框。
    另有「键盘」和「诊断」两组设置。
- `WenshanKeyboard/`：键盘扩展。
  - `WenshanBridge.swift`：`WenshanCore` 的 Swift 门面，唯一持有引擎状态的地方；打开中文和英文
    词表只是 mmap 加校验文件头，和按键一样在主线程，不加锁。光标前正文由 VC 经 `KeyboardModel.contextBefore` 提供。
  - `KeyboardModel.swift`：Swift 侧只保留 Shift 状态和宿主上下文；拼音组合、
    标点、中英模式、英文候选、空格/回车/退格和自动补空格在 `WenshanCore`。
  - `KeyboardComponents.swift`：分档尺寸、动态色板和连体按键气泡；`KeyGridView.swift`：单视图零死区键区与触摸/手势管线；`KeyRows.swift`：字母页和数字页的键位规格定义；`CandidateViews.swift`：空闲工具栏、候选条（含微滑救回）与带词长快筛的全量候选网格；`SymbolPanelView.swift`：分类符号面板；`TextGridView.swift`：两个面板共用的分列网格；候选条与网格关闭了 scroll edge effect，否则文字会被边缘模糊盖住。
  - `KeyboardViewController.swift`：生命周期、布局、渲染，以及按键动作（`KeyAction`）的分发。
  - `DocumentWriter.swift`：往宿主正文写 marked text（含帧级 XPC 合并）、上屏、删除和移光标的唯一入口。
- `WenshanUITests/`：宿主 App 冒烟测试。
- `project.yml`：XcodeGen 工程定义；`.xcodeproj` 和 Info.plist 是生成物，不入库。

## 数据流

```
App Group: group.<IOS_BUNDLE_ID>（默认 group.im.wenshan.ios）
CloudKit:  iCloud.<IOS_BUNDLE_ID>（默认 iCloud.im.wenshan.ios）
  └─ Data/
       ├─ freq.tsv
       ├─ userdict.tsv
       ├─ phrases.tsv
       ├─ touch_calibration.json（26 键盲打热区偏移，本地 EMA）
       ├─ diagnostic.log（可选，只记事件名和内存读数）
       ├─ Clipboard/（跨端剪贴板索引、缩略图与按需原图缓存）
       └─ Library/Preferences/*.plist（键盘偏好，UserDefaults suite）
WenshanKeyboard
  ├─ 直接 mmap 扩展 Bundle 里的 dict.bin 和 english.bin，随 App 一起更新，不整块复制
  └─ 用户数据写共享目录；没有完全访问时退回扩展 Documents
```

所有包名、App Group 与 CloudKit 容器均在运行时从 `Info.plist` 读取（由根目录 `Signing.xcconfig` 注入），
无需改源码即可通过 `signing.local.env` 切换到自己的开发者标识。

开 `RequestsOpenAccess` 用于读写共享目录以及经个人 iCloud 私有库双向同步跨端剪贴板；词频和自造词仅保存在本机。关闭完全访问时，
基础输入仍可用，学习记录与本地剪贴板只存在键盘自己的沙箱里。

## 构建

依赖 Xcode、XcodeGen。图标由 `swift/Sources/icon` 生成，只影响构建，不进 App：

```sh
brew install xcodegen
sh ios/scripts/build.sh                     # 模拟器调试包（无需开发者账号，默认包名 im.wenshan.ios）

# 真机安装或 TestFlight 上传前，先配置自己的签名信息（signing.local.env 已被 gitignore）：
cp signing.example.env signing.local.env
sh ios/scripts/install.sh                   # 真机直装
sh ios/scripts/testflight.sh --archive-only # 本地验证 Release 归档
sh ios/scripts/testflight.sh --upload       # 归档、上传 TestFlight 并自动等待分发
```

脚本会：

1. 把根目录 `dict.bin` 和 `english.bin` 复制到 `ios/build/`；
2. 用 `swift/Sources/icon` 生成 1024×1024 的 `AppIcon.png`；
3. 用 `xcodegen` 生成 Xcode 工程（本地 Swift Package `swift/`）；
4. 用默认 ad-hoc 签名构建模拟器 App。

产物在 `ios/build/DerivedData/Build/Products/Debug-iphonesimulator/WenshanHost.app`。

不要给构建或测试加 `CODE_SIGNING_ALLOWED=NO`。未签名的键盘扩展没有 App Group
entitlements，iOS 27 模拟器会把它判成无效键盘，输入时永远弹系统键盘。

## 测试

宿主 App 冒烟测试：

```sh
cd ios
xcodebuild test -project Wenshan.xcodeproj -scheme WenshanHost \
    -destination 'platform=iOS Simulator,id=<模拟器 UDID>' \
    -derivedDataPath build/DerivedData
```

键盘输入在无头模拟器里用 argent 验证：

```sh
argent run boot-device --udid <UDID> --headless
argent run reinstall-app --udid <UDID> --bundleId im.wenshan.ios \
  --appPath "$PWD/ios/build/DerivedData/Build/Products/Debug-iphonesimulator/WenshanHost.app"
argent run launch-app --udid <UDID> --bundleId im.wenshan.ios
```

CoreSimulator 每次启动会自动挂一个硬件键盘，软件键盘因此不出现。用 JXA 调
`SimDevice.setHardwareKeyboardEnabled:keyboardType:error:` 断开它，再聚焦输入框：

```sh
osascript -l JavaScript -e '
ObjC.import("Foundation");
function run([udid, developerDir]) {
  $.NSBundle.bundleWithPath("/Library/Developer/PrivateFrameworks/CoreSimulator.framework").load;
  const context = $.NSClassFromString("SimServiceContext").sharedServiceContextForDeveloperDirError(developerDir, null);
  const device = context.defaultDeviceSetWithError(null).devicesByUDID.objectForKey($.NSUUID.alloc.initWithUUIDString(udid));
  const error = Ref();
  device.setHardwareKeyboardEnabledKeyboardTypeError(false, 0, error);
}' <UDID> "$(xcode-select -p)"
```

然后在宿主 App 里启用文山键盘（设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → 第三方键盘 → 文山），
聚焦测试输入框，用 `argent run describe` 取按键坐标或直接用可访问标识。

整套流程可以无头跑，不要打开 Simulator 前台。2026-11 实测：无头模拟器里点 `nihk` +
空格，测试输入框上屏「你好」，候选条正常。连续点击间隔 1.2 秒以内时 argent 会丢键，
每次点击后等 2.5 秒才稳定；跑过 `xcodebuild test` 后 `describe` 读不到元素，要重启模拟器。

## 内存

之前的 Go 规则层版本在模拟器（iPhone 18 Pro，iOS 27.2，Debug）实测：键盘扩展启动约 30 MB，
完成一次上屏约 32 MB，50 次连续上屏后约 23 MB，收起键盘后回落到约 20 MB；
词表通过文件 mmap，没有整块读入内存。Swift 版换了规则层，这组数字需要
重新测；结构上仍是 mmap 词表，预计同一量级。

模拟器不执行键盘扩展的 jetsam 上限。真机 Release 构建仍需用 Instruments 测冷启动、
首次输入、100 次上屏和 10 分钟空闲；目标控制在 50 MB 以内，给系统留余量。

## 已知边界

- 还没有真机内存数据；诊断日志已能记 `phys_footprint` 和可用余量，真机 Release
  仍需用 Instruments 测冷启动、首次输入、100 次上屏和 10 分钟空闲，目标控制在
  50 MB 以内（fcitx5-ios 记录的键盘扩展 jetsam 硬上限是 77 MB）。
- iPad/横屏高度和字号是按档位估算，未做截图校准。
- 还没有硬件键盘映射；触感需要完全访问。
- 词频、自造词与短语目前只在本地，未接同步；跨端剪贴板历史通过用户个人 CloudKit 私有库双向同步。`phrases.tsv` 目前需要手动放到
  App Group 的 `Data/` 下，宿主还没有短语编辑器。
- 没有 App Group 的免费签名会退回扩展自己的 Documents，主 App 看不到学习记录。
- 中文词表约 17 MB、英文词表约 0.7 MB，打包在扩展 Bundle 里；App 体积和扩展内存是两回事。
