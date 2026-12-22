#!/bin/bash
# 用法: sudo ./mig.sh <pre-copy 輪數 或 auto> <每秒改寫MB> <disk|diskless|postcopy>
#   輪數填數字 = 固定輪數（論文的做法）
#   輪數填 auto = 我們的延伸：每輪看資料量有沒有明顯變小，自動決定何時停機
#   模式 postcopy = 先在 B 啟動，缺哪一頁記憶體再回 A 拿（此時輪數會被忽略）
ROUNDS=${1:-0}
DIRTY=${2:-16}
MODE=${3:-disk}
MEM=256
# ---- auto 模式的參數 ----
TARGET_MB=8     # 這輪資料量已經 <= 8 MB → 夠小了，停機
RATIO=70        # 這輪資料量 > 上一輪的 70% → 縮不太下去了，停機
MAXR=8          # 最多做 8 輪
# -------------------------
AIP=192.168.104.128
BIP=192.168.104.129
B=guest2@$BIP
PORT=27000
CT=mw
BUNDLE=/containers/mw
KEY=/home/vito-huang/.ssh/id_ed25519
SSHOPT="-i $KEY -o StrictHostKeyChecking=accept-new"
CSV=/home/vito-huang/mig/results_ext.csv
now()  { date +%s.%N; }
push() { rsync -a -e "ssh $SSHOPT" "$1" $B:/tmp/img/; }
diff() { awk "BEGIN{printf \"%.3f\", $1-$2}"; }

# 存一輪： $1=這輪資料夾名稱  $2=上一輪名稱(可空)  $3=--pre-dump 或空
dump() {
  local par="" prev=""
  [ -n "$2" ] && par="--parent-path ../$2" && prev="--prev-images-dir ../$2"
  if [ "$MODE" = diskless ]; then
    ssh $SSHOPT $B "mkdir -p /tmp/img/$1 && sudo criu page-server -d --images-dir /tmp/img/$1 --port $PORT $prev </dev/null &>/dev/null"
    runc checkpoint $3 --page-server $BIP:$PORT --image-path /tmp/img/$1 $par $CT
  else
    runc checkpoint $3 --image-path /tmp/img/$1 $par $CT
  fi
  push /tmp/img/$1
}

# 某一輪實際傳了多少 KB（diskless / postcopy 時以 B 上的資料為準）
sizekb() {
  if [ "$MODE" = disk ]; then
    du -sk /tmp/img/$1 | cut -f1
  else
    ssh $SSHOPT $B "du -sk /tmp/img/$1 | cut -f1"
  fi
}

# 設定受測程式參數，兩邊同步
runc delete -f $CT 2>/dev/null
pkill -x criu 2>/dev/null
jq ".process.args=[\"/memwriter\",\"$MEM\",\"$DIRTY\"]" $BUNDLE/config.json > /tmp/cfg.json && cp /tmp/cfg.json $BUNDLE/config.json
rsync -a -e "ssh $SSHOPT" $BUNDLE/config.json $B:/tmp/cfg.json

# 清理兩邊
ssh $SSHOPT $B "sudo pkill -x criu; sudo runc delete -f $CT 2>/dev/null; sudo cp /tmp/cfg.json $BUNDLE/config.json; sudo rm -f $BUNDLE/rootfs/progress; sudo rm -rf /tmp/img; mkdir -p /tmp/img; sudo podman run --rm docker.io/library/busybox true"
rm -rf /tmp/img /tmp/work /tmp/lazy_st; mkdir -p /tmp/img /tmp/work

# 啟動容器
cd $BUNDLE
runc run -d $CT &>/dev/null </dev/null
sleep 10

T0=$(now); PREV=""; SIZES=""
if [ "$MODE" = postcopy ]; then
  # ===== Post-copy =====
  POLICY=postcopy; USED=0
  T1=$(now)
  # A：凍結並存下記憶體以外的狀態，然後在 A 上當「頁面伺服器」等 B 來拿記憶體
  runc checkpoint --lazy-pages --page-server 0.0.0.0:$PORT --status-fd 3 \
       --work-path /tmp/work --image-path /tmp/img/final $CT 3>/tmp/lazy_st &
  CPID=$!
  n=0
  until [ -s /tmp/lazy_st ]; do
    sleep 0.05; n=$((n+1))
    if [ $n -ge 600 ]; then echo "  !! A 的 lazy 存檔 30 秒內沒有準備好，請看 /tmp/work 裡的 log"; kill $CPID; exit 1; fi
  done
  # 只把很小的狀態檔傳給 B（不含記憶體）
  push /tmp/img/final
  # B：先開 lazy-pages 接收器，再立刻還原；缺頁時會自動回 A 拿
  ssh $SSHOPT $B "sudo sh -c 'criu lazy-pages --page-server --address $AIP --port $PORT -D /tmp/img/final </dev/null >/tmp/lazy.log 2>&1 &'; sleep 0.3; cd $BUNDLE && sudo runc restore -d --lazy-pages --work-path /tmp/img/final --image-path /tmp/img/final $CT &>/dev/null </dev/null"
  T4=$(now)
  # 等 A 把所有記憶體頁都送完（A 的 checkpoint 程序結束）
  wait $CPID
  TEND=$(now)
else
  # ===== Pre-copy（固定輪數 或 auto）=====
  if [ "$ROUNDS" = auto ]; then
    POLICY=auto; i=0; LAST=0
    while :; do
      i=$((i+1))
      dump $i "$PREV" --pre-dump; PREV=$i
      S=$(sizekb $i); SIZES="$SIZES $((S/1024))MB"
      [ $S -le $((TARGET_MB*1024)) ] && break                         # 夠小了
      [ $LAST -gt 0 ] && [ $((S*100)) -gt $((LAST*RATIO)) ] && break  # 縮不下去了
      [ $i -ge $MAXR ] && break                                       # 上限
      LAST=$S
    done
    USED=$i
  else
    POLICY=fixed
    for i in $(seq 1 $ROUNDS); do
      dump $i "$PREV" --pre-dump; PREV=$i
    done
    USED=$ROUNDS
  fi
  # 最後一輪（停機開始）
  T1=$(now)
  dump final "$PREV" ""
  ssh $SSHOPT $B "cd $BUNDLE && sudo runc restore -d --image-path /tmp/img/final $CT &>/dev/null </dev/null"
  T4=$(now)
  TEND=$T4
fi

# 確認 B 有接著跑
sleep 2
P=$(ssh $SSHOPT $B "cat $BUNDLE/rootfs/progress")
FINAL_MB=$(( $(sizekb final) / 1024 ))

echo "===== $MODE | 改寫 ${DIRTY} MB/s | $POLICY | 實際輪數 $USED ====="
[ -n "$SIZES" ] && echo "  每輪大小:$SIZES"
echo "  停機時傳的資料:  $FINAL_MB MB"
echo "  >> 停機時間:     $(diff $T4 $T1) s"
echo "  >> 總遷移時間:   $(diff $TEND $T0) s"
echo "  B 的 progress:   $P"
[ -f $CSV ] || echo "mode,dirty_MBps,policy,rounds_used,downtime_s,total_s,final_MB,progress" > $CSV
echo "$MODE,$DIRTY,$POLICY,$USED,$(diff $T4 $T1),$(diff $TEND $T0),$FINAL_MB,$P" >> $CSV
