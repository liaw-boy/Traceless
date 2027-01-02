---
name: verify
description: 提交前、發版前或回報完成前，確認 Traceless 的改動真的能用：跑刪除安全規則與搬移腳本的測試，試著弄壞它，並說清楚哪些畫面沒驗證。只改文件時跳過。
---

# 驗證 Traceless

指令都在專案根目錄執行。任何一步失敗：找出原因、修好、從步驟 1 重來。不放寬測試，不重跑到過為止。

## 不能做

- 不啟動 App（`swift run`、`.app`、`.build/debug/Traceless`）：它一開就掃描這台電腦的所有 App，設定寫進真實的偏好設定，按一下就會移除真的檔案。目前沒有只用虛構資料的模式。
- 不跑沒有 `--skip` 的 `swift test`。步驟 1 略過的四項會掃描真實的「應用程式」與「資源庫」，或在真實的 launchd 載入工作；這四項留給使用者決定要不要跑。
- 不為了測試去刪、搬或卸載任何真實的 App、檔案、背景服務，也不清垃圾桶。

## 每次提交前

### 1. 建置與測試（平常約半分鐘；全新資料夾第一次約 2 分鐘）

```sh
[ "$(grep -rhoE 'func (testAppScanner|testResidualScannerForSystemAppProtection|testLeftoverScannerDoesNotFlagInstalledApps|testPlistWithSomeoneElsesLabelDoesNotSelectTheRunningJob)\(' Tests | sort -u | wc -l)" -eq 4 ] && /usr/sbin/taskpolicy -c background nice -n 15 timeout 900 swift test --disable-keychain --disable-netrc --skip testAppScanner --skip testResidualScannerForSystemAppProtection --skip testLeftoverScannerDoesNotFlagInstalledApps --skip testPlistWithSomeoneElsesLabelDoesNotSelectTheRunningJob
```

要看到 `Executed N tests, with 0 failures`，N 是全部測試數減 4，目前是 40。整套只要幾秒，不用再挑。什麼都沒印就停下，代表略過的四項有改名：先更新上面的名稱，不可拿掉 `--skip`。

這些測試就是「弄壞它」，都只用暫存資料夾：檔名含 `$(...)`、引號與反斜線；垃圾桶已有同名檔，或只剩斷掉的連結；`..`、大小寫別名與指向別處的連結；搬到一半只有部分成功時，不可停掉沒搬走的服務。

### 2. 補上這次改動的破壞測試

改到下面任何一處，先確認測試裡有這次的情況；沒有就補一個。把改動暫時弄反，看到它失敗，再還原並重跑步驟 1，要通過。弄反前先把那個檔 `cp` 到暫存資料夾，還原時複製回來並用 `cmp` 確認相同；不用 `git checkout`、`restore`、`stash` 還原，會丟掉還沒提交的修改。

| 改到 | 一定要有的情況 |
|---|---|
| `PathUtils`（能不能刪） | 個人資料夾、受保護的根目錄本身、繞路寫法都要被拒絕；該刪的殘留仍可刪 |
| `Uninstaller`（搬移、管理員腳本、launchd） | 惡意檔名、同名、部分失敗。只測產生的腳本與輔助函式 |
| `ResidualScanner`、`LeftoverScanner`、`DriverInventory` | 名字相近的別家 App 不可被預先勾選 |

弄反後測試照樣通過，就是這次的改動沒被測到，要補測試。`PathUtils` 有好幾層，拿掉前面一層時，最後「只准核可位置」那層仍會擋住，這種要直接測那一層獨有的路徑。

測試不可呼叫 `uninstall()`、`terminateAppIfRunning`、`loadedJob`、`runLaunchctl`：它們會用真的垃圾桶、launchd 與管理員視窗。

測試只用虛構名稱與暫存資料夾。搬移腳本要先去掉管理員權限、把 `launchctl` 換成 `echo` 才能執行，照 `testPrivilegedScriptBootsOutOnlyWhatWasReallyMoved` 的寫法。

## 發版前

先完成上面的步驟。打包一定在暫存的 clone 裡做：`bundle.sh` 會先刪掉同資料夾的 `Traceless.app`，使用者可能正在用。clone 只含已提交的內容。約 3 分鐘。

```sh
T=$(mktemp -d) && git clone -q . "$T/repo" && (cd "$T/repo" && timeout 900 swift package --disable-keychain --disable-netrc resolve && /usr/sbin/taskpolicy -c background nice -n 15 timeout 900 env -u SIGN_IDENTITY -u TRACELESS_LOCAL_TEST ./bundle.sh) && codesign --verify --deep --strict "$T/repo/Traceless.app" && test "$(plutil -extract CFBundleShortVersionString raw "$T/repo/Traceless.app/Contents/Info.plist")" = "$(tr -d '[:space:]' < VERSION)" && echo "BUNDLE OK $T"
```

最後要有 `BUNDLE OK`。不要打開打包出來的 App。正式簽章、公證與發佈走 `scripts/release.sh`，它會用到鑰匙圈，不屬於驗證。

## 回報

- 寫明跑了哪些指令、`Executed` 的測試數、略過的四項、弄反了哪裡與怎麼失敗。
- 沒有自動檢查的部分一律明講「畫面未驗證」：清單、詳細頁、拖放、孤兒檔案、驅動程式頁、管理員密碼視窗、真的搬到垃圾桶、自動更新。改到這些就請使用者在正式版用一個不重要的 App 確認。
