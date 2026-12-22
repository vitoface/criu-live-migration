#!/bin/bash
# 在 B 上啟動兩個常駐接收端：28000 給 pre-copy / stop-and-copy，28001 給 post-copy
# 用法: sudo /home/guest2/bdaemon.sh <A的IP>
AIP=$1; PORT=27000
pkill -x socat 2>/dev/null; sleep 0.3
nohup socat TCP-LISTEN:28000,reuseaddr,fork SYSTEM:"/home/guest2/brecv.sh pre $AIP $PORT" </dev/null >/dev/null 2>&1 &
nohup socat TCP-LISTEN:28001,reuseaddr,fork SYSTEM:"/home/guest2/brecv.sh post $AIP $PORT" </dev/null >/dev/null 2>&1 &
sleep 0.3
echo "B 的常駐接收端已啟動"
