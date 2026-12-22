#!/bin/bash
# 常駐通道（方向一的優化 3）：從 socket 收存檔，收完立刻建網路 + 還原，把耗時回傳給 A
# 由 bdaemon.sh 透過 socat 啟動，不用手動執行
MODE=$1; AIP=$2; PORT=$3
t0=$(date +%s.%N)
rm -rf /tmp/timg/final; mkdir -p /tmp/timg
tar -C /tmp/timg -x
t1=$(date +%s.%N)
out=$(/home/guest2/bside.sh $MODE up $AIP $PORT)
awk "BEGIN{printf \"%.3f\", $t1-$t0}"; echo " $out"
