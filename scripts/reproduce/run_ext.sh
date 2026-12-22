#!/bin/bash
# 延伸實驗：固定輪數（0,1,2,3,5） vs 自動（auto），diskless 模式
# 3 種改寫速度 × 6 種策略 × 重複 3 次 = 54 次，約 20~25 分鐘
for rep in 1 2 3; do
  for dirty in 4 16 64; do
    for r in 0 1 2 3 5 auto; do
      echo ">>> 第 $rep 次  改寫 ${dirty}MB/s  輪數 $r"
      /home/vito-huang/mig/mig.sh $r $dirty diskless | grep -E "每輪大小|實際輪數|停機時間"
    done
  done
done
echo "全部完成！"
