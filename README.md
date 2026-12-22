# Adaptive Pre-copy Live Migration for Containers with CRIU

清華大學「虛擬化」課程期末專題（黃丞唯、吳倢均）

用 **runc + CRIU** 重現論文 *Practicable Live Container Migrations in HPC Clouds*（2024），把正在執行的容器從一台機器即時搬到另一台，量測停機時間與 TCP 連線能不能存活，並在重現的基礎上做了兩個延伸：

- **延伸一：縮短停機時間**，把停機期間「跟記憶體無關的固定成本」拆開量測，逐一拿掉。
- **延伸三：TCP 連線可靠度**，找出遷移後連線被 RST 打斷的原因並修正。

參考資料：

1. Practicable Live Container Migrations in HPC Clouds (2024) — https://zenodo.org/records/11637685
2. PCLive (2025) — https://events.canonical.com/event/136/contributions/825/
3. CRIU Iterative migration — https://criu.org/Iterative_migration

---

## 實驗環境

| 項目 | 設定 |
|---|---|
| 主機 | Windows 筆電，VMware Workstation |
| 虛擬機 | 2 台 Ubuntu 24.04（kernel 7.0），各 2 vCPU / 8 GB |
| 機器 A（來源） | 192.168.104.128 |
| 機器 B（目的地） | 192.168.104.129 |
| 容器 IP | 192.168.104.200（ipvlan L2，放在獨立的 network namespace `mwnet`，遷移後由 B 接手） |
| 軟體 | runc、CRIU 4.3（PPA） |
| 客戶端 | Windows PowerShell（`tcpclient.ps1`），每 0.1 秒向容器要一次回覆，量測使用者實際感受到的中斷 |

A → B 用免密碼 SSH（ed25519 金鑰），B 設定免密碼 sudo。

---

## 資料夾結構

```
src/                    容器裡跑的工作負載
  tcpsrv.c              TCP 伺服器（port 5000），可同時持續寫入記憶體
  memwriter.c           純記憶體寫入的工作負載（重現實驗用）
scripts/
  reproduce/            論文重現
    mig.sh              遷移主程式：disk / diskless / postcopy，pre-copy 輪數可指定或 auto
    run_modes.sh        diskless × 3 種寫入速度 × 5 種輪數
    run_post.sh         post-copy
    run_ext.sh          固定輪數 vs auto（自動決定 pre-copy 輪數）
    run_final.sh        最終實驗：所有方法隨機交錯跑 108 次
  tcp/                  TCP 連線遷移
    setup_tcp.sh        建立 TCP 容器 bundle、同步到 B、建立 network namespace
    net.sh              network namespace / ipvlan 管理（create / ensure / up / down / delete）
    tcp_exp.sh, tcp_mig.sh  TCP 遷移實驗
    tcpclient.ps1       Windows 客戶端（自動重連，記錄每次回覆的間隔）
  ext1_downtime/        延伸一：停機時間消融實驗
    d1_exp.sh           v0–v3 × stop / pre-copy / post-copy × 10 次
    bdaemon.sh, brecv.sh  B 上的常駐接收端（v3 用）
  ext3_tcp/             延伸三：TCP 連線可靠度
    bside.sh            B 端：建網路、擋封包（guard）、還原、放行
    d3_diag*.sh         三輪診斷實驗（含 tcpdump 封包紀錄）
  demo/
    demo.sh             錄 demo 影片用，一次做一個遷移並印出停機時間分項
results/                實驗原始數據（CSV、診斷紀錄）
figures/                結果圖
```

---

## 如何執行

以下都在機器 A 的 `~/mig` 執行（腳本裡寫死了上面的 IP 和路徑，換環境要先改）。

```bash
# 論文重現：例如 diskless、pre-copy 2 輪、每秒寫入 16 MB
sudo ./mig.sh 2 16 diskless

# TCP 遷移：先建環境
sudo ./setup_tcp.sh
# Windows 端開客戶端
powershell -ExecutionPolicy Bypass -File .\tcpclient.ps1 -ShowAll

# Demo：pre-copy / 論文做法 / post-copy 不擋 / post-copy 有擋
sudo ./demo.sh pre1
sudo ./demo.sh pre1 1 0
sudo ./demo.sh post 0
sudo ./demo.sh post 1
```

注意事項：
- B 在第一次還原前要先跑一次 `sudo podman run --rm docker.io/library/busybox true`，否則 AppArmor profile 沒載入，還原會失敗。
- 用 `--tcp-established` 存檔後，CRIU 會在來源端的 network namespace 留下擋封包的 nft 規則，所以 A 每次都要重建 namespace（`net.sh create`）。

---

## 結果

### 論文重現（diskless，中位數）

| 方法 | 停機時間 |
|---|---|
| Stop-and-copy | 約 2.3–2.5 秒 |
| Pre-copy 1–2 輪 | 約 1.2 秒 |
| Post-copy | 約 1.2–1.3 秒，與寫入速度無關 |

- 趨勢與論文一致：pre-copy 比 stop-and-copy 停機短約一半。
- 寫入速度 64 MB/s 時 pre-copy 無法收斂，最後一輪仍有 67–109 MB。
- diskless（page-server 直接傳）來源端只寫 1 MB 到磁碟，存到磁碟的做法最多寫到 590 MB。
- 自動決定 pre-copy 輪數（auto）沒有比固定 2 輪好，所以放棄這個方向。

![停機時間](figures/fig1_downtime.png)

### 延伸一：縮短停機時間（消融實驗，中位數）

| 版本 | 做法 | Stop-and-copy | Pre-copy 1 輪 | Post-copy |
|---|---|---|---|---|
| v0 | 論文做法 | 2.83 s | 1.44 s | 1.30 s |
| v1 | + 預建網路 | 2.62 s | 1.25 s | 1.23 s |
| v2 | + 常駐 SSH | 2.17 s | 0.79 s | 0.77 s |
| v3 | + 常駐傳輸通道 | 1.96 s | 0.67 s | 0.60 s |

- 論文把建網路列為主要成本（235–270 ms），但在我們的環境預建網路只省約 0.05 秒。
- **最大的成本是每次重新建立 SSH 連線**，改成常駐連線省了約 0.4–0.5 秒。
- Pre-copy 和 post-copy 的停機時間都減少了約一半。

![延伸一](figures/fig5_ext1_ablation.png)

### 延伸三：TCP 連線可靠度

- **問題：** 遷移後連線有時被斷。用 tcpdump 分析發現，B 的網卡一啟用就開始收封包，但容器的連線還沒還原，核心找不到對應的 socket 就回了 RST，客戶端收到後關閉連線。
- **修正：** 啟用網卡前先用 iptables 擋掉 port 5000 的封包，還原完成後再放行。客戶端只會以為封包掉了，自己重傳。
- **結果：** post-copy 從 1/8 次存活提升到 6/6；全部方式合計從 11/18 提升到 17/17；第三輪診斷實驗 60/60 全部成功。

![TCP](figures/fig4_tcp.png)

### 限制

- 只有兩台在同一台筆電上的虛擬機，網路延遲遠低於真實叢集。
- 第二輪診斷時遇到 `Cannot assign requested address` 的還原失敗（24/60），第三輪沒有再發生，原因還沒確定。
- 錄 demo 時 post-copy 還原偶爾仍會失敗，重跑即可。

---

## AI 使用說明

本專題使用 Claude（Anthropic）協助：

1. **環境建置與除錯：** 把錯誤訊息貼給 AI 一起排查，例如 CRIU 還原的 AppArmor 錯誤、ipvlan 位址衝突、lazy-pages 太早還原造成的 `uffd: short read`、CRIU 在來源端留下的 nft 規則。
2. **撰寫腳本：** 遷移、批次實驗、tcpdump 診斷和 demo 腳本由 AI 產生初版，我們在虛擬機上執行、回報結果後再修改。
3. **資料分析：** 整理 CSV、計算中位數、畫圖、解析封包紀錄。

實驗方向與取捨由組員決定，所有數據都是在我們的虛擬機上實際跑出來的。AI 也曾經從單一樣本做出過度的結論，我們用更多次實驗修正，所以每個結論都有對應的數據。
