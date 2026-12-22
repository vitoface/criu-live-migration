#!/bin/bash
# 方向三・第三步：修正「還原失敗（Cannot assign requested address）」
# 兩種網路空間處理方式交錯比較（都有擋封包）：
#   n0 = 每次都刪掉重建網路空間（之前的做法）
#   n1 = 網路空間沿用，不刪除（修正）
# 3 種方式 × 2 組 × 重複 N 次（預設 10，約 35–40 分鐘）
# 用法: sudo ./d3_diag3.sh [重複次數]
# 結束後會產生 ~/mig/diag.tgz，裡面有封包檔和所有紀錄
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
BH=/home/guest2
OUT=/tmp/diag
CSV=$OUT/d3_diag.csv
SSHC="-i $KEY -o StrictHostKeyChecking=accept-new -o ControlMaster=auto -o ControlPath=/tmp/cm-%r@%h:%p -o ControlPersist=7200"

now()  { date +%s.%N; }
sub()  { awk "BEGIN{printf \"%.3f\", $1-$2}"; }
bssh() { ssh $SSHC $B "$@"; }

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
  local RUN=$1 MODE=$2 NM=$3 G=1 BM=pre NETCMD=create IPOK CPID n T1 T2 T4 RES NET RST RC
  [ "$MODE" = post ] && BM=post

  [ "$NM" = 1 ] && NETCMD=ensure
  runc delete -f tcp 2>/dev/null; pkill -x criu 2>/dev/null
  bssh "sudo runc delete -f tcp 2>/dev/null; sudo pkill -x criu; sudo rm -rf /tmp/timg /tmp/lazy.log; mkdir -p /tmp/timg; sudo $BH/net.sh $NETCMD >/dev/null; sudo podman run --rm docker.io/library/busybox true"
  $D/net.sh $NETCMD >/dev/null
  $D/net.sh up
  rm -rf /tmp/timg /tmp/work /tmp/lazy_st; mkdir -p /tmp/timg /tmp/work

  jq ".process.args=[\"/tcpsrv\",\"$MEM\",\"$DIRTY\",\"$RUN\"]" $BUN/config.json > /tmp/tcfg.json && cp /tmp/tcfg.json $BUN/config.json
  rsync -a -e "ssh $SSHC" /tmp/tcfg.json $B:/tmp/tcfg.json
  bssh "sudo cp /tmp/tcfg.json $BUN/config.json"

  cd $BUN
  runc run -d tcp &>/dev/null </dev/null
  if ! wait_conn a; then
    echo "   !! 客戶端沒有連上（Windows 的 tcpclient 還開著嗎？）"
    echo "$RUN,$MODE,$NM,,,,,,noconn" >> $CSV; return
  fi
  sleep 10

  if [ "$MODE" = pre1 ]; then
    runc checkpoint --pre-dump --image-path /tmp/timg/1 tcp
    rsync -a -e "ssh $SSHC" /tmp/timg/1 $B:/tmp/timg/
  fi

  echo "$(date +%s.%N) $RUN freeze" >> $OUT/events.txt
  T1=$(now)
  if [ "$MODE" = post ]; then
    runc checkpoint --lazy-pages --tcp-established --page-server 0.0.0.0:$PORT --status-fd 3 \
         --work-path /tmp/work --image-path /tmp/timg/final tcp 3>/tmp/lazy_st &
    CPID=$!
    n=0
    until [ -s /tmp/lazy_st ]; do sleep 0.01; n=$((n+1)); [ $n -ge 3000 ] && { kill $CPID 2>/dev/null; break; }; done
  else
    par=""; [ "$MODE" = pre1 ] && par="--parent-path ../1"
    runc checkpoint --tcp-established --image-path /tmp/timg/final $par tcp
  fi
  T2=$(now)
  $D/net.sh down
  echo "$(date +%s.%N) $RUN a_down" >> $OUT/events.txt
  rsync -a -e "ssh $SSHC" /tmp/timg/final $B:/tmp/timg/
  RES=$(ssh $SSHC $B "sudo $BH/bside.sh $BM up $AIP $PORT $G")
  T4=$(now)
  echo "$(date +%s.%N) $RUN b_restored" >> $OUT/events.txt
  read NET RST RC IPOK <<< "$RES"

  if [ "$MODE" = post ]; then
    n=0
    while kill -0 $CPID 2>/dev/null; do
      sleep 0.5; n=$((n+1))
      [ $n -ge 240 ] && { echo "   !! post-copy 等太久，強制結束"; pkill -x criu; break; }
    done
    wait $CPID 2>/dev/null
  fi

  # 保存紀錄：A 的存檔紀錄、B 的還原紀錄（只看這些才知道失敗時 CRIU 說了什麼）
  cp /tmp/timg/final/dump.log $OUT/$RUN.dump.log 2>/dev/null
  cp /tmp/work/dump.log $OUT/$RUN.dump.log 2>/dev/null
  bssh "sudo cat /tmp/timg/final/restore.log" > $OUT/$RUN.restore.log 2>/dev/null
  [ "$MODE" = post ] && bssh "sudo cat /tmp/lazy.log" > $OUT/$RUN.lazy.log 2>/dev/null

  echo "   停機 $(sub $T4 $T1) s，B 還原結束碼 $RC，還原前 IP 在不在 $IPOK"
  echo "$RUN,$MODE,$NM,$(sub $T4 $T1),$NET,$RST,$RC,$IPOK,done" >> $CSV
  sleep 4
}

# ===== 準備 =====
rm -rf $OUT; mkdir -p $OUT
echo "run,mode,netkeep,downtime_s,net_s,restore_s,restore_rc,ip_ok,status" > $CSV
echo "[準備] 安裝 tcpdump，兩台開始抓封包"
apt-get install -y tcpdump >/dev/null 2>&1
ssh $SSHC $B true
rsync -a -e "ssh $SSHC" $D/bside.sh $D/net.sh $B:/tmp/
bssh "cp /tmp/bside.sh /tmp/net.sh $BH/; chmod +x $BH/bside.sh $BH/net.sh"
bssh "sudo apt-get install -y tcpdump >/dev/null 2>&1; sudo pkill -x tcpdump; sudo rm -f /tmp/b.pcap"
pkill -x tcpdump 2>/dev/null
# 只抓跟容器 IP 有關的封包和 ARP，每個封包只留前 200 bytes
nohup tcpdump -i ens33 -s 200 -U -w $OUT/a.pcap 'host 192.168.104.200 or arp' >/dev/null 2>&1 &
bssh "sudo sh -c 'nohup tcpdump -i ens33 -s 200 -U -w /tmp/b.pcap \"host 192.168.104.200 or arp\" >/dev/null 2>&1 &'"
sleep 2
# 兩台的時鐘差（分析封包時間用）
echo "A $(date +%s.%N)  B $(bssh 'date +%s.%N')" > $OUT/clock.txt

echo "開始：重複 $REPS 次，每次 6 種條件"
for rep in $(seq 1 $REPS); do
  k=0
  for c in $(for m in stop pre1 post; do for g in 0 1; do echo "$m:$g"; done; done | shuf); do
    k=$((k+1)); MODE=${c%%:*}; NM=${c##*:}; RUN="z${rep}_${k}_${MODE}_n${NM}"
    echo ">>> [$(date +%H:%M:%S)] 第 $rep/$REPS 次 ($k/6)  $MODE  沿用網路空間=$NM"
    one_run $RUN $MODE $NM
  done
done

# ===== 收尾：停止抓封包，打包所有紀錄 =====
runc delete -f tcp 2>/dev/null
pkill -x tcpdump
bssh "sudo runc delete -f tcp 2>/dev/null; sudo pkill -x tcpdump; sleep 1; sudo chmod 644 /tmp/b.pcap"
rsync -a -e "ssh $SSHC" $B:/tmp/b.pcap $OUT/b.pcap
tar -C /tmp -czf $D/diag3.tgz diag
chmod 644 $D/diag3.tgz
echo "全部完成！請把 ~/mig/diag3.tgz 傳到 Windows 給 Claude"
