#!/bin/bash
# 錄 demo 影片用：一次做一個遷移，畫面清楚、可以自己控制節奏
# 用法: sudo ./demo.sh <stop|pre1|post> [guard] [fast]
#   guard=1（預設）：B 還原完成前先擋封包（方向三的修正）；guard=0 = 不擋
#   fast=1 （預設）：方向一的優化（預建網路 + 常駐 SSH）；fast=0 = 論文做法
# 例：sudo ./demo.sh pre1          → pre-copy，所有修正都開
#     sudo ./demo.sh pre1 1 0      → pre-copy，論文做法（比較停機時間）
#     sudo ./demo.sh post 0        → post-copy，不擋封包（示範連線被 RST 打斷）
MODE=${1:-pre1}; GUARD=${2:-1}; FAST=${3:-1}
AIP=192.168.104.128; BIP=192.168.104.129; B=guest2@$BIP; PORT=27000
KEY=/home/vito-huang/.ssh/id_ed25519
D=/home/vito-huang/mig; BUN=/containers/tcp; BH=/home/guest2
SSHF="-i $KEY -o StrictHostKeyChecking=accept-new -o ControlMaster=no -o ControlPath=none"
SSHC="-i $KEY -o StrictHostKeyChecking=accept-new -o ControlMaster=auto -o ControlPath=/tmp/cm-%r@%h:%p -o ControlPersist=7200"
G='\e[1;32m'; Y='\e[1;33m'; C='\e[1;36m'; R='\e[1;31m'; N='\e[0m'
now()  { date +%s.%N; }
sub()  { awk "BEGIN{printf \"%.3f\", $1-$2}"; }
bssh() { ssh $SSHC $B "$@"; }
say()  { echo -e "$1"; }

case $MODE in stop) MN="Stop-and-copy";; pre1) MN="Pre-copy（先複製 1 輪）";; post) MN="Post-copy";; *) echo "模式要是 stop / pre1 / post"; exit 1;; esac
[ $FAST = 1 ] && VN="優化版（預建網路 + 常駐 SSH）" || VN="論文做法（停機後才建網路、每次重新連 SSH）"
[ $GUARD = 1 ] && GN="有擋" || GN="沒擋"

say "${C}==================================================${N}"
say "${C} 容器即時遷移 A → B${N}"
say "${C}   遷移方式：$MN${N}"
say "${C}   做法    ：$VN${N}"
say "${C}   還原前擋封包：$GN${N}"
say "${C}==================================================${N}"

# ---- 準備 ----
say "[準備] 清理兩台、在 A 啟動容器 ..."
ssh $SSHC $B true
rsync -a -e "ssh $SSHC" $D/bside.sh $D/net.sh $B:/tmp/ && bssh "cp /tmp/bside.sh /tmp/net.sh $BH/; chmod +x $BH/bside.sh $BH/net.sh"
runc delete -f tcp 2>/dev/null; pkill -x criu 2>/dev/null
if [ $FAST = 1 ]; then BNET="sudo $BH/net.sh create >/dev/null"; else BNET="sudo $BH/net.sh delete"; fi
bssh "sudo runc delete -f tcp 2>/dev/null; sudo pkill -x criu; sudo rm -rf /tmp/timg; mkdir -p /tmp/timg; $BNET; sudo podman run --rm docker.io/library/busybox true"
$D/net.sh create >/dev/null; $D/net.sh up
rm -rf /tmp/timg /tmp/work /tmp/lazy_st; mkdir -p /tmp/timg /tmp/work
cd $BUN; runc run -d tcp &>/dev/null </dev/null

say "等 Windows 客戶端連上 ..."
for i in $(seq 1 150); do
  n=$(ip netns exec mwnet ss -Htn state established '( sport = :5000 )' | wc -l)
  [ "$n" -ge 1 ] && break; sleep 0.4
done
[ "$n" -ge 1 ] || { say "${R}客戶端沒有連上，請確認 Windows 的 tcpclient 有開${N}"; exit 1; }
sleep 3
say ""
say "${G}✔ 容器正在 A 上執行，Windows 客戶端已連線${N}"
say "   A 上的容器：$(runc list | awk '$1=="tcp"{print $1, $3}')"
say "   B 上的容器：$(bssh "sudo runc list" | awk '$1=="tcp"{print $1, $3}' | grep . || echo '（沒有）')"
say ""
read -p "按 Enter 開始遷移 ... " </dev/tty

# ---- 遷移 ----
T0=$(now)
if [ $MODE = pre1 ]; then
  say "[1/4] 預先複製記憶體（容器繼續跑）..."
  runc checkpoint --pre-dump --image-path /tmp/timg/1 tcp
  rsync -a -e "ssh $SSHC" /tmp/timg/1 $B:/tmp/timg/
  say "      已複製 $(du -sh /tmp/timg/1 | cut -f1)"
fi
say "${Y}[2/4] ===== 停機開始：凍結容器並存檔 =====${N}"
T1=$(now)
if [ $MODE = post ]; then
  runc checkpoint --lazy-pages --tcp-established --page-server 0.0.0.0:$PORT --status-fd 3 \
       --work-path /tmp/work --image-path /tmp/timg/final tcp 3>/tmp/lazy_st &
  CPID=$!; until [ -s /tmp/lazy_st ]; do sleep 0.01; done
else
  par=""; [ $MODE = pre1 ] && par="--parent-path ../1"
  runc checkpoint --tcp-established --image-path /tmp/timg/final $par tcp
fi
T2=$(now)
$D/net.sh down
say "[3/4] 傳送存檔到 B（$(du -sh /tmp/timg/final | cut -f1)）..."
if [ $FAST = 1 ]; then S=$SSHC; NA=up; else S=$SSHF; NA=create; fi
rsync -a -e "ssh $S" /tmp/timg/final $B:/tmp/timg/
T3=$(now)
say "[4/4] B 建網路並還原（連線狀態一起還原）..."
BM=pre; [ $MODE = post ] && BM=post
read NET RST RC IPOK <<< "$(ssh $S $B "sudo $BH/bside.sh $BM $NA $AIP $PORT $GUARD")"
T4=$(now)
say "${Y}        ===== 停機結束 =====${N}"
if [ $MODE = post ]; then
  say "      B 已經在跑了，剩下的記憶體在背景從 A 補過來 ..."
  n=0; while kill -0 $CPID 2>/dev/null && [ $n -lt 120 ]; do sleep 0.5; n=$((n+1)); done
  kill -0 $CPID 2>/dev/null && pkill -x criu
fi
OTHER=$(awk "BEGIN{printf \"%.3f\", ($T4-$T3)-$NET-$RST}")

say ""
say "${C}---------------- 結果 ----------------${N}"
say "  存檔        $(sub $T2 $T1) s"
say "  傳輸        $(sub $T3 $T2) s"
say "  建網路      $NET s"
say "  還原        $RST s"
say "  其他(SSH)   $OTHER s"
say "${G}  >> 停機時間  $(sub $T4 $T1) s${N}"
[ "$RC" = 0 ] || say "${R}  !! B 還原失敗（結束碼 $RC）${N}"
say ""
say "   A 上的容器：$(runc list | awk '$1=="tcp"{print $1, $3}' | grep . || echo '（沒有，已經搬走）')"
say "   B 上的容器：$(bssh "sudo runc list" | awk '$1=="tcp"{print $1, $3}' | grep . || echo '（沒有）')"
say ""
say "${C}請看 Windows 客戶端：數字有沒有接著跑、有沒有紅字斷線${N}"
