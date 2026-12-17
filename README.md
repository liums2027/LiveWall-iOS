# LiveWall — 免费无水印 iOS 实况壁纸制作工具（原生 SwiftUI）

直接使用苹果官方 `AVFoundation` + `CoreMedia` + `PhotoKit` 原生接口，把相册里的任意视频截取、裁切后一键保存为原生无水印实况照片（Live Photo），可直接设为 iPhone 锁屏实况壁纸。

## 如何获取 `.ipa` 安装包（无需 Mac）
1. 将本仓库推送到你的 GitHub。
2. 打开仓库顶部的 **Actions** 页面，等待 **Build iOS IPA** 自动编译完成（约 1~2 分钟）。
3. 点击本次运行记录，在底部 **Artifacts** 处下载 `LiveWall-iOS-IPA` 并解压出 `LiveWall.ipa`。
4. 使用 **SideStore / AltStore / 爱思助手自签 / 巨魔（TrollStore）** 安装到 iPhone 即可。
