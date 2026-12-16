# AGENTS.md — Window Switch (macOS)

本文件記錄本專案的產品需求、技術棧、架構設計與開發規範。所有 Agent 在進行設計、實作與後續維護時都必須遵守本文件。

---

## 0. 開發與發佈規範

- **目前狀態**：目前已發佈至 **`v0.1.6`**（build `7`，GitHub：`https://github.com/TzeY11/window-switch`，MIT 授權），核心視窗切換、App 內更新檢查與本機 / Universal 打包流程皆已驗證完成。
- **本機開發建置與測試**：
  - 執行 `swift test` 跑單元測試。僅需編譯時使用 `swift build -c release`，不會安裝或重啟 App。
  - 本機試用新版時執行 `./scripts/build-app.sh release`。此腳本需要 `/Applications` 寫入權限，`debug` 和 `release` 都會更新同一份 `/Applications/Window Switch.app` 並自動啟動。專案內的 `build/Window Switch.app` 是指向該位置的符號連結。
  - 預設優先使用 `Window Switch Local Dev` 憑證。簽章驗證通過後，`scripts/install-app.swift` 檢查 Bundle ID（`com.windowswitch.app`），請求舊版正常退出，最多等待 5 秒。逾時即停止安裝。更新時以原子操作交換新舊版本，若啟動失敗則嘗試還原舊版。
  - 驗證安裝時，確認執行中的 App 位於 `/Applications/Window Switch.app`。若 Spotlight 找不到或開啟錯誤版本，使用 `mdfind 'kMDItemCFBundleIdentifier == "com.windowswitch.app"'` 檢查索引與舊開發副本。
- **對外開源發佈流程**：
  - 更新 `Resources/Info.plist` 的 `CFBundleShortVersionString` 與 `CFBundleVersion`。
  - 執行 `./scripts/package-release.sh`（預設 ad-hoc 簽章 `-`，產出 Universal `arm64 + x86_64` 的 `.dmg`、`.zip` 與 `SHA256SUMS.txt`）。
  - 提交推送至 `main` 後，使用 `gh release create vX.Y.Z build/Window-Switch-vX.Y.Z-universal.dmg build/Window-Switch-vX.Y.Z-universal.zip build/SHA256SUMS.txt --latest` 發佈。現階段維持 ad-hoc 簽章，尚未經 Apple 公證。首次開啟若遭 macOS 攔截，使用者可在確認下載來源後，前往「系統設定 → 隱私權與安全性」選擇「仍要打開」（Open Anyway）。
- **授權與原創規範**：本專案採 **MIT** 授權。可借鑑其他視窗切換工具的功能與互動概念，但所有程式碼與視覺素材皆須獨立從頭實作，**嚴禁複製或改寫 GPL 授權專案（例如 `alt-tab-macos`）的原始碼或資源**。
- 後續若有需求變更、架構調整或版本發佈，必須同步更新本文件。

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
  - 沿用 WindowTracker 快照，背景只擷取新出現、重新可見及剛失焦且仍可見的視窗，合併 450ms 內的活動；清單未變時不定時截圖。背景保留最近使用的 96 個未排除視窗，並行上限 2。鎖定、休眠或使用者工作階段停用時暫停。
  - 快速秒切不啟動面板截圖。面板顯示後才非同步更新（並行上限 4），優先補齊可見視窗缺圖，2 秒內重用快取；關閉面板取消剩餘工作。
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
- **Menu Bar 與 Dock 圖示**：
  - 在 Settings → General → Startup & App Icons 中，「Show Window Switch in Menu Bar」（`ws.showInMenuBar`，預設開啟）與「Show Window Switch in Dock」（`ws.showInDock`，預設關閉）各自即時生效並獨立儲存。兩者皆可關閉，背景快捷鍵仍可使用。
  - 保留 `LSUIElement = true` 以避免冷啟動閃爍。Menu Bar 開關控制 `NSStatusItem` 的建立與移除。Dock 開關控制 `NSApplication.ActivationPolicy`（`.regular` 或 `.accessory`）。切換前先記錄設定視窗是否可見，切換後保持視窗可見並恢復鍵盤焦點。
  - 關閉設定視窗後 App 繼續執行。從 Spotlight、Finder 或 Dock 再次開啟時，由 `applicationShouldHandleReopen` 還原並置前設定視窗。隱藏 Menu Bar 圖示時，手動冷啟動也會開啟設定，登入自啟時則不主動開啟設定。缺少權限時優先顯示權限引導。
  - 回歸驗證：`IconVisibilityTests` 涵蓋四種組合的持久化與開關獨立性。另需手動確認先開啟再關閉 Dock 圖示時設定視窗仍可操作，並在兩個圖示皆隱藏後關閉視窗，從 Spotlight 或 Finder 重開設定。
  - Menu Bar 使用與 App 圖示一致的原創分層視窗模板圖示（`MenuBarIcon.swift`，`isTemplate = true`，自動適配淺色／深色選單列；有可用更新時右上角顯示小紅點／指示點，缺權限時顯示警示符號）。
- **自適應淺色／深色 App 圖示**：
  - 系列產品共用原創小浣熊標記（`Resources/AppIcon.icon/Assets/raccoon.svg`），採用北美浣熊的自然臉部特徵，包含灰色額頭、白眉、橫跨鼻樑的黑色眼罩、白色口鼻部與黑鼻頭，保留帶高光的圓眼和環紋尾巴。小浣熊趴在前景視窗上緣，雙爪搭在標題列，藍色窗格保持留白，後窗省略控制點並避開前窗以保持透明模式清晰。選單列維持簡化雙窗輪廓。
  - 原創分層 Icon Composer 原始碼位於 `Resources/AppIcon.icon/`（`icon.json` + 向量 SVG 圖層），透過 `scripts/compile-icon.sh` 呼叫 `actool` 編譯出支援 macOS 26+ 原生淺色（Default）、深色（Dark）、透明／著色（Clear / Tinted）的 `Assets.car`，以及 macOS 14–15 回退用的 `AppIcon.icns`，並同步提供預編譯備份於 `Resources/CompiledIcon/` 以相容無 Xcode 環境。修改圖示後執行 `./scripts/compile-icon.sh` 更新備份，無 actool 且輸出為備份目錄時直接沿用現有檔案。
- **權限引導頁**：
  - 啟動時檢查 **Accessibility（輔助使用）** 與 **Screen Recording（螢幕錄製）** 權限；若缺少權限，顯示清楚的引導視窗與一鍵開啟系統設定按鈕，並自動偵測授權狀態變化。
- **設定視窗（Settings）**：
  - **一般**：開機自啟（Launch at Login）、Menu Bar 與 Dock 圖示顯示開關、面板顯示延遲（預設 `90ms`，可調 `0ms` ~ `300ms`）、自動檢查更新開關與立即檢查按鈕。
  - **外觀**：卡片尺寸（小 / 中 / 大）與每排最大欄數。
  - **排除清單（黑名單）**：指定不納入視窗切換清單的 App（依 Bundle ID）。
- **更新提示視窗（Update Available）**：
  - 發現新版本時顯示版本差異、發佈日期、原生區塊級 Markdown 渲染的 Release Notes（支援標題、清單、編號步驟、程式碼方塊與行內格式），以及下載 `.dmg` / 查看 GitHub / 略過此版本 / 稍後提醒操作。

---

## 5. 目前模組架構

```text
WindowSwitch/
├── Package.swift
├── scripts/
│   ├── build-app.sh                 # 建置、簽章並呼叫本機安裝腳本
│   ├── install-app.swift            # 檢查 Bundle ID、退出舊版、安裝與啟動
│   ├── compile-icon.sh              # 以 actool 編譯 AppIcon.icon（無 Xcode 時回退至預編譯產物）
│   └── package-release.sh           # 打包對外發佈用 .dmg / .zip 與 SHA256SUMS.txt
├── Sources/WindowSwitch/
│   ├── App/
│   │   ├── WindowSwitchApp.swift    # 入口、AppDelegate、Menu Bar 與 Dock 生命週期管理
│   │   └── AppSettings.swift        # UserDefaults 設定與排除清單
│   ├── System/
│   │   ├── PermissionsManager.swift # Accessibility / Screen Recording 檢查與引導
│   │   ├── PrivateAPIs.swift        # dlsym 動態載入 SkyLight/CGS/_AXUIElementGetWindow + fallback
│   │   ├── HotkeyManager.swift      # CGEventTap 攔截 Cmd+Tab / Cmd+` / 方向鍵 / Esc / Cmd 放開
│   │   ├── WindowTracker.swift      # 全域與跨 Space 視窗列舉、MRU 順序追蹤
│   │   ├── WindowActivator.swift    # 跨 Space 跳轉、還原最小化、聚焦視窗
│   │   ├── ThumbnailCache.swift     # ScreenCaptureKit 背景快取 + 呼出即時刷新
│   │   └── UpdateChecker.swift      # GitHub Releases API 版本比對、24 小時背景檢查與略過版本管理
│   ├── UI/
│   │   ├── MenuBarIcon.swift             # 原創分層視窗 Menu Bar 模板圖示（自動適配深淺選單列）
│   │   ├── SwitcherPanelController.swift # NSPanel 管理、焦點螢幕定位、防閃爍延遲控制
│   │   ├── SwitcherView.swift            # SwiftUI 網格縮略圖介面與卡片樣式
│   │   ├── OnboardingView.swift          # 權限引導視窗
│   │   ├── SettingsView.swift            # 設定視窗（開機自啟、Menu Bar 與 Dock 圖示、外觀、延遲、黑名單、更新檢查）
│   │   └── UpdateAvailableView.swift     # 新版本更新提示視窗（區塊級 Markdown Release Notes、下載、略過版本）
│   └── Models/
│       └── WindowItem.swift         # 視窗資料模型（id、pid、title、space、minimized、thumbnail）
├── Tests/WindowSwitchTests/
│   ├── IconVisibilityTests.swift    # 圖示偏好獨立性與持久化
│   └── ThumbnailPolicyTests.swift   # 縮略圖擷取策略
└── Resources/
    ├── AppIcon.icon/                # Icon Composer 分層圖示原始檔（淺色 / 深色 / 透明著色自適應）
    ├── CompiledIcon/                # 預編譯 Assets.car 與 AppIcon.icns（無 Xcode 環境回退用）
    └── Info.plist                   # LSUIElement、CFBundleIconName/File、權限說明、Bundle 資訊
```

---

## 6. 品質與效能原則

- **低延遲優先**：按下快捷鍵到面板可回應控制在毫秒級；絕不在主執行緒同步等待 `ScreenCaptureKit` 截圖或跨進程 `AXUIElement` 阻塞。
- 視窗追蹤在獨立 actor 上建立快照，於視窗活動後更新，並每三秒補查。快捷鍵以最近快照、目前 App 與排除清單決定選取；目前視窗不在清單時，正向從第一張開始。聚焦由獨立 actor 執行。
- SkyLight 獨有的視窗 ID 會再向 CoreGraphics 查詢描述；精準聚焦優先使用視窗 ID。公開 API 備援僅在兩側標題皆唯一且可確認 CG 視窗 ID 時使用。
- **穩定性優先**：所有非公開 API 皆以動態載入與安全解包實作；當 App 無回應或 `AXUIElement` 超時時使用短逾時保護，避免卡住快捷鍵事件流（`CGEventTap` 若超時會被系統停用，需監聽 `tapDisabledByTimeout` 並自動重啟）。
- **資源控制**：縮略圖限制適當解析度（如寬度 ~480–640px 對應 Retina 顯示），自動回收已關閉視窗的快取，維持低記憶體佔用。

### 已驗證的 macOS 實務防坑規則（勿回退）
- **無效 PID 與啟動安全（`v0.1.1`）**：`NSWorkspace.shared.runningApplications` 可能同時包含多個 `processIdentifier <= 0`（如 `-1`）的未啟動／休眠 App 紀錄。建立 PID 索引必須過濾 `pid > 0` 並使用 `Dictionary(..., uniquingKeysWith:)`；螢幕定位不可對 `NSScreen.screens` 使用強制下標 `[0]`；App 入口須以 `withExtendedLifetime(delegate)` 保護 `AppDelegate` 在 Release 最佳化下的生命週期。
- **過濾隱藏／已關閉的內部輔助彈窗（`v0.1.2`）**：排除當前活躍 Space 上非最小化、非隱藏 App 卻 `isOnScreen == false` 的重用彈窗（如 Chrome 網址列下拉選單、WeChat 隱藏彈窗），以及非最小化／非隱藏且不在 SkyLight `opt=0x2` 有效視窗清單內的視窗、`AXPopover` / `AXMenu` 與 `alpha <= 0.01` 視窗；不要在 `kAXWindowCreatedNotification` 無條件寫入 `cachedAXWindows`。
- **附屬 Modal Sheet 與可靠切窗置前（`v0.1.3`）**：
  - `AXSheet`（如 Surge 的 Edit Proxy 視窗）不會出現在 `kAXWindowsAttribute`，但會在 `CGWindowList` 顯示為獨立 `layer=0` 視窗。`WindowTracker` Step 2 補漏必須按需檢查已列舉父視窗的 `kAXChildrenAttribute`，排除附屬的 `AXSheet` / `AXPopover` / `AXDrawer` / `AXMenu` / `AXHelpTag`，並將 `AXSheet` 焦點通知沿 `kAXParentAttribute` 回溯到父視窗以維持正確 MRU 與 `focusedID`。
  - 在 macOS 14+／27 上，僅呼叫 SkyLight `_SLPSSetFrontProcessWithOptions` + `SLPSPostEventRecordTo`（若未搭配成功的 `AXRaise`）以及由背景 accessory App 呼叫 `NSRunningApplication.activate()`，可能不會將目標視窗排到當前前景 App 之上。`WindowActivator` 必須偵測附屬 `AXSheet`（以 Sheet 的 `windowID` 執行 SkyLight 聚焦，並同步對父視窗與 Sheet 執行 `AXRaise`），且在 `axWindow == nil`、`AXRaise` 失敗、或 35ms 後驗證最頂層 `layer=0` 視窗仍非目標視窗時，自動升級以 `kAXFrontmostAttribute = true` 強制置前並重申 `AXRaise`（同時在正常路徑保持多視窗 App 只抬升單一視窗）。

---

## 7. 待辦事項（Roadmap / TODO）

- [x] **App 內新版本更新提示（Phase 1：GitHub Releases API 輕量檢查）**
  - 已透過 `URLSession` 查詢 `https://api.github.com/repos/TzeY11/window-switch/releases/latest`，與 `Info.plist` 的 `CFBundleShortVersionString` 進行語意化版本比對（`UpdateChecker.swift`）。
  - 支援啟動後背景檢查（每 24 小時節流，可於設定頁開關）與 Menu Bar / 設定頁手動點選「Check for Updates…」。
  - 發現新版本時彈出更新視窗（含原生區塊級 Markdown Release Notes 渲染、優先下載 Universal `.dmg` / 查看 GitHub Release / 略過此版本 / 稍後提醒），並在 Menu Bar 標示有更新可用（`UpdateAvailableView.swift`）。
- [ ] **Developer ID 正式簽章與 Apple 公證（延至開發下一款 App 時再導入）**
  - 屆時再加入 Apple Developer Program，建立可供多款 App 共用的發佈流程，並整合至 Window Switch 的 `scripts/package-release.sh`。
  - 使用 Developer ID Application 憑證簽章，啟用 Hardened Runtime 與安全時間戳記，透過 `notarytool` 提交公證，再用 `stapler` 附加並驗證公證票據。
  - 驗收時從 GitHub 下載 DMG 與 ZIP，確認兩種安裝方式在 macOS 預設安全設定下皆可正常開啟，無需「仍要打開」或終端機指令。保留輔助使用與螢幕錄製的授權引導。
- [ ] **App 內自動原地更新（Phase 2：Sparkle 2，未來進階選項）**
  - 待有需要或具備 Developer ID 簽章公證後，可升級整合 **Sparkle 2**（`appcast.xml` + EdDSA 簽章）實現自動下載與原地更新重啟。
- [ ] **Window Switch 自身視窗的 ``Cmd + ` `` 行為調整**
  - 目前焦點位於 `Window Switch Settings` 時因排除自身 `ownPID` 會直接結束觸發；待確認要將自身正常視窗（Settings / Onboarding / Update，排除切換面板本身）納入清單，或在自身前景時放行／回退至上一個前景 App。
- [ ] **多組自定義快捷鍵（Custom Shortcuts）**
  - 允許使用者在設定頁自訂並新增多組觸發快捷鍵（不再限於預設的 `Cmd + Tab` 與 ``Cmd + ` ``）。
  - 每組快捷鍵可獨立配置篩選範圍（全部視窗 / 當前 App / 僅當前螢幕 / 僅當前 Space）與放開按鍵後的行為（直接聚焦切換 / 保持面板開啟 / 進入搜尋模式）。
- [ ] **面板內即時搜尋視窗（In-Switcher Search）**
  - 面板開啟時支援直接輸入關鍵字，依視窗標題與 App 名稱即時模糊過濾視窗卡片。
  - 支援「放開觸發快捷鍵後自動進入搜尋輸入」的可選模式，方便在開啟大量視窗時用鍵盤秒找目標視窗。
- [ ] **智慧動態縮放尺寸（Auto Size）**
  - 在原有固定卡片尺寸（小 / 中 / 大）之外新增 **Auto** 模式：視窗數量少時自動放大縮略圖以利預覽，視窗數量多時自動縮小卡片與調整欄數，盡量一頁完整呈現。
- [ ] **多種面板顯示樣式（Display Styles）**
  - 除預設的 **縮略圖網格（Thumbnails）** 外，額外支援 **App 圖示模式（App Icons）** 與 **精簡標題列表（Titles）** 樣式，並可依不同快捷鍵個別覆寫樣式。
- [ ] **面板內視窗快速管理動作（Quick Window Actions）**
  - 選中視窗卡片時，可透過快捷鍵（如 `W` 關閉視窗、`M` 最小化、`H` 隱藏、`Q` 退出該 App）或卡片操作鈕直接管理視窗（可在設定頁開關）。
- [x] **Dock 欄顯示與專屬自適應 App 圖示（`AppIcon.icon` / `Assets.car` / `AppIcon.icns`）**
  - 已建立原創分層 `Resources/AppIcon.icon` 並以 `actool` 編譯產出支援 macOS 26+ 原生淺色／深色／透明著色自動切換的 `Assets.car` 及 macOS 14–15 回退用的 `AppIcon.icns`，配置 `CFBundleIconName` / `CFBundleIconFile` 並透過 `scripts/compile-icon.sh` 整合至 `scripts/build-app.sh` 與 `scripts/package-release.sh`。
  - 已加入配套原創 Menu Bar 模板圖示（`MenuBarIcon.swift`）、Menu Bar 與 Dock 獨立顯示開關（`showInMenuBar`、`showInDock`）、`applicationShouldHandleReopen` 點擊開啟設定視窗與標準主選單列支援。

