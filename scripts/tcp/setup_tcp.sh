#!/bin/bash
# 在 VM-A 執行一次：編譯伺服器、做出 tcp 容器、同步到 B、兩邊建立網路空間
# 用法: sudo ./setup_tcp.sh
set -e
B=guest2@192.168.104.129
KEY=/home/vito-huang/.ssh/id_ed25519
SSHOPT="-i $KEY -o StrictHostKeyChecking=accept-new"
D=/home/vito-huang/mig

echo "[1/5] 安裝工具"
apt-get install -y iputils-arping iptables >/dev/null 2>&1

echo "[2/5] 編譯 TCP 伺服器"
gcc -O2 -static -pthread -o $D/tcpsrv $D/tcpsrv.c

echo "[3/5] 做出 tcp 容器（沿用 mw 的檔案系統，網路改用外部網路空間）"
runc delete -f tcp 2>/dev/null || true
rm -rf /containers/tcp; mkdir -p /containers/tcp
cp -a /containers/mw/rootfs /containers/tcp/rootfs
cp $D/tcpsrv /containers/tcp/rootfs/
rm -f /containers/tcp/rootfs/progress
jq '.process.args=["/tcpsrv","64","0"] | (.linux.namespaces[] | select(.type=="network")).path="/var/run/netns/mwnet"' \
   /containers/mw/config.json > /containers/tcp/config.json

echo "[4/5] 同步到 B，並在 B 建立網路空間（先關閉）"
tar -C /containers -czf /tmp/tcp.tgz tcp
rsync -a -e "ssh $SSHOPT" /tmp/tcp.tgz $D/net.sh $B:/tmp/
ssh $SSHOPT $B "sudo apt-get install -y iputils-arping iptables >/dev/null 2>&1; sudo runc delete -f tcp 2>/dev/null; sudo rm -rf /containers/tcp; sudo tar -C /containers -xzf /tmp/tcp.tgz; cp /tmp/net.sh ~/net.sh; chmod +x ~/net.sh; sudo ~/net.sh create"

echo "[5/5] 在 A 建立網路空間並打開"
chmod +x $D/net.sh
$D/net.sh create
$D/net.sh up
sleep 1
echo "完成！容器 IP 192.168.104.200 目前在 A"
