#!/bin/bash
# B 端：建網路 + 還原，回報各段耗時（在 B 上自己計時，避免兩台時鐘不同步）
# 用法: sudo /home/guest2/bside.sh <pre|post> <create|up> <A的IP> <page-server埠> [guard]
#   guard = 1：還原完成前，先擋掉進來的 TCP 封包（方向三的修正）
#           原因：B 的網卡打開後、還原完成前，客戶端的重傳若先到，B 會回 RST，連線就斷了
# 輸出: "<建網路秒數> <還原秒數> <還原結束碼> <還原前IP在不在(1/0)>"
MODE=$1; NET=$2; AIP=$3; PORT=$4; GUARD=${5:-0}
BUN=/containers/tcp
IMG=/tmp/timg/final
NSX="ip netns exec mwnet"
t() { date +%s.%N; }

t0=$(t)
[ "$NET" = create ] && /home/guest2/net.sh create >/dev/null   # 論文做法：凍結之後才建網路空間
[ "$GUARD" = 1 ] && $NSX iptables -I INPUT -p tcp --dport 5000 -j DROP
/home/guest2/net.sh up
t1=$(t)
# 記錄還原前 IP 在不在（診斷用）
IPOK=$($NSX ip -4 addr show ipv0 2>/dev/null | grep -c "192.168.104.200/")

cd $BUN
if [ "$MODE" = post ]; then
  criu lazy-pages --page-server --address $AIP --port $PORT -D $IMG </dev/null >/tmp/lazy.log 2>&1 &
  for i in $(seq 1 200); do ls $IMG/*.socket &>/dev/null && break; sleep 0.01; done
  sleep 0.3   # lazy-pages 建好 socket 後還需要一點時間準備，太早還原會失敗
  runc restore -d --lazy-pages --tcp-established --work-path $IMG --image-path $IMG tcp </dev/null &>/dev/null
  rc=$?
else
  runc restore -d --tcp-established --work-path $IMG --image-path $IMG tcp </dev/null &>/dev/null
  rc=$?
fi
[ "$GUARD" = 1 ] && $NSX iptables -D INPUT -p tcp --dport 5000 -j DROP
t2=$(t)
chmod 644 $IMG/restore.log 2>/dev/null
awk "BEGIN{printf \"%.3f %.3f $rc $IPOK\n\", $t1-$t0, $t2-$t1}"
