<p align="center">
  <img src="docs/assets/icon.png" width="88" height="88" alt="">
</p>
<h1 align="center">Snaplet</h1>
<p align="center">在 Mac 菜单栏截长图、识别文字、抠图、标注和录屏。</p>
<p align="center">
  <a href="README.en.md">English</a> ·
  <a href="#快速开始">快速开始</a> ·
  <a href="docs/guide.md">使用指南</a> ·
  <a href="PERFORMANCE.md">性能测试</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/menu-zh-dark.png">
    <img src="docs/assets/menu-zh.png" width="330" alt="Snaplet 中文面板，包含区域、窗口、全屏截图及其他工具">
  </picture>
</p>

## 快速开始

**Snaplet 1.6.0** 适用于 Apple 芯片 Mac，最低系统为 macOS 15。建议使用 Xcode 26 或更新版本构建。

```sh
git clone https://github.com/FivespeedDoc/Snaplet.git
cd Snaplet
./build.sh
open dist/Snaplet.app
```

首次截图时，在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中允许 Snaplet。只编辑已有图片无需录屏权限。构建脚本使用本机临时签名。

## 默认快捷键

按住 Control（⌃）和 Shift（⇧），再按对应的数字键。

| 快捷键 | 操作 |
| --- | --- |
| ⌃⇧1 | 打开或收起菜单栏面板 |
| ⌃⇧2 | 框选并复制文字或条码内容 |
| ⌃⇧3 / ⌃⇧4 / ⌃⇧5 | 分别截取当前屏幕、选区或窗口 |
| ⌃⇧6 | 框选正文后向下滚动，再按一次完成长截图 |
| ⌃⇧7 | 框选录屏区域，再按一次停止 |

截图默认复制到剪贴板。点击预览即可标注，也可以把预览拖进其他应用。截长图时让相邻画面保留一部分重叠内容，预览停止更新时稍微向回滚动。

**分享前请留意**　文字识别和抠图均在本机运行，历史默认只保留到退出应用。可编辑的 `.snaplet` 项目包含原图。需要遮挡敏感信息时，用实色形状盖住内容，再导出 PNG。

运行 `./test.sh` 做功能测试，`./Tools/scroll-replay.sh` 验证长图拼接。自行分发前请统一替换项目中的 `org.example` 前缀。
