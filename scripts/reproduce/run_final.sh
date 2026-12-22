#!/bin/bash
# 最終實驗：所有方法在「同一段時間」交錯跑，結果才能互相比較
# 每次重複都把 36 種條件的順序打亂，避免電腦越跑越慢造成偏差
# 共 3 次重複 × 36 種條件 = 108 次，約 40~50 分鐘
for rep in 1 2 3; do
  {
    for dirty in 4 16 64; do
      for r in 0 1 2 3 5; do
        echo "$r $dirty disk"
        echo "$r $dirty diskless"
      done
      echo "auto $dirty diskless"
      echo "0 $dirty postcopy"
    done
  } | shuf > /tmp/order.txt
  n=0
  while read r dirty mode; do
    n=$((n+1))
    echo ">>> 第 $rep 次 ($n/36)  $mode  改寫 ${dirty}MB/s  輪數 $r"
    /home/vito-huang/mig/mig.sh $r $dirty $mode </dev/null | grep -E "每輪大小|停機時間"
  done < /tmp/order.txt
done
echo "全部完成！"
