#!/bin/bash
# TCP 連線遷移的正式實驗（可以放著跑一整晚）
# 4 種方法（stop-and-copy、pre-copy 1 輪、pre-copy 2 輪、post-copy）× 3 種改寫速度 × 重複 N 次
# 每次重複都把 12 種條件的順序打亂
# 用法: sudo ./tcp_exp.sh [重複次數，預設 10] [實驗編號前綴，預設 r]
REPS=${1:-10}
PREFIX=${2:-r}
MEM=256
AIP=192.168.104.128
BIP=192.168.104.129
B=guest2@$BIP
PORT=27000
KEY=/home/vito-huang/.ssh/id_ed25519
SSHOPT="-i $KEY -o StrictHostKeyChecking=accept-new"
D=/home/vito-huang/mig
BUN=/containers/tcp
CSV=$D/tcp_results.csv

now()  { date +%s.%N; }
diff() { awk "BEGIN{printf \"%.3f\", $1-$2}"; }
bssh() { ssh $SSHOPT $B "$@"; }
push() { rsync -a -e "ssh $SSHOPT" "$1" $B:/tmp/timg/; }

# 等客戶端連上（$1 = a 或 b，看容器在哪台）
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
  local RUN=$1 MODE=$2 DIRTY=$3 PREV="" par="" OK=0 V T0 T1 T4 TEND CPID FINAL_MB n

  # 1. 清理兩邊、重建網路空間（容器 IP 回到 A）
  runc delete -f tcp 2>/dev/null; pkill -x criu 2>/dev/null
  bssh "sudo runc delete -f tcp 2>/dev/null; sudo pkill -x criu; sudo rm -rf /tmp/timg; mkdir -p /tmp/timg; sudo ~/net.sh create >/dev/null; sudo podman run --rm docker.io/library/busybox true"
  $D/net.sh create >/dev/null
  $D/net.sh up
  rm -rf /tmp/timg /tmp/work /tmp/lazy_st; mkdir -p /tmp/timg /tmp/work

  # 2. 設定這次的參數（兩邊同步）
  jq ".process.args=[\"/tcpsrv\",\"$MEM\",\"$DIRTY\",\"$RUN\"]" $BUN/config.json > /tmp/tcfg.json && cp /tmp/tcfg.json $BUN/config.json
  rsync -a -e "ssh $SSHOPT" /tmp/tcfg.json $B:/tmp/tcfg.json
  bssh "sudo cp /tmp/tcfg.json $BUN/config.json"

  # 3. 在 A 啟動容器，等 Windows 客戶端連上，再跑 10 秒
  cd $BUN
  runc run -d tcp &>/dev/null </dev/null
  if ! wait_conn a; then
    echo "   !! 客戶端沒有連上（Windows 的 tcpclient 還開著嗎？）"
    echo "$RUN,$MODE,$DIRTY,,,,noconn" >> $CSV; return
  fi
  sleep 10

  # 4. 遷移
  T0=$(now)
  if [ "$MODE" = pre1 ] || [ "$MODE" = pre2 ]; then
    for i in $(seq 1 ${MODE#pre}); do
      par=""; [ -n "$PREV" ] && par="--parent-path ../$PREV"
      runc checkpoint --pre-dump --image-path /tmp/timg/$i $par tcp
      push /tmp/timg/$i
      PREV=$i
    done
  fi

  T1=$(now)   # ---- 停機開始 ----
  if [ "$MODE" = post ]; then
    runc checkpoint --lazy-pages --tcp-established --page-server 0.0.0.0:$PORT --status-fd 3 \
         --work-path /tmp/work --image-path /tmp/timg/final tcp 3>/tmp/lazy_st &
    CPID=$!
    n=0
    until [ -s /tmp/lazy_st ]; do
      sleep 0.05; n=$((n+1))
      [ $n -ge 600 ] && { kill $CPID 2>/dev/null; OK=1; break; }
    done
    $D/net.sh down
    push /tmp/timg/final
    bssh "sudo ~/net.sh up; sudo sh -c 'criu lazy-pages --page-server --address $AIP --port $PORT -D /tmp/timg/final </dev/null >/tmp/lazy.log 2>&1 &'; sleep 0.3; cd $BUN && sudo runc restore -d --lazy-pages --tcp-established --work-path /tmp/timg/final --image-path /tmp/timg/final tcp &>/dev/null </dev/null" || OK=1
    T4=$(now)
    # 等 A 把記憶體頁都送完；超過 2 分鐘代表 B 那邊出事了，強制結束，避免整個實驗卡住
    n=0
    while kill -0 $CPID 2>/dev/null; do
      sleep 0.5; n=$((n+1))
      if [ $n -ge 240 ]; then echo "   !! post-copy 等太久，強制結束"; pkill -x criu; OK=1; break; fi
    done
    wait $CPID 2>/dev/null
    TEND=$(now)
  else
    par=""; [ -n "$PREV" ] && par="--parent-path ../$PREV"
    runc checkpoint --tcp-established --image-path /tmp/timg/final $par tcp || OK=1
    $D/net.sh down
    push /tmp/timg/final
    bssh "sudo ~/net.sh up; cd $BUN && sudo runc restore -d --tcp-established --image-path /tmp/timg/final tcp &>/dev/null </dev/null" || OK=1
    T4=$(now)
    TEND=$T4
  fi
  FINAL_MB=$(du -sm /tmp/timg/final | cut -f1)

  # 5. 確認連線在 B 上還活著
  sleep 3
  if [ $OK -eq 0 ] && wait_conn b; then V=ok; else V=fail; fi
  echo "   停機 $(diff $T4 $T1) s，總時間 $(diff $TEND $T0) s，停機時傳 ${FINAL_MB} MB，連線 $V"
  echo "$RUN,$MODE,$DIRTY,$(diff $T4 $T1),$(diff $TEND $T0),$FINAL_MB,$V" >> $CSV
  sleep 3   # 讓客戶端多記錄幾筆遷移後的回覆
}

[ -f $CSV ] || echo "run,mode,dirty_MBps,downtime_s,total_s,final_MB,conn" > $CSV
echo "開始：重複 $REPS 次，每次 12 種條件（約每次 30–40 秒）"
for rep in $(seq 1 $REPS); do
  k=0
  for c in $(for m in stop pre1 pre2 post; do for d in 4 16 64; do echo "$m:$d"; done; done | shuf); do
    k=$((k+1))
    MODE=${c%%:*}; DIRTY=${c##*:}; RUN="${PREFIX}${rep}_${k}_${MODE}_${DIRTY}"
    echo ">>> [$(date +%H:%M:%S)] 第 $rep/$REPS 次 ($k/12)  $MODE  改寫 ${DIRTY}MB/s"
    one_run $RUN $MODE $DIRTY
  done
done
# 收尾：關掉容器
runc delete -f tcp 2>/dev/null
bssh "sudo runc delete -f tcp 2>/dev/null"
echo "全部完成！結果在 $CSV"
