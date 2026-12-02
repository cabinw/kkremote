# 连接动画（点阵墨雨 → 首帧成像）

KKRemote 建立连接时的等待与首帧呈现动画原型。纯 HTML/Canvas，无外部依赖，直接用浏览器打开即可。

| 文件 | 内容 |
|---|---|
| `connect-demo.html` | 完整连接动画（Ink & Paper 主题）：等待墨雨 → 首帧落墨成像 → 点阵展开成真实画面 → 放大到正式尺寸 |
| `dot-rain-palettes.html` | 等待动画本体 + 15 套配色（原版、11 套参考配色、3 套原创：Prism Spectrum / Ember Rise / Ink & Paper） |
| `tools/` | 对照参考视频测量节奏用的分析脚本（见下文） |

## connect-demo.html 时间线

首帧到达后共 4.2 s：

| 阶段 | 时长 | 表现 |
|---|---|---|
| 连接中 | 直到首帧（Demo 自动 5 s） | Ink & Paper 点阵墨雨，2.5 s 循环 |
| 落墨成像 | 1.6 s | 墨滴自上而下落到 96 × 60 格点，落定时由墨色变为画面颜色；点大小按明暗（半调，越暗越大）；墨雨同步退场 |
| 预览停留 | 0.4 s | 低分辨率点阵画面 |
| 点阵展开 | 1.4 s | 整屏所有点同时缓慢撑大；每个点是一扇圆窗，透出清晰原图，填满后即为真实画面（无模糊过渡） |
| 放大 | 0.8 s | 真实画面放大到正式尺寸，出现圆角与阴影 |

操作：空格 = 立即收到首帧，R = 重新播放，可调 0.25×–2× 速度，可选择或拖入自己的截图（裁切为 16:10）。

调试参数：`?t=8.2&still=1` 冻结在某一时刻；`?sheet=6,7.5,8.4` 输出多个时刻的拼图；`?t=7&bench=1` 在标题栏显示单帧耗时。

## 等待动画的节奏来源

节奏按参考视频（1080×1080、30 fps、2.5 s 循环）逐帧测得：

- 每个格点在自己的出生时刻亮起，静止约 0.1 s 后像受重力一样缓慢加速下落，寿命 1.2–1.7 s，只落 5–9 格，带衰减拖尾；
- 出生时刻自上而下扫过；左上光斑 0.87 s 最亮，右侧光斑 1.2 s 最亮，整体 1.3 s 达峰、2.3 s 回落。

`dot-rain-palettes.html?sheet=540` 会把 75 帧渲染为 15×5 拼图，可据此重新对比：

```sh
# 参考视频 → 原始帧
ffmpeg -i reference.mp4 -vf "scale=540:540,format=rgb24" -f rawvideo ref540.rgb
uv run --with numpy tools/analyze.py ref540.rgb 540 ref        # 各区域亮度 / 拖影曲线 → ref.json
uv run --with numpy tools/kymo.py ref540.rgb 540 kymo_ref.png  # 列向时间切片，看下落轨迹
# 对 HTML 拼图切出的帧做同样处理（输出名 mine），再：
python3 tools/compare.py mine
```

参考视频与中间产物不入库。

## Mini Pad 真机播放

Duo 展开或 iPad mini 进入 Mini Pad 后，点 Mac 卡片即可播放。设备选择页、连接画面和键盘共用浅灰底色（`#F5F5F5`）。客户端把本页随 App 打包，在键盘上方用 WKWebView 运行 Ink & Paper 渲染器。点阵按键盘上方的可用宽高排列，旋转设备时重新布局。Host 的微缩图先到时，点阵按桌面原始比例取色，等待清晰帧。若视频先到，渲染器直接从该帧取色。点阵展开后，完整桌面衔接到实时视频。“减少动态效果”开启时，客户端在实时画面就绪后直接显示桌面。

要在 Mac 上验证迟帧时的衔接，在仓库根目录运行 `swift Tests/MiniPadConnectionBridgeProbe.swift`。检查使用合成图像和本地 WKWebView。
