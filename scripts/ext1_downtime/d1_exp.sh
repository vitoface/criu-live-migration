#!/bin/bash
# 方向一：消滅停機關鍵路徑上的固定成本（消融實驗，可以放著跑一整晚）
#
# 4 個版本（逐步加上優化）：
#   v0 論文做法    ：凍結之後 B 才建網路空間；每次傳輸、下指令都重新建立 SSH 連線
#   v1 +預建網路   ：B 的網路空間事先建好（網卡先關），停機時只要打開網卡
#   v2 +常駐 SSH   ：再加上 SSH 連線複用（ControlMaster），停機時不用重新連線
#   v3 +常駐通道   ：再把「傳存檔 + 建網路 + 還原」合成一次，透過 B 上常駐的接收端完成
# × 3 種遷移方式（stop-and-copy、pre-copy 1 輪、post-copy），改寫速度固定 16 MB/s
# × 重複 N 次，每次重複都把 12 種條件的順序打亂
#
# 停機時間拆成 5 段：存檔 / 傳輸 / 建網路 / 還原 / 其他（SSH 連線等固定開銷）
# 用法: sudo ./d1_exp.sh [重複次數，預設 10]
REPS=${1:-10}
MEM=256
DIRTY=16
AIP=192.168.104.128
BIP=192.168.104.129
B=guest2@$BIP
PORT=27000
KEY=/home/vito-huang/.ssh/id_ed25519
D=/home/vito-huang/mig
BUN=/containers/tcp
CSV=$D/d1_results.csv
BH=/home/guest2

SSHF="-i $KEY -o StrictHostKeyChecking=accept-new -o ControlMaster=no -o ControlPath=none"
SSHC="-i $KEY -o StrictHostKeyChecking=accept-new -o ControlMaster=auto -o ControlPath=/tmp/cm-%r@%h:%p -o ControlPersist=7200"

now()  { date +%s.%N; }
sub()  { awk "BEGIN{printf \"%.3f\", $1-$2}"; }
bssh() { ssh $SSHC $B "$@"; }     # 不在停機路徑上的指令，一律用常駐連線，省時間

wait_conn() {
  local n
  for i in $(seq 1 150); do
    if [ "$1" = a ]; then
      n=$(ip netns exec mwnet ss -Htn state established '( sport = :5000 )' | wc -l)
    else
      n=$(bssh "sudo ip netns exec mwnet ss -Htn state established '( sport = :5000 )' | wc -l")
    fi
    [ "${n:-0}" -ge 1 ] && return 0
    sleep 0.4
  done
  return 1
}

one_run() {
  local RUN=$1 VAR=$2 MODE=$3
  local BM=pre OK=0 CPID n T0 T1 T2 T3 T4 TEND OUT
  local DUMP XFER NET RST OTHER RC V FINAL_MB
  [ "$MODE" = post ] && BM=post

  # 1. 清理兩邊。v0 刪掉 B 的網路空間（之後在停機路徑上才建）；其他版本事先建好
  runc delete -f tcp 2>/dev/null; pkill -x criu 2>/dev/null
  if [ "$VAR" = v0 ]; then BNET="sudo $BH/net.sh delete"; else BNET="sudo $BH/net.sh create >/dev/null"; fi
  bssh "sudo runc delete -f tcp 2>/dev/null; sudo pkill -x criu; sudo rm -rf /tmp/timg; mkdir -p /tmp/timg; $BNET; sudo podman run --rm docker.io/library/busybox true"
  $D/net.sh create >/dev/null
  $D/net.sh up
  rm -rf /tmp/timg /tmp/work /tmp/lazy_st; mkdir -p /tmp/timg /tmp/work

  # 2. 參數（兩邊同步）
  jq ".process.args=[\"/tcpsrv\",\"$MEM\",\"$DIRTY\",\"$RUN\"]" $BUN/config.json > /tmp/tcfg.json && cp /tmp/tcfg.json $BUN/config.json
  rsync -a -e "ssh $SSHC" /tmp/tcfg.json $B:/tmp/tcfg.json
  bssh "sudo cp /tmp/tcfg.json $BUN/config.json"

  # 3. 在 A 啟動，等客戶端連上，再跑 10 秒
  cd $BUN
  runc run -d tcp &>/dev/null </dev/null
  if ! wait_conn a; then
    echo "   !! 客戶端沒有連上（Windows 的 tcpclient 還開著嗎？）"
    echo "$RUN,$VAR,$MODE,$DIRTY,,,,,,,,,noconn" >> $CSV; return
  fi
  sleep 10

  # 4. pre-copy 的預先複製（不在停機路徑上）
  T0=$(now)
  if [ "$MODE" = pre1 ]; then
    runc checkpoint --pre-dump --image-path /tmp/timg/1 tcp
    rsync -a -e "ssh $SSHC" /tmp/timg/1 $B:/tmp/timg/
  fi

  # 5. ===== 停機開始 =====
  T1=$(now)
  if [ "$MODE" = post ]; then
    runc checkpoint --lazy-pages --tcp-established --page-server 0.0.0.0:$PORT --status-fd 3 \
         --work-path /tmp/work --image-path /tmp/timg/final tcp 3>/tmp/lazy_st &
    CPID=$!
    n=0
    until [ -s /tmp/lazy_st ]; do
      sleep 0.01; n=$((n+1))
      [ $n -ge 3000 ] && { kill $CPID 2>/dev/null; OK=1; break; }
    done
  else
    par=""; [ "$MODE" = pre1 ] && par="--parent-path ../1"
    runc checkpoint --tcp-established --image-path /tmp/timg/final $par tcp || OK=1
  fi
  T2=$(now)
  $D/net.sh down

  if [ "$VAR" = v3 ]; then
    # 常駐通道：一次連線完成 傳輸 + 建網路 + 還原
    P=28000; [ "$MODE" = post ] && P=28001
    OUT=$(tar -C /tmp/timg -c final | socat -t 60 - TCP:$BIP:$P)
    T4=$(now)
    read XFER NET RST RC <<< "$OUT"
    OTHER=$(awk "BEGIN{printf \"%.3f\", ($T4-$T2)-${XFER:-0}-${NET:-0}-${RST:-0}}")
  else
    if [ "$VAR" = v2 ]; then S=$SSHC; else S=$SSHF; fi
    if [ "$VAR" = v0 ]; then NETACT=create; else NETACT=up; fi
    rsync -a -e "ssh $S" /tmp/timg/final $B:/tmp/timg/
    T3=$(now)
    OUT=$(ssh $S $B "sudo $BH/bside.sh $BM $NETACT $AIP $PORT")
    T4=$(now)
    XFER=$(sub $T3 $T2)
    read NET RST RC <<< "$OUT"
    OTHER=$(awk "BEGIN{printf \"%.3f\", ($T4-$T3)-${NET:-0}-${RST:-0}}")
  fi
  [ "${RC:-1}" != 0 ] && OK=1
  DUMP=$(sub $T2 $T1)

  # 6. post-copy：等 A 把記憶體頁都送完（最多 2 分鐘）
  if [ "$MODE" = post ]; then
    n=0
    while kill -0 $CPID 2>/dev/null; do
      sleep 0.5; n=$((n+1))
      if [ $n -ge 240 ]; then echo "   !! post-copy 等太久，強制結束"; pkill -x criu; OK=1; break; fi
    done
    wait $CPID 2>/dev/null
  fi
  TEND=$(now)
  FINAL_MB=$(du -sm /tmp/timg/final | cut -f1)

  # 7. 確認連線在 B 上還活著
  sleep 3
  if [ $OK -eq 0 ] && wait_conn b; then V=ok; else V=fail; fi
  echo "   停機 $(sub $T4 $T1) s = 存檔 $DUMP + 傳輸 $XFER + 建網路 $NET + 還原 $RST + 其他 $OTHER，連線 $V"
  echo "$RUN,$VAR,$MODE,$DIRTY,$DUMP,$XFER,$NET,$RST,$OTHER,$(sub $T4 $T1),$(sub $TEND $T0),$FINAL_MB,$V" >> $CSV
  sleep 3
}

# ===== 準備（只做一次）=====
echo "[準備] 安裝 socat、把 B 端腳本放到 B、啟動常駐接收端"
apt-get install -y socat >/dev/null 2>&1
ssh $SSHC $B true   # 建立常駐 SSH 連線
rsync -a -e "ssh $SSHC" $D/net.sh $D/bside.sh $D/brecv.sh $D/bdaemon.sh $B:/tmp/
bssh "sudo apt-get install -y socat >/dev/null 2>&1; cp /tmp/net.sh /tmp/bside.sh /tmp/brecv.sh /tmp/bdaemon.sh $BH/; chmod +x $BH/*.sh; sudo $BH/bdaemon.sh $AIP"

[ -f $CSV ] || echo "run,variant,mode,dirty_MBps,dump_s,transfer_s,net_s,restore_s,other_s,downtime_s,total_s,final_MB,conn" > $CSV
echo "開始：重複 $REPS 次，每次 12 種條件（約每次 30–40 秒）"
for rep in $(seq 1 $REPS); do
  k=0
  for c in $(for v in v0 v1 v2 v3; do for m in stop pre1 post; do echo "$v:$m"; done; done | shuf); do
    k=$((k+1))
    VAR=${c%%:*}; MODE=${c##*:}; RUN="d${rep}_${k}_${VAR}_${MODE}"
    echo ">>> [$(date +%H:%M:%S)] 第 $rep/$REPS 次 ($k/12)  $VAR  $MODE"
    one_run $RUN $VAR $MODE
  done
done
runc delete -f tcp 2>/dev/null
bssh "sudo runc delete -f tcp 2>/dev/null; sudo pkill -x socat"
echo "全部完成！結果在 $CSV"
