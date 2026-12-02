# KKRemote Apple Watch 真机测试

手表通过已配对的 iPhone 查看所选 Mac 应用窗口。iPhone 使用现有 KKRemote 会话，在手表请求时从最近的解码帧生成 JPEG。手机与手表使用独立测试版的 bundle ID，可与原有 KKRemote 客户端并存。测试时保持 iPhone 配套 App 在前台，进入后台会断开 Mac 会话。

## 安装

从仓库根目录执行以下命令。签名团队配置在忽略的 `Config/Signing.local.xcconfig`。连接默认值可沿用 `Config/Connection.local.xcconfig`，也可在 iPhone 上填写。

```sh
xcodegen generate --spec Apps/WatchLab/project.yml
open Apps/WatchLab/KKRemoteWatchTest.xcodeproj
```

先用 `KKRemoteWatchPhone` scheme 运行到已配对的 iPhone，再用 `KKRemoteWatch` scheme 运行到实体 Apple Watch。支持 iOS 18 和 watchOS 11 起。Mac Host 需要支持物理窗口捕获和窗口控制，使用原有地址与配对。

## 一轮验收

1. 在 Mac 打开一个空的测试聊天或下面的独立输入测试窗口。
2. 在 iPhone 打开 **KKRemote Watch Test**，点 **连接 Mac → 窗口**，选中目标窗口，确认可以看到画面。
3. 在手表打开 **KKRemote**。转表冠缩放，拖动平移。轻点画面可设定下一次放大的中心。表上先缩放本地图片，再请求可见区域的裁图；停留时约每两秒请求新画面。
4. 点 **定位**，再点画面中真实的输入框。等 **回复** 可用后，点 **回复 → 听写或输入**，使用系统听写，说一句话并核对文字。
5. 点 **发送并回车**。手表会等待 Mac 确认文字输入，再发回车。独立测试窗口应显示“已收到：”与所说的文字。遇到回执超时，先看 Mac 界面确认实际结果。

### 独立输入测试窗口

此窗口只回显收到的文字，可用来验收中文、焦点和回车。从仓库根目录启动后，在手机窗口目录查找 **KKRemote Watch 输入测试**。

```sh
mkdir -p .build/watch-fixture
swiftc Apps/WatchLab/Tests/Fixture.swift -o .build/watch-fixture/WatchInputFixture
.build/watch-fixture/WatchInputFixture
```

### 自动回归

在项目目录用 `KKRemoteWatchPhone` scheme 对选定的 iPhone 模拟器执行 `build-for-testing`。随后从仓库根目录运行以下命令，替换为本机的实际路径。Host 二进制需具有屏幕录制与辅助功能权限。脚本使用独立临时端口、一次性配对配置和专用测试窗口，不修改日常 Host 的配置。

```sh
python3 Apps/WatchLab/Tests/run-mac-roundtrip.py \
  --host-binary "$MAC_HOST_BINARY" \
  --products "$SIMULATOR_BUILD_PRODUCTS" \
  --simulator "$IPHONE_SIMULATOR_UDID"
```

测试经过实际的窗口目录、解码帧和 Mac 输入回执，检查全窗与裁图、坐标映射、过期目标以及重复提交。测试直接调用 iPhone 侧的 WatchConnectivity 消息处理入口。表冠手感、系统听写和无线传输需要用配对真机验收。

配套 App 的真机联调启动参数 `--watch-input-fixture` 会在前台连接并自动选择上面的专用窗口。可通过启动环境临时指定 `KK_WATCH_TEST_HOST`、`KK_WATCH_TEST_PORT` 和 `KK_WATCH_TEST_KEY`，使用直接 ICE 连接局域网测试 Host。退出后正常启动即可回到保存的连接配置。联调模式只将全窗图、局部裁图、点击确认和回车确认的次数写入手机沙盒 `Documents/watch-fixture-counts.json`。

本次自动回归使用同版本的本地 Mac 控制 Host、H.264、720p、30 fps 和直接 ICE。控制 Host 的本地开发构建可在仓库根目录使用以下命令生成，签名设置来自本机配置。

```sh
xcodebuild -project KKRemote.xcodeproj -scheme KKRemoteLabMac -configuration Release \
  -destination 'platform=macOS' -derivedDataPath .build/watch-host \
  CODE_SIGN_ENTITLEMENTS=Config/TransportLabMac-NativeWorkspace.entitlements \
  CODE_SIGN_IDENTITY='Apple Development' build
```

该签名配置用于受系统辅助功能和屏幕录制权限约束的跨应用控制。以物理窗口模式运行即可，测试无需创建虚拟显示器。
