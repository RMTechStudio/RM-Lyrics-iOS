# RM歌詞

類似「靈動歌詞」的原生 iOS App，**只支援 Spotify**（不用 Apple Music），並整合 RM SoundStats 聽歌統計。
同一個 Spotify 登入，歌詞／統計／設定三個分頁，不用再開網站。

版本 v1.0.0 (1)，bundle id `com.cpmrm.RMLyrics`，widget `com.cpmrm.RMLyrics.Widgets`，iOS 17+。

## 功能

### 歌詞分頁（核心）
- Spotify 登入（Authorization Code + PKCE，token 存 Keychain 含 refresh）
- 播放追蹤：poll `currently-playing`（前台約 1 秒、背景約 3 秒，可在設定改省電模式），
  本地時鐘插值推估位置，偵測暫停／seek／換歌，429 遵守 Retry-After，401 自動 refresh
- 同步歌詞：LRCLIB（免 key），精確查詢 → 模糊搜尋（duration ±3 秒、優先同步歌詞）；
  記憶體＋磁碟快取，網路失敗退避重試不快取成「無歌詞」；
  無歌詞／純文字／純音樂分開顯示
- Live Activity：鎖屏卡片（上一句／當前句／下一句＋翻譯＋進度＋控制鈕）、
  動態島 compact（封面＋當前句）／minimal（封面）／expanded（前後句＋控制鈕）；
  iOS 26 自動鏡像到 CarPlay 與 Apple Watch Smart Stack。只在換句時 update
- 背景保活：無聲音訊（與 Spotify 混音、聽不到），鎖屏持續跳句；
  暫停 30 分鐘自動停止；設定可關閉並有白話說明
- App 內同步歌詞（當前句置中高亮、點句 seek、跟隨開關）、每首歌偏移微調 ±0.25 秒並記住
- 完整播放控制：播放／暫停／上下首、進度拖曳 seek、shuffle、repeat（off/context/track）、
  音量、裝置清單與切換、佇列查看、搜尋歌曲加入佇列、收藏愛心
- 歌詞翻譯：Apple 本機翻譯成繁體中文（iOS 18+；iOS 17 設定頁停用並說明）
- 歌詞卡片：1080×1350 分享圖（當前句為主、前後句可選、深色／淺色／封面取色），系統分享表單

### 統計分頁（RM SoundStats 整合）
- Top 歌曲／Top 藝人：4 週／6 個月／所有時間各 50 名；短期前 10 標示與長期名次差（↑/↓/NEW）與中期名次
- 最近播放 50 首（含時間），點歌直接播放（Premium 限制顯示 Spotify 錯誤原文）
- 收藏愛心切換（新 endpoint `/me/library`，uris 放 query）
- 一鍵把目前範圍 Top 50 存成私人歌單（`POST /me/playlists` + `POST /playlists/{id}/items`），
  成功顯示歌單名稱與連結，失敗顯示 Spotify 錯誤原文
- 本地歷史累積：抓最近播放時以 playedAt+trackId 去重存本機；
  累積首數／涵蓋天數／連續天數／近 14 天長條圖
- 聽歌時段熱力圖 7×24（累積滿 50 首用本地歷史，否則用最近播放並標示來源）
- 單曲循環王：歌曲／藝人重複次數前 5

### 設定分頁
外觀（跟隨系統／淺色／深色）、主題色、歌詞字體大小、翻譯開關、
即時活動自動啟動、背景保活、更新頻率、預設偏移、Client ID、
登出、清歌詞快取、清本地歷史、版本標記、App Group 狀態、即時活動權限狀態。

### 小工具
systemSmall／Medium／Large（Medium/Large 黑膠唱片樣式：封面圓形置右、
當前句大字＋下一句＋翻譯＋播放控制鈕）與鎖屏 accessoryRectangular。
Timeline 預排每句一個 entry（最多 200 句），換歌／暫停／seek 時主 App reload。

## Spotify 後台設定（必做，一次）

1. 到 https://developer.spotify.com/dashboard 開你 RM SoundStats 用的那個 app
2. Settings → Redirect URIs 加入 `http://127.0.0.1:3000/spotify/callback`，儲存
3. 把該 app 的 Client ID 填進 RM歌詞「設定」頁（Client ID 是公開識別碼，PKCE 不需要 secret）
4. 回歌詞頁登入 Spotify，一次授權全部 scopes：
   `user-read-currently-playing`、`user-read-playback-state`、`user-modify-playback-state`、
   `user-top-read`、`user-read-recently-played`、`user-library-read`、`user-library-modify`、
   `playlist-modify-private`、`playlist-modify-public`

> 注意：若你之前已用較少 scopes 授權過，登入時 Spotify 會再跳一次授權確認，同意即可。
> Spotify Development Mode 限 5 個使用者，自用沒問題；播放控制需要 Premium。

## 簽名注意

- 專案用 XcodeGen（`project.yml`），GitHub Actions（`.github/workflows/build-ipa.yml`）
  編譯未簽名 IPA，流程同雙北交通：上傳 GitHub → Actions 出 artifact → 自簽安裝
- 含 Widget extension，簽名時 extension 要一起簽（RM 簽名保留擴展即可）
- App Group `group.com.cpmrm.RMLyrics`：證書描述檔若沒給此權限，
  小工具顯示「開啟 RM歌詞 同步」佔位，設定頁會顯示「不可用」；
  主 App、動態島、鎖屏歌詞不受影響（優雅降級）
- Keychain shared access group 同理：沒給時動態島／小工具按鈕可能下不了指令，
  App 內控制不受影響

## 已知限制

- 即時活動只能在 App 前台啟動：先開一次 RM歌詞（自動啟動或按「啟動動態島」），
  之後鎖屏靠背景保活持續更新；保活關閉或暫停超過 30 分鐘後歌詞會停在最後一句
- 背景保活多耗一點電；鎖屏更新變慢時到 iPhone「設定 → RM歌詞 → 即時活動」
  開啟「更頻繁更新」
- 小工具每天背景 reload 額度約 40–70 次：頻繁切歌的長時間聆聽可能暫時停在舊歌，
  開一次 App 即恢復；動態島不受此限
- LRCLIB 是社群歌詞庫：部分歌曲（尤其冷門中文歌）可能無同步歌詞或時間偏差，
  可用每首歌偏移微調
- 翻譯在 App 前台進行並快取；新歌第一次聽時鎖屏翻譯可能晚幾秒出現
- Spotify 播放位置來自 Web API 輪詢，歌詞同步誤差約在 0.5 秒內

## 延後（v1.1 / v2，未做、無假入口）

- Wrapped 故事模式、匯入 Spotify 官方串流歷史 JSON、海報產生（v1.1）
- 懸浮窗（PiP 影片層渲染歌詞）、識歌模式（ShazamKit）（v2）
- Apple Music：明確不做
- 藝人 genres 曲風分析：Development Mode 已不提供，不做
