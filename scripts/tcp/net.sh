#!/bin/bash
# 容器專用的網路空間（兩台 VM 都要有）
# 用法: sudo ./net.sh create | up | down | delete
NS=mwnet
IP=192.168.104.200
DEV=ens33
case "$1" in
  create)  # 建立網路空間與固定 IP，網卡先保持關閉
    # 上一次的容器剛被關掉時，舊網路空間可能還沒完全消失、IP 還被佔著
    # → 重試到成功為止（最多約 10 秒）
    # 先強制結束還留在舊網路空間裡的程式（例如 post-copy 失敗時卡住的容器），
    # 不然舊網路空間不會消失，IP 一直被佔著
    for p in $(ip netns pids $NS 2>/dev/null); do kill -9 $p 2>/dev/null; done
    ok=0
    for i in $(seq 1 100); do
      ip netns del $NS 2>/dev/null
      ip netns add $NS 2>/dev/null
      ip link add link $DEV name ipv0 type ipvlan mode l2 2>/dev/null
      ip link set ipv0 netns $NS 2>/dev/null
      if ip netns exec $NS ip addr add $IP/24 dev ipv0 2>/dev/null; then ok=1; break; fi
      sleep 0.1
    done
    ip netns exec $NS ip link set lo up
    [ $ok = 1 ] && echo "網路空間 $NS 已建立（IP $IP，目前關閉）" || echo "!! 網路空間建立失敗：IP 仍被佔用" ;;
  ensure)  # 網路空間已經存在且 IP 還在 → 沿用，只把網卡關掉；不存在才重建
    # （每次都刪掉重建的話，舊網路空間會被上一個容器殘留的 TCP 連線拖住一陣子，
    #   IP 還被佔著，新的就設不上去，還原時就會 Cannot assign requested address）
    if ip netns exec $NS ip -4 addr show ipv0 2>/dev/null | grep -q "$IP/"; then
      ip netns exec $NS ip link set ipv0 down
      # CRIU 存檔（--tcp-established）後會把來源端的網路「鎖住」（加防火牆規則擋掉所有封包），
      # 而且不會自動解開。沿用網路空間時要自己清掉，不然新容器收不到任何連線
      ip netns exec $NS nft flush ruleset 2>/dev/null
      ip netns exec $NS iptables -F 2>/dev/null; ip netns exec $NS iptables -X 2>/dev/null
      echo "網路空間 $NS 沿用（IP $IP，目前關閉，已清除防火牆規則）"
    else
      "$0" create
    fi ;;
  up)      # 打開網卡，並廣播「這個 IP 現在在我這台」
    ip netns exec $NS ip link set ipv0 up
    ip netns exec $NS arping -U -c 1 -w 1 -I ipv0 $IP >/dev/null 2>&1 &
    ;;
  down)    # 關掉網卡（搬走之後用）
    ip netns exec $NS ip link set ipv0 down ;;
  delete)  # 刪除網路空間（先結束裡面還在跑的程式）
    for p in $(ip netns pids $NS 2>/dev/null); do kill -9 $p 2>/dev/null; done
    ip netns del $NS 2>/dev/null
    sleep 0.3 ;;
  *) echo "用法: sudo $0 create|ensure|up|down|delete" ;;
esac
