# GrabIt

A concise and efficient social media content extraction tool, supporting downloading images, videos, and Live Photos from platforms such as Douyin, Xiaohongshu, and Weibo.

## Features

- **Multi-Platform Support**: Douyin, Xiaohongshu, Weibo
- **Multiple Formats**: Images, Videos, Live Photos
- **One-Click Save**: Automatically save to system photo library
- **Batch Download**: Supports extracting entire collections
- **Auto Retry**: Smart retry upon download failure

## Requirements

- iOS 15.0+ / macOS 12.0+
- Xcode 14.0+

## Quick Start

1. Clone the project to local
2. Open `GrabIt.xcodeproj` with Xcode
3. Select target device and run

## Usage

1. Copy social media link (Douyin, Xiaohongshu, Weibo)
2. Paste into application input field
3. Click Extract button
4. Select content to save
5. Content will be automatically saved to photo library

## Project Structure

```
GrabIt/
├── GrabItApp.swift          # App Entry Point
├── ContentView.swift        # Main Interface
├── GrabViewModel.swift      # Business Logic
├── Models.swift             # Data Models
├── LinkParser.swift         # Link Parsing
├── DouyinService.swift      # Douyin Service
├── WeiboService.swift       # Weibo Service
├── XhsService.swift         # Xiaohongshu Service
├── DownloadManager.swift    # Download Manager
├── PhotoSaver.swift         # Photo Saving
├── LivePhotoAssembler.swift # Live Photo Assembly
└── CacheManager.swift       # Cache Management
```

## Tech Stack

- SwiftUI
- WKWebView
- AVFoundation
- Photos

## License

MIT License