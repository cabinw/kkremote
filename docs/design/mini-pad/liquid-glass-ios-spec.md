# Mini Pad Liquid Glass：iOS 实施说明

本文是 [liquid-glass.html](liquid-glass.html) 的落地说明，交给 iOS 客户端会话执行。设计稿是唯一的视觉依据。本文规定布局数值、交互规则、要改的代码、对 Host 的依赖、分阶段计划和验收项。数值单位均为 pt，参考屏为 Duo 内屏 669 × 951（竖屏）。

## 1. 目标

1. **竖屏融合模式（最高优先级）**：整屏铺 Mac 壁纸，前台窗口自动调整到键盘上方的可见区域，键盘是一块悬浮玻璃板，四周露出壁纸。
2. **自有虚拟键盘**：键位与 iOS 原生键盘完全一致，便于盲打；只发按键，不带输入法。原生键盘上方的空白放 vibe 快捷细行，下方的空白放 Dock。
3. **全面使用液态玻璃**：工具栏、键盘板、触控板、会话面板、提示胶囊统一使用玻璃材质。
4. **保留双触控板**：视图 + 指针两块触控区，和键盘占同一块区域，可以一键切换。
5. **方向键收成一个 →**：轻点发 →，长按弹出四向花瓣。
6. **切回 App 秒级恢复**：先显示最后一帧，后台续上会话，期间的按键排队补发。
7. **不锁屏**：连接、断开和恢复都不出现锁屏或解锁页，断开也不锁定 Mac。

**不做的事**：
- 不重新启用虚拟显示器（见仓库根目录 `AGENTS.md`）。
- 不改传输、编码和 Host 窗口生命周期的实现。这些属于通信侧，第 9 节列出需要它们配合的点。
- 不默认弹系统键盘。

## 2. 现状代码地图

| 文件 | 现在做什么 | 本次改动 |
|---|---|---|
| `Apps/TransportLab/Sources/MobileInteraction/MiniPadWorkspace.swift` | Mini Pad 主界面：`VStack { 画面; dockBar; 键盘或触控板; MiniPadShortcutRow }`，进入时打开物理桌面（`displayID != nil`） | 重构为 `ZStack` 分层布局；新增竖屏窗口模式；切换布局状态 |
| `MiniPadKeyboard.swift` | `MiniPadShortcutRow`（`/ @ \` Tab ⌘C ⌘V Esc ⌃C`）和 `MiniPadKeyboard`（已按原生键位以 669 宽为基准排列） | 键位保留；改为玻璃样式；地球和回车的行为、图标调整；快捷行换成新的细行 |
| `MiniPadTrackpad.swift` | 双触控板手势机 `MiniPadGestureMachine`，`MiniPadPanelLayout` 按黄金分割切出左（auxiliary）和右（primary） | 逻辑不变；外观换玻璃；放进新的区域 |
| `MiniPadDraftSheet.swift` | 系统键盘或听写草稿，确认后整段发送 | 保留，作为地球键长按和麦克风的入口 |
| `MiniPadStartView.swift` / `MiniPadConnectionGrid.swift` | 开始页、连接点阵动画、`MiniPadPalette` | 第 4 阶段再处理连接动效（见第 8 节） |
| `IOSLabView.swift` | 判断是否进入 Mini Pad（`hingeFullyOpen` 等）；`scenePhase == .background` 时 `model.stop()`，回前台等 1.5 s 后完整重连 | 秒级恢复的客户端部分 |
| `LabModel.swift` | `sendInput(kind:key:modifiers:)`、`sendMiniPadShortcut("spotlight" / "inputSource")`、`updateWindowViewport(_:displayScale:)`（窗口来源时触发 Host `resize`）、`selectRemoteWindow`、`remoteAppIcons` | 尽量只调用现有接口；恢复相关的小改动见第 7 节 |
| `Apps/IOSInteractionLab/DeviceTests/MiniPadWorkspaceTests.swift`、`DuoWorkspaceTests.swift` | 设备 UI 测试 | 更新 identifier，补充新用例 |

**现有可直接复用的能力**：
- 窗口来源（`displayID == nil`）且 Host 声明 `windowLayout` 时，`updateWindowViewport` 会防抖 0.35 s 后发 `WindowMessage(action: "resize")`，由 Host 通过 AX 调整窗口尺寸。
- 按键：`model.sendInput(kind: "key", key:, modifiers:)`。Host 的键名表在 `WindowControl.swift`，包括 `return / escape / backspace / tab / left / right / up / down`。
- Dock 图标：`model.remoteAppIcons[app.dockKey]`，`MiniPadWorkspace.dockIcon` 已有按应用选窗口的逻辑。

## 3. 布局判定

| 形态 | 判定 | 画面来源 | 布局 |
|---|---|---|---|
| 内屏竖屏 | Mini Pad 生效，且 `height >= width` | **窗口**（前台窗口） | 第 4 节：融合模式 |
| 内屏横屏 | Mini Pad 生效，且 `width > height` | 物理桌面（沿用现状） | 第 5 节：悬浮工具栏 + 键盘 |
| iPad mini | `compactPad` | 竖屏同内屏竖屏，横屏同内屏横屏 | 按可用区域等比计算 |
| 外屏（折叠） | `hingeClosed` | 当前不走 Mini Pad | 第 6 节，第 4 阶段处理 |

**切换来源的规则**：
- 竖屏进入时选择前台窗口：取窗口目录里第一个应用窗口（`displayID == nil`）。需要确认 Host 目录是否按 CGWindowList 由前到后排序；如果不是，请 Host 加一个 `frontmost` 字段。
- 转到横屏时切回桌面；转回竖屏时恢复上次的窗口。
- 竖屏中点 Dock 图标：沿用 `dockIcon` 的选窗逻辑，同一应用只有一个窗口时直接切换，有多个时弹出按标题选择。

## 4. 竖屏融合模式（第 1 阶段）

### 4.1 分层（由下到上）

1. **壁纸层**：铺满整屏，`scaledToFill`，不留安全区。来源优先级：
   1. Host 下发的壁纸图，依赖第 9 节；
   2. 已有的 `model.miniPadPreview`（桌面颜色预览），放大并加 30 pt 模糊；
   3. `MiniPadPalette` 渐变兜底。
2. **窗口层**：串流画面，放在 `windowRect` 里。圆角 16 pt，连续曲率；外阴影 `y 20, blur 50, 黑 50%`。
3. **玻璃板层**：键盘或触控板模式时显示，见 4.3。
4. **浮层**：方向花瓣、恢复提示胶囊、会话面板。

### 4.2 几何

设屏宽 `W`、屏高 `H`、`NS = W / 720`（720 是量原生键盘时截图的宽度）。参考屏 669 × 951 时 `NS = 0.929`。

| 名称 | 公式 | 669 × 951 时 |
|---|---|---|
| 统一边距 `M` | 10 | 10 |
| 玻璃板顶 `panelTop` | `630 · NS`，即原生键盘面板顶 | 585 |
| 键盘行顶 `rowsTop` | `686 · NS` | 637 |
| 键高 `KH`、行距 `VG` | `53 · NS`、`16 · NS` | 49.2、14.9 |
| 键盘行底 `rowsEnd` | `rowsTop + 4·KH + 3·VG` | 878.6 |
| 细行 | 高 34，垂直居中于 `panelTop…rowsTop` | y ≈ 594 |
| Dock 带 | `rowsEnd + 6` 到 `H − M` | 885…941 |
| 玻璃板 | `x = M`，`w = W − 2M`，`y = panelTop`，`bottom = H − M`，圆角 34 | 10, 585, 649 × 356 |
| `windowRect`（键盘或触控板打开） | `x = M`，`y = safeTop + 4`，`w = W − 2M`，`h = panelTop − M − y` | 10, 34, 649 × 541 |
| `windowRect`（收起） | `h = H − M − 64 − y`，底部留给胶囊 | 10, 34, 649 × 843 |

- **键位**：`MiniPadKeyboard` 现在的 669 基准坐标（行起点 18 / 50 / 114.3，键距 64.2，键宽 55，行 y 0 / 63.7 / 127.7 / 191.3，键高 49.5）与量到的原生键位误差在 1 pt 内，**保持不变**，只把容器放进 `rowsTop…rowsEnd`。键的绝对 x 位置要和原生一致，所以键盘容器横向铺满全屏宽 `W`，不随玻璃板内缩 10 pt。
- **viewport 上报**：键盘打开、收起、旋转时，用 `windowRect.size` 调用 `model.updateWindowViewport(size, displayScale:)`。

### 4.3 玻璃板内容

| 区域 | 键盘模式 | 触控板模式 |
|---|---|---|
| 细行（4.4） | 显示 | 显示 |
| 键盘行区 | `MiniPadKeyboard` 四行 | `MiniPadTrackpad`，横向从 `20·NS` 到 `W − 20·NS`，左右两块按 `MiniPadPanelLayout`（黄金分割，间距 10） |
| Dock 带（4.5） | 显示 | 显示 |

两种模式下玻璃板的尺寸完全相同，切换时窗口和指针都不动。切换动画：内容交叉淡入淡出 0.2 s；开启「减少动态效果」时直接切换。

### 4.4 快捷细行

左侧按顺序排列，右侧靠右。按钮高 34，胶囊形，背景为白色 8% 叠在玻璃上，按下时 20%。

| 显示 | 发送 | 说明 |
|---|---|---|
| `esc` | `("escape", [])` | 宽 46 |
| `⇧⇥` | `("tab", ["shift"])` | 切换 Agent 模式 |
| `⌃C` | `("c", ["ctrl"])` | 中断或清空 |
| `/` | `("/", [])` | |
| `@` | `("2", ["shift"])` | 与现有实现一致 |
| `⇧↵` | `("return", ["shift"])` | 换行但不提交 |
| `→` | `("right", [])` | 长按四向，见 4.6 |
| 右侧 `⌘` | 粘滞修饰键 | 点一次作用于下一个按键并亮起，双击锁定，再点取消。⌃ 和 ⌥ 放进长按 `⌘` 弹出的小菜单 |
| 右侧切换 | 键盘 ⇄ 触控板 | 分段控件。保留 identifier `miniPadInputMode` |

- 每个按钮都要设置 `accessibilityLabel`（中文用途，如「中断」「切换模式」）和 identifier `miniPadShortcut-<Id>`。
- 原有的 ⌘C / ⌘V 改为：⌘ 粘滞后按 c / v。

### 4.5 Dock 带

- 内容：最左一个「全部应用」按钮（`square.grid.3x3`），然后是 `remoteAppIcons`，按 Host 目录顺序排列。图标 38，间距 12，水平居中。超出宽度时可以横向滚动，最后一个图标要能完整滚出来，参考现有 `dockAtEnd` 的处理。
- 点图标：按 3 节的规则切换窗口。当前窗口所属的应用，图标下方显示 4 pt 小圆点。
- 「全部应用」：弹出玻璃面板，列出目录里所有应用窗口，按应用分组。
- Mac 自身的 Dock：竖屏是窗口来源，不会显示 Mac 的 Dock，无需额外隐藏。

### 4.6 方向键长按

- 轻点（按住不到 0.35 s）：发送一次 `right`。
- 长按到 0.35 s：轻触觉反馈（`.selection`），在按钮上方 12 pt 处弹出直径 150 的玻璃花瓣，内容为 ↑ ← → ↓。
- 手指从按下点位移超过 18 pt 时，按角度选中方向，被选中的瓣变为高亮（白底黑字）。选中后立即发一次，之后 0.4 s 起每 0.08 s 连发；方向改变时重置节奏。
- 松手时停止并收起。位移不足 18 pt 就松手，视为取消，不发送。
- 设置项「方向键默认方向」（默认 →），预留在设置页，第 2 阶段实现。

### 4.7 键盘键的行为调整

| 键 | 现在 | 改为 |
|---|---|---|
| 地球 | 打开系统键盘草稿 | 轻点发 `sendMiniPadShortcut("inputSource")`，切换 Mac 输入法；长按 0.5 s 打开系统键盘草稿，作为中文和 emoji 的兜底 |
| 麦克风 | 听写草稿 | 不变 |
| 回车 | 图标 `magnifyingglass` | 图标改为 `return.left`，发送 `("return", [])` |
| 其他键 | — | 键位、数字和符号层不变 |

### 4.8 窗口适配与过渡

- 键盘打开、收起时，客户端先用动画把当前帧移动和缩放到新的 `windowRect`：顶部对齐，等比铺满，超出部分裁掉，时长 0.3 s。Host 调好窗口尺寸、新帧到达后直接替换。
- `resize` 失败、超时，或应用拒绝调整尺寸时（`windowError`），改为等比完整显示在 `windowRect` 内，空出的地方露出壁纸。不弹错误框，只在 Debug 下记录日志。
- 窗口层自身不加任何工具条。指针、点击和滚动的坐标继续用 `viewport.geometry` 换算。

### 4.9 收起状态

- 玻璃板向下滑出（0.35 s，`spring(response: 0.35, dampingFraction: 0.9)`），窗口扩展到收起状态的 `windowRect`。
- 底部居中一颗玻璃胶囊，高 50，内含键盘、触控板、更多三个按钮，按钮之间用细分隔线隔开。点前两个分别展开对应模式；「更多」打开会话面板（5.3）和应用菜单入口。

## 5. 内屏横屏（第 2 阶段）

### 5.1 布局

- 画面：物理桌面（现状），显示在键盘板上方。
- 键盘板：全宽，顶部圆角 26，玻璃材质。键位按原生排列，水平方向用 `W / 720` 缩放，键高 44，行距 13，上内边距 14，下方留给 home indicator。
- 悬浮工具栏：键盘板上方 10 pt，一行玻璃胶囊，高 44，从左到右：
  1. `esc`
  2. Dock 胶囊：「全部应用」加前 6 个图标
  3. vibe 胶囊：`⇧⇥ ⌃C | / @ ⇧↵ | →`
  4. 弹性空白
  5. `⌃ ⌥ ⌘` 粘滞修饰键
  6. 键盘 / 触控板切换
  7. 更多（会话）
- 用 `GlassEffectContainer(spacing: 10)` 包住整行，让相邻胶囊在动画时可以融合。

### 5.2 触控板模式

键盘板区域换成双触控板，工具栏不变。

### 5.3 会话面板

点「更多」后，从按钮位置弹出玻璃卡片，宽 330，圆角 30。内容从上到下：

| 行 | 数据来源 |
|---|---|
| Mac 名称 + 连接质量（好 / 一般 / 差）· 线路 · 延迟 | `hostName`、`model.mediaRoute` / `networkLabel`、现有接收端遥测里的 RTT |
| 端到端加密 · 当前来源（窗口 / 完整桌面） | `model.selectedRemoteWindow` |
| 快速恢复开关 | 新增偏好，默认开启 |
| 麦克风 / 设置 / 断开 | 断开调用 `model.stop()`，下面写一行「断开只结束串流，不会锁定 Mac」 |
| 显示尺寸滑块（横屏桌面模式） | 第 2 阶段先只读显示当前尺寸 |
| 菜单栏 / Dock 开关 | 第 2 阶段先隐藏，等 Host 支持后再开放 |

## 6. 外屏（第 4 阶段）

- 进入 Mini Pad 的条件新增 `hingeClosed`。外屏铺满显示桌面或窗口，没有锁屏页。
- 右侧竖排三组玻璃胶囊，宽 50，距右边 10，纵向居中：
  1. 听写 / 触控板 / 键盘
  2. Dock
  3. ⌘ / 更多
- 键盘展开时竖排工具栏收起，细行并入键盘顶部，按原生排列以 `W / 720` 缩放，键高 38。

## 7. 秒级恢复（第 3 阶段）

### 7.1 现状

`IOSLabView` 在 `.background` 时调用 `model.stop()`，回到 `.active` 后等 1.5 s，再从头建立连接（`awaitingResumeCatalog` → `restoreViewing`）。

### 7.2 客户端要做的

1. 进入后台前截取当前视频帧（最近一帧解码结果，或用 `drawHierarchy(in:afterScreenUpdates:)` 截视频视图），连同来源 ID、竖横屏、输入模式、缩放和平移一起保存在内存里。
2. 回到前台时立即显示这张帧，画面降低饱和度到 0.75、亮度到 0.82。顶部居中显示玻璃胶囊「正在恢复 · <Mac 名> <已用秒数>」。
3. 恢复期间按下的键放进本地队列：上限 32 个，超过 5 s 的丢弃，底部显示胶囊「已排队 N 个按键 · 恢复后发送」。拿到控制租约后按顺序补发，超时的键直接丢掉。
4. Host 支持快速续连（第 9 节）后，回前台立即续连，去掉 1.5 s 等待。不支持时保留现状逻辑，但第 1 到第 3 步照常执行。
5. 首帧到达后胶囊变成「已恢复 0.3 s」，停留 0.8 s 后淡出。

### 7.3 注意

iOS 会在后台很快挂起 App，连接本身不能一直保持。不要尝试申请音频或 VoIP 后台模式来保活。

## 8. 液态玻璃规范

- **部署目标**：iOS 18.0，当前 SDK 是 iOS 27.2。iOS 26 及以上使用 `glassEffect`，以下回退到材质：

```swift
extension View {
    @ViewBuilder func miniPadGlass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.22), lineWidth: 0.5))
        }
    }
}
```

- **用到的位置**：工具栏胶囊（`Capsule`）、玻璃板（`RoundedRectangle(cornerRadius: 34, style: .continuous)`）、键盘板（顶部圆角 26）、会话面板（圆角 30）、方向花瓣（`Circle`）、提示胶囊。
- **按键本身**：不用 `glassEffect`，性能考虑。白色 17% 到 11% 的渐变，顶部 0.5 pt 高光，按下时 40%。回车键用 `#4B9DFF → #2F7BF0` 的渐变。
- **选中态**：白底（不透明度 85%）黑字。粘滞修饰键亮起时用 `#6FB4FF` 25% 底和浅蓝字。
- **外观**：取消 `MiniPadWorkspace` 里强制的 `.preferredColorScheme(.light)`，改为跟随系统。玻璃上的文字统一用白色。
- **动效**：开启「减少动态效果」时，所有位移动画改为 0.15 s 淡入淡出，玻璃环（第 4 阶段）停在静止帧。
- **连接动效（第 4 阶段，需要先确认）**：设计稿中是桌面颜色预览模糊铺底，中间一个流动的玻璃环加 Mac 名称。现有的 Ink & Paper 点阵动画（`MiniPadConnectionGrid`）是另一个会话做的。替换之前先请用户确认，确认前保持现状。

## 9. 需要 Host / 通信侧配合的点

iOS 会话不改这些，只按协议接入，并在缺失时走兜底逻辑。

| 编号 | 内容 | 状态 | 缺失时 |
|---|---|---|---|
| H1 | 窗口按 viewport 调整尺寸（`resize`） | 已有，`windowLayout` | — |
| H2 | 壁纸：连接时下发当前主显示器壁纸，JPEG 长边 ≤ 1600，≤ 600 KB，例如 `WindowMessage(action: "wallpaper")` | 缺 | 用 `miniPadPreview` 模糊或渐变 |
| H3 | 窗口目录标出前台窗口，或保证按由前到后排序 | 待确认 | 取第一个应用窗口 |
| H4 | 快速续连：Host 保留会话和控制租约 N 分钟（默认 10），客户端带上次的令牌续连，跳过完整握手和目录重拉 | 缺 | 现状重连 + 最后一帧占位 |
| H5 | 断开、空闲时不锁定 Mac | 需要确认 Host 没有锁屏逻辑 | — |

## 10. 分阶段与交付

| 阶段 | 内容 | 依赖 |
|---|---|---|
| P1 | 竖屏融合模式（第 4 节全部）、玻璃组件封装（第 8 节）、键盘行为调整（4.7） | 无，H2 缺失时用兜底 |
| P2 | 横屏悬浮工具栏、方向键长按、会话面板 | 无 |
| P3 | 秒级恢复的客户端部分（7.2 的 1、2、3、5） | H4 到位后完成 7.2 的第 4 步 |
| P4 | 外屏、连接动效 | 连接动效需用户确认 |

每个阶段单独提交并推送到当前分支，提交前按 `AGENTS.md` 检查暂存内容，不提交 `overlay-test/` 和 `ui-gemini/`。

## 11. 验收

**单元测试**（放在 `Tests/` 下，或沿用 `ViewportGeometryTests` 的方式）：
- `windowRect`、`panelTop`、`rowsTop` 在 669 × 951、744 × 1133（iPad mini 竖屏）、951 × 669 三种尺寸下的值。
- 方向花瓣的角度到方向映射，以及 18 pt 阈值。
- 按键排队：上限、5 s 过期、补发顺序。

**设备 UI 测试**（`MiniPadWorkspaceTests`）：
- 竖屏下键盘、触控板、收起三种状态切换，窗口 frame 跟着变化，`miniPadInputMode` 可以点。
- 键位：取 `miniPadKey-q`、`miniPadKey-Space`、`miniPadKey-Return` 的 frame，与原生键位表对比，误差 ≤ 1 pt。
- 细行每个按钮发出的 `(key, modifiers)` 和 4.4 的表一致，可以 mock `LabModel` 或用 Host 回执验证。

**手动走查**（上机）：
1. Duo 竖屏连上 Mac：壁纸铺满，窗口贴着键盘上方，四周 10 pt 缝隙，看不到 Mac 的 Dock。
2. 在 Claude Code 里盲打一句话，按 `⇧↵` 换行、`⇧⇥` 切模式、`esc` 中断，确认终端都有反应。
3. 长按 → 往上滑，确认终端里翻到上一条命令。
4. 切到触控板拖动指针并点击，再切回键盘，窗口位置不动。
5. 收起键盘，窗口变高，底部胶囊可以把键盘叫回来。
6. 切出 App 10 s 再回来：立即看到上一帧和恢复胶囊；期间按的键在恢复后生效。
7. 断开后 Mac 没有锁屏。

## 12. 待确认

1. 竖屏使用窗口来源、横屏使用桌面来源，这个切换规则是否认可。
2. 连接动效是否用玻璃环替换现有的 Ink & Paper。
3. ⌃ 和 ⌥ 放在 `⌘` 的长按菜单里，还是在细行里常驻。
4. 外屏（第 4 阶段）是否要和内屏同步上线。
