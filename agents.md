# AGENTS.md — Window Switch (macOS)

本文件記錄本專案的產品需求、技術棧、架構設計與開發規範。所有 Agent 在進行設計、實作與後續維護時都必須遵守本文件。

---

## 0. 開發流程規範

- **目前狀態**：初版核心功能與 `Window Switch.app` 打包已完成並通過 Release 編譯與簽章驗證。
- 本機打包將簽章後的 App 放在使用者 Library/Application Support/WindowSwitch/Builds 下，於專案 build/ 建立連結並驗證，以避免同步服務重新附加 FinderInfo。
- 後續若有需求變更或架構調整，必須同步更新本文件。

---

## 1. 專案概述

- **專案名稱**：`Window Switch`（App 顯示名稱：`Window Switch` / Bundle：`Window Switch.app`；Swift 模組識別名稱：`WindowSwitch`）
- **目標平台**：macOS 14.0+（本機開發環境：Apple Silicon arm64，macOS 27.0.1，Swift 6.4.2）
- **核心目標**：打造一款輕量、極低延遲的 macOS 原生視窗切換工具，提供視覺化的視窗縮略圖切換體驗：
  - `Cmd + Tab`：跨 App 切換所有**視窗**（Window-level switching），顯示每個視窗的縮略圖。
  - ``Cmd + ` ``：切換**同一個前景 App** 中的不同視窗，同樣顯示每個視窗的縮略圖。

---

## 2. 技術棧與系統 API

- **語言與框架**：原生 Swift + AppKit / SwiftUI
  - **事件攔截**：`CGEventTap`（CoreGraphics），攔截系統原生 `Cmd + Tab`、`Cmd + Shift + Tab`、``Cmd + ` ``、``Cmd + Shift + ` ``，以及面板開啟期間的方向鍵 / `Esc` 與 `Cmd` 放開事件。
  - **視窗列舉與控制**：
    - `AXUIElement`（Accessibility API）：讀取視窗標題、最小化/全螢幕狀態、執行 `AXRaise` / 取消最小化與聚焦。
    - `CGWindowListCopyWindowInfo` + 少量非公開 SkyLight/CGS API（AltTab 同款方案，例如 `_AXUIElementGetWindow`、`CGSMainConnectionID`、`CGSCopySpacesForWindows` / `CGSCopyWindowsWithOptionsAndTags`、`SLPS` 跨 Space 聚焦輔助）：用於完整列舉**所有 Space** 的視窗、標記所屬 Space 編號，並實現精準的跨 Space 跳轉。所有私有符號皆透過動態載入（`dlsym`）並保留公開 API fallback，避免系統更新造成崩潰。
  - **縮略圖擷取**：`ScreenCaptureKit`（`SCShareableContent` + `SCScreenshotManager`，macOS 14.0+ 原生高效率單幀截圖）。
  - **懸浮面板**：AppKit `NSPanel`（`nonactivatingPanel`、`canJoinAllSpaces`、`fullScreenAuxiliary`、`statusBar`/高層級浮動，確保不搶焦點且可在全螢幕 Space 上顯示）搭配 SwiftUI 繪製網格卡片與毛玻璃材質。
  - **開機自啟**：`SMAppService.mainApp`（ServiceManagement）。
- **建置與打包**：Swift Package Manager（`Package.swift`）+ 本機建置腳本（`scripts/build-app.sh`，自動優先使用本機 `Window Switch Local Dev` 憑證以保留開發期權限）與 GitHub 開源發佈腳本（`scripts/package-release.sh`，以 ad-hoc 簽章產出 Universal `arm64 + x86_64` 的 `.dmg`、`.zip` 與 `SHA256SUMS.txt`）。

---

## 3. 核心功能與互動規格

### 3.1 視窗列表與排序
- **排序規則**：MRU（Most Recently Used，最近使用順序），透過監聽焦點視窗與 App 切換事件即時維護全域與各 App 內的視窗訪問順序。
- **`Cmd + Tab` 模式**：
  - 每個視窗一張獨立卡片，按 MRU 平鋪呈現（類似 AltTab / Windows 體驗）。
  - 涵蓋範圍：**所有螢幕**、**所有桌面（Spaces）**、**最小化（Minimized）**與**隱藏（Hidden）**視窗。
  - 卡片標示狀態圖示（如最小化、隱藏、所屬 Space 編號），切換過去時自動還原最小化並跳轉至對應 Space。
- **``Cmd + ` `` 模式**：
  - 僅篩選當前前景 App 的所有視窗卡片（同樣按 MRU 排序，包含最小化與其他 Space 的該 App 視窗）。
  - **即使該 App 目前只有 1 個視窗，依然顯示面板提示**。

### 3.2 快捷鍵與面板操作
- **核心循環切換**：
  - 按住 `Cmd`，反覆按 `Tab`（或 `` ` ``）逐一移至下一個視窗。
  - 搭配 `Shift`（`Cmd + Shift + Tab` / ``Cmd + Shift + ` ``）反向切換至上一個視窗。
  - 放開 `Cmd` 鍵即確認切換，關閉面板並聚焦到選中視窗。
- **輔助互動**：
  - **方向鍵**：面板顯示期間可用上/下/左/右方向鍵在網格中移動選取。
  - **滑鼠點擊**：直接點擊任一張視窗卡片立即切換並關閉面板。
  - **`Esc` 鍵**：取消本次切換並關閉面板，維持原本焦點視窗。
- **快速秒切防閃爍（Show Delay）**：
  - 預設延遲約 `80~100ms` 才顯示面板：快速輕按 `Cmd + Tab` 並立即放開時直接切換到上一個視窗、不閃出面板；按住超過延遲時間才平滑顯示縮略圖面板。
  - 可在設定中將延遲調整為 `0ms`（立即顯示）或其他數值。

### 3.3 縮略圖擷取與快取策略
- **背景快取 + 呼出時即時刷新**：
  - 平時於背景（低優先序、節流更新）針對可見視窗維護記憶體內縮略圖快取（LRU / 依視窗列表自動清理已關閉視窗），確保按下快捷鍵時**幾乎 0 延遲**顯示。
  - 當視窗被最小化或位於其他 Space 時，保留最後一次擷取的快取縮略圖。
  - 面板呼出時，非同步刷新當前可見視窗的最新縮略圖並平滑更新 UI；若某視窗尚無快取則顯示 App 高解析度圖示佔位。

---

## 4. UI / UX 與周邊功能

- **面板排版與視覺風格**：
  - **自動換行網格（Grid）** + macOS 原生毛玻璃背景（`NSVisualEffectView`）。
  - 每張卡片包含：
    1. 視窗縮略圖（等比例縮放、圓角裁切）
    2. App 圖示
    3. 視窗標題（過長單行省略）
    4. 狀態標記（最小化 / 隱藏 / Space 編號）
  - 選中卡片具備清晰的高亮外框與視覺焦點。
- **多螢幕顯示位置**：
  - 面板顯示在**目前焦點視窗所在的螢幕**中央。
- **Menu Bar 常駐**：
  - 以 `LSUIElement = true` 執行（不顯示在 Dock），於系統 Menu Bar 提供狀態圖示與選單（開啟設定、權限狀態、重新整理快取、退出）。
- **權限引導頁**：
  - 啟動時檢查 **Accessibility（輔助使用）** 與 **Screen Recording（螢幕錄製）** 權限；若缺少權限，顯示清楚的引導視窗與一鍵開啟系統設定按鈕，並自動偵測授權狀態變化。
- **設定視窗（Settings）**：
  - **一般**：開機自啟（Launch at Login）、面板顯示延遲（預設 `90ms`，可調 `0ms` ~ `300ms`）。
  - **外觀**：卡片尺寸（小 / 中 / 大）與每排最大欄數。
  - **排除清單（黑名單）**：指定不納入視窗切換清單的 App（依 Bundle ID）。

---

## 5. 預定模組架構

```text
WindowSwitch/
├── Package.swift
├── scripts/
│   ├── build-app.sh                 # 建置並打包本機開發用 Window Switch.app
│   └── package-release.sh           # 打包對外發佈用 .dmg / .zip 與 SHA256SUMS.txt
├── Sources/WindowSwitch/
│   ├── App/
│   │   ├── WindowSwitchApp.swift    # 入口、AppDelegate、Menu Bar 管理
│   │   └── AppSettings.swift        # UserDefaults 設定與排除清單
│   ├── System/
│   │   ├── PermissionsManager.swift # Accessibility / Screen Recording 檢查與引導
│   │   ├── PrivateAPIs.swift        # dlsym 動態載入 SkyLight/CGS/_AXUIElementGetWindow + fallback
│   │   ├── HotkeyManager.swift      # CGEventTap 攔截 Cmd+Tab / Cmd+` / 方向鍵 / Esc / Cmd 放開
│   │   ├── WindowTracker.swift      # 全域與跨 Space 視窗列舉、MRU 順序追蹤
│   │   ├── WindowActivator.swift    # 跨 Space 跳轉、還原最小化、聚焦視窗
│   │   └── ThumbnailCache.swift     # ScreenCaptureKit 背景快取 + 呼出即時刷新
│   ├── UI/
│   │   ├── SwitcherPanelController.swift # NSPanel 管理、焦點螢幕定位、防閃爍延遲控制
│   │   ├── SwitcherView.swift            # SwiftUI 網格縮略圖介面與卡片樣式
│   │   ├── OnboardingView.swift          # 權限引導視窗
│   │   └── SettingsView.swift            # 設定視窗（開機自啟、外觀、延遲、黑名單）
│   └── Models/
│       └── WindowItem.swift         # 視窗資料模型（id、pid、title、space、minimized、thumbnail）
└── Resources/
    └── Info.plist                   # LSUIElement、權限說明、Bundle 資訊
```

---

## 6. 品質與效能原則

- **低延遲優先**：按下快捷鍵到面板可回應控制在毫秒級；絕不在主執行緒同步等待 `ScreenCaptureKit` 截圖或跨進程 `AXUIElement` 阻塞。
- 視窗追蹤在獨立 actor 上建立快照，於視窗活動後更新，並每三秒補查。快捷鍵以最近快照、目前 App 與排除清單決定選取；目前視窗不在清單時，正向從第一張開始。聚焦由獨立 actor 執行。
- SkyLight 獨有的視窗 ID 會再向 CoreGraphics 查詢描述；精準聚焦優先使用視窗 ID。公開 API 備援僅在兩側標題皆唯一且可確認 CG 視窗 ID 時使用。
- **穩定性優先**：所有非公開 API 皆以動態載入與安全解包實作；當 App 無回應或 `AXUIElement` 超時時使用短逾時保護，避免卡住快捷鍵事件流（`CGEventTap` 若超時會被系統停用，需監聽 `tapDisabledByTimeout` 並自動重啟）。
- **資源控制**：縮略圖限制適當解析度（如寬度 ~480–640px 對應 Retina 顯示），自動回收已關閉視窗的快取，維持低記憶體佔用。
