#!/bin/bash
# TCP 容器遷移（stop-and-copy）：A → B，連線不中斷
# 前提：tcp 容器正在 A 上跑，Windows 的客戶端已連上
# 用法: sudo ./tcp_mig.sh
B=guest2@192.168.104.129
KEY=/home/vito-huang/.ssh/id_ed25519
SSHOPT="-i $KEY -o StrictHostKeyChecking=accept-new"
D=/home/vito-huang/mig
now()  { date +%s.%N; }
diff() { awk "BEGIN{printf \"%.3f\", $1-$2}"; }

# 準備 B
ssh $SSHOPT $B "sudo runc delete -f tcp 2>/dev/null; sudo rm -rf /tmp/timg; sudo podman run --rm docker.io/library/busybox true"
rm -rf /tmp/timg

T1=$(now)
# A：凍結容器，連 TCP 連線狀態一起存下來
cd /containers/tcp
runc checkpoint --tcp-established --image-path /tmp/timg tcp || { echo "!! A 存檔失敗"; exit 1; }
T2=$(now)
# A：關掉這台的容器 IP
$D/net.sh down
# 傳到 B
rsync -a -e "ssh $SSHOPT" /tmp/timg $B:/tmp/
T3=$(now)
# B：打開同一個 IP、廣播，然後還原（含 TCP 連線）
ssh $SSHOPT $B "sudo ~/net.sh up; cd /containers/tcp && sudo runc restore -d --tcp-established --image-path /tmp/timg tcp &>/dev/null </dev/null" \
  || echo "!! B 還原失敗"
T4=$(now)

echo "===== TCP 遷移（stop-and-copy）====="
echo "  存檔大小:   $(du -sh /tmp/timg | cut -f1)"
echo "  A 存檔:     $(diff $T2 $T1) s"
echo "  傳輸:       $(diff $T3 $T2) s"
echo "  B 還原:     $(diff $T4 $T3) s"
echo "  >> 停機時間（腳本計時）: $(diff $T4 $T1) s"
echo "  請看 Windows 客戶端的「最大間隔」= 使用者實際感受到的中斷時間"
