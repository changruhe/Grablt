# GrabIt

一款简洁好用的社交媒体内容提取工具，支持从抖音、小红书、微博等平台下载图片、视频和 Live Photo。

## 功能特性

- **多平台支持**：抖音、小红书、微博
- **多种格式**：图片、视频、Live Photo（实况照片）
- **一键保存**：自动保存到系统相册
- **批量下载**：支持提取整个作品集
- **自动重试**：下载失败时智能重试

## 环境要求

- iOS 15.0+ / macOS 12.0+
- Xcode 14.0+

## 快速开始

1. 克隆项目到本地
2. 使用 Xcode 打开 `GrabIt.xcodeproj`
3. 选择目标设备运行

## 使用方法

1. 复制社交媒体链接（抖音、小红书、微博）
2. 粘贴到应用输入框
3. 点击提取按钮
4. 选择需要保存的内容
5. 内容将自动保存到相册

## 项目结构

```
GrabIt/
├── GrabItApp.swift          # 应用入口
├── ContentView.swift        # 主界面
├── GrabViewModel.swift      # 业务逻辑
├── Models.swift             # 数据模型
├── LinkParser.swift         # 链接解析
├── DouyinService.swift      # 抖音服务
├── WeiboService.swift       # 微博服务
├── XhsService.swift         # 小红书服务
├── DownloadManager.swift    # 下载管理
├── PhotoSaver.swift         # 照片保存
├── LivePhotoAssembler.swift # Live Photo 合成
└── CacheManager.swift       # 缓存管理
```

## 技术栈

- SwiftUI
- WKWebView
- AVFoundation
- Photos

## 许可证

MIT License
