<p align="center">
  <img src="docs/images/icon.png" alt="Traceless 圖示" width="112">
</p>

<h1 align="center">Traceless（無痕）</h1>

<p align="center">
  移除 macOS 應用程式時，連同它留在系統裡的設定、快取、驅動與背景服務一起找出來。<br>
  所有東西都只移到垃圾桶，清空前都拿得回來。
</p>

<p align="center">
  <a href="https://github.com/liaw-boy/Traceless/releases/latest/download/Traceless.dmg"><b>下載 Traceless.dmg</b></a> ·
  <a href="#安裝">安裝步驟</a> ·
  <a href="#功能">功能</a> ·
  <a href="#更新與回到舊版">更新與回到舊版</a> ·
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="docs/images/apps.png" alt="Traceless 的「應用程式」頁：左邊是 App 清單，右邊列出選取的 App 占用的空間與相關檔案，下方是「移至垃圾桶」按鈕" width="810">
</p>

<p align="center"><sub>畫面中的 App 與資料都是虛構的範例。</sub></p>

## 需求

- macOS 14 以上，Apple 晶片（M 系列）的 Mac。下載檔不含 Intel 版本。
- 介面是繁體中文。

## 安裝

1. 到 [Releases](https://github.com/liaw-boy/Traceless/releases/latest) 下載 `Traceless.dmg`，打開後把 Traceless 拖進「應用程式」。
2. 第一次開啟會被 macOS 擋下，因為這個 App 沒有經過 Apple 公證：
   - **macOS 15 以上**：先按「完成」，再到「系統設定 › 隱私權與安全性」最下方按「仍要打開」。
   - **macOS 14**：在 App 上按右鍵 ›「打開」，再按一次「打開」。

   也可以在終端機移除下載隔離標記。這會**跳過 macOS（Gatekeeper）第一次開啟的檢查**，只對這一個 App 生效；請只用在本專案 Releases 下載的 Traceless：
   ```bash
   xattr -dr com.apple.quarantine /Applications/Traceless.app
   ```
3. 授權「完全取用磁碟」：「系統設定 › 隱私權與安全性 › 完全取用磁碟」按 + 加入 Traceless 並打開。沒有這個權限也能用，只是沙盒容器（`~/Library/Containers`）無法移除。

## 快速開始

1. 在「應用程式」選一個 App，右邊會列出它的相關檔案與大小。
2. 看過勾選的項目，不想移除的取消勾選。
3. 按「移至垃圾桶」（⌘⌫）。後悔的話，清空垃圾桶前都能把檔案拿回來。

## 功能

- **應用程式**：列出這台 Mac 上的 App，可依「第三方／長期未開／系統」篩選（長期未開是超過 90 天），依容量、上次開啟時間、安裝修改時間、名稱排序。
- **相關檔案**：依 bundle ID 與名稱比對 `~/Library` 與 `/Library` 下的偏好設定、Application Support、Caches、Containers、Group Containers、Application Scripts、Saved State、WebKit / Cookies、Logs、LaunchAgents / LaunchDaemons、PrivilegedHelperTools、虛擬音訊裝置驅動（HAL）。launchd 項目依擁有權判定（Label、AssociatedBundleIdentifiers、Program 路徑）；使用者資料夾中只有名稱相同的背景服務會列出，但不預先勾選。
- **重置**：保留 App 本體，只清除你勾選的個人資料（家目錄內的設定、快取等），適合 App 出問題時重新開始。
- **拖曳移除**：把 `.app` 拖進「拖曳移除」頁，或按「選擇 App…」分析。不在「應用程式」資料夾裡的 App 只能清除資料，本體要自己刪除。
- **殘留檔案**：找出已刪除 App 留下的資料夾。預設全部不勾選，需自行確認。
- **驅動與背景**：列出所有第三方驅動、虛擬音訊／鏡頭、網路延伸、開機背景服務與輔助程式，用白話說明用途，標出哪些屬於已移除的 App（先比對程式碼簽章的 Team ID，沒有相符的再比對識別碼的廠商前綴，例如 `com.example`）。能刪的移到垃圾桶，macOS 只允許在系統設定關閉的則寫明位置並提供直達按鈕。
- **外觀**：跟隨系統、淺色或深色（設定 ⌘,）。

<img src="docs/images/drivers.png" alt="Traceless 的「驅動與背景」頁：依廠商分組列出虛擬音訊裝置、背景服務與網路延伸，並標示 App 已移除或使用中" width="810">

## 安全設計

- **只移到垃圾桶，不永久刪除。** 每個路徑都要先通過 `PathUtils.isSafeToDelete`：拒絕 `..`、控制字元、大小寫別名與指向受保護位置的 symlink 上層；個人資料夾、憑證、`Application Support` 中的 Apple 資料庫一律不碰；只允許已知的殘留位置與 Applications 資料夾內的 `.app`。
- 系統 App 不能移除；Apple App 的資料（如備忘錄、郵件）不會預先勾選。
- 移除 App 前會先請它正常結束（「先結束執行中的 App」，預設勾選），不會強制關閉；如果它還開著（例如有未儲存的文件），就停止移除並提示。已移除的 App 留下的背景程式例外：你按下結束後，約 2 秒沒有回應會強制結束。
- 系統資料夾內的檔案需要管理者權限時，整批只詢問一次密碼，由 macOS 原生對話框處理，Traceless 拿不到密碼。路徑以 AppleScript `quoted form of` 傳遞，不會被 shell 解譯。

## 更新與回到舊版

新版本可以在 App 內更新：會定期自動檢查，也可以按「Traceless › 檢查更新…」。每一版改了什麼寫在 [`CHANGELOG.md`](CHANGELOG.md)。

> **更新後需要再授權一次「完全取用磁碟」。** ad-hoc 簽章每次重新建置都會改變，macOS 會把新版當成不同的 App。

想回到舊版：

1. 結束 Traceless，到 [Releases](https://github.com/liaw-boy/Traceless/releases) 選舊版本，下載那一版的 `Traceless.dmg`。
2. 拖進「應用程式」，選「取代」。
3. 照[安裝](#安裝)的步驟 2、3 再允許開啟並授權一次。

舊版仍會檢查更新並提醒你有新版；想留在舊版，在更新視窗選擇跳過該版本。

## 隱私與網路

唯一的連網是向 GitHub 檢查與下載更新，不會傳送你的資料，也沒有任何分析或回報。更新清單與更新檔都要通過 EdDSA 簽章驗證才會安裝。

## 已知限制

- 沒有經過 Apple 公證，所以第一次開啟要手動允許，每次更新後也要重新授權「完全取用磁碟」。
- 有些驅動與網路延伸 macOS 只允許在系統設定關閉，Traceless 只能帶你到那個位置。
- 殘留檔案靠 bundle ID 與名稱比對，可能漏掉命名完全不同的檔案；移除前請看過清單。

## 從原始碼建置

```bash
swift build          # 開發版
swift run Traceless  # 直接執行
swift test           # 單元測試
./bundle.sh          # 產生 Traceless.app 與 Traceless.dmg（ad-hoc 簽章）
```

想讓自行建置的版本在更新後保留「完全取用磁碟」授權，可用固定的簽章身分（Apple Developer ID，或鑰匙圈中自建的程式碼簽署憑證）執行 `SIGN_IDENTITY="憑證名稱" ./bundle.sh`。

版本號在 `VERSION`，build 號由版本號推算（1.1.0 → 10100）。

## 授權

[MIT](LICENSE)
