#!/bin/bash
# 修正版 diskless 重跑：3 種改寫速度 × 5 種輪數 × 重複 3 次 = 45 次，約 15 分鐘
for rep in 1 2 3; do
  for dirty in 4 16 64; do
    for r in 0 1 2 3 5; do
      echo ">>> 第 $rep 次  diskless  改寫 ${dirty}MB/s  輪數 $r"
      /home/vito-huang/mig/mig.sh $r $dirty diskless | grep "停機時間"
    done
  done
done
echo "全部完成！"
