# ClickThrough

ClickThrough 是一款 Windows 小工具：把任意窗口浮在游戏画面之上，正常显示、正常播放，而鼠标点击会完全穿透到下面的游戏，全程不抢焦点。适合挂机打游戏时在旁边看视频、看文档。

## 主要功能

- 任意窗口都能浮在游戏上层，鼠标点击直接落到下面的游戏，不打断操作
- 锁定后置顶且不抢焦点，游戏里该怎么点还怎么点
- 快捷键在不透明度 0%、自定义、100% 三档之间循环，0% 时画面看不见但仍在播放；中间档可在系统设置里用滑块或输入框调 1–99
- **截图置顶贴图**（参考开源项目 [ScreenSnip](https://github.com/kunkel321/ScreenSnip) / [ScreenPinKit](https://github.com/InterwovenCode/ScreenPinKit) 思路）：`Ctrl+Alt+A` 框选截图直接置顶悬浮，`Ctrl+Alt+V` 贴出剪贴板图片，支持拖动、滚轮缩放、`Ctrl+滚轮`调透明度、单张鼠标穿透、复制与另存 PNG
- 系统设置里手动挑顶层、底层窗口（支持搜索筛选、权限标记与一键互换），可选开机自启和启动后自动锁定
- 遇到高权限窗口触发 `(5) 拒绝访问` 时可弹窗一键以管理员身份重启，平滑交接不触发求救误报
- 三道保险：全局热键解锁、退出时自动清理、看门狗子进程兜底
- 万一锁住解不开，再双击一次程序会自动把粘住的窗口解开
- 托盘菜单 / 设置内支持检查 GitHub Releases，发现新版本可在软件内直接下载更新

## 下载

最新版本：

- [GitHub Releases](https://github.com/axuanya7/ClickThrough/releases/latest)
- [ClickThrough-Setup.exe](https://github.com/axuanya7/ClickThrough/releases/latest/download/ClickThrough-Setup.exe)（安装版）
- [ClickThrough.exe](https://github.com/axuanya7/ClickThrough/releases/latest/download/ClickThrough.exe)（便携版）

推荐使用安装版，安装时可以选择安装位置，更新时可在软件内直接下载替换。装完在「设置 → 应用」里可以正常卸载。便携版解压即用，配置写在 exe 同目录。

程序用 AutoHotkey 编译，会注册全局热键、修改其他窗口的样式，Defender 和国产杀软大概率误报，属于这类工具的共性。SmartScreen 提示时点「更多信息」→「仍要运行」；文件被删就把它加进排除项。

## 使用说明

1. 启动后没有主窗口，只在右下角托盘放一个图标。
2. 按 `Ctrl+Alt+2` 选「顶层窗口」，也就是你打算浮在上面的那个（浏览器、播放器等）。
3. 按 `Ctrl+Alt+D` 锁定：该窗口变置顶、鼠标完全穿透。再按一次解锁。
4. 右键托盘图标可以打开系统设置、检查更新、打开日志或退出。

| 热键 | 作用 |
|---|---|
| `Ctrl+Alt+1` | 选择底层窗口（游戏本体，点击穿透后落到它上面） |
| `Ctrl+Alt+2` | 选择顶层窗口（浮在上面看的那个） |
| `Ctrl+Alt+D` | 锁定 / 解锁 |
| `Ctrl+Alt+S` | 不透明度 0% → 自定义 → 100% 循环 |
| `Ctrl+Alt+A` | 框选截图并置顶贴图（左键拖框选，右键/Esc 取消） |
| `Ctrl+Alt+V` | 把剪贴板图片置顶贴图 |
| `Ctrl+Alt+H` | 显示 / 隐藏全部贴图 |
| `Ctrl+Alt+Q` | 退出程序 |

### 贴图操作说明

- **拖动**：左键按住贴图直接拖动位置
- **缩放 / 透明度**：鼠标滚轮缩放（25%–400%），`Ctrl + 滚轮` 调整单张不透明度，`1` 或 `0` 还原 100%
- **关闭 / 导出**：双击贴图或按 `Esc` 关闭；`Ctrl+C` 复制、`Ctrl+S` 另存为 PNG
- **右键菜单**：可对单张贴图开启「鼠标穿透」（边框变绿，点击直接穿透到下层游戏），需要取消时可在托盘菜单或系统设置里点「取消全部贴图穿透」

## 配置

主程序同目录会生成两个文件：`overlay-config.ini` 记录你选的窗口和设置（中间档不透明度是 `[app]` 下的 `alpha_custom`，1–99，默认 50），`overlay-log.txt` 是运行日志。安装版默认装在 `%LOCALAPPDATA%\Programs\ClickThrough`，安装时也可以改到别的位置。

## 出问题了

- **窗口锁住点不动**：再双击一次程序，它会把粘住的窗口解开。也可以在命令行跑 `ClickThrough.exe --unlock`。
- **热键没反应**：如果游戏以管理员身份运行，本程序也要用管理员身份启动，否则热键送不进去。
- **想看日志**：托盘菜单 → 打开日志，或直接看主程序同目录的 `overlay-log.txt`。
- 多显示器和多倍 DPI 场景没有做严格测试。
