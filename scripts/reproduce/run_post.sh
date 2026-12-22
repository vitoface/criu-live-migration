#!/bin/bash
# 論文重現：post-copy，3 種改寫速度 × 重複 3 次 = 9 次，約 5 分鐘
for rep in 1 2 3; do
  for dirty in 4 16 64; do
    echo ">>> 第 $rep 次  postcopy  改寫 ${dirty}MB/s"
    /home/vito-huang/mig/mig.sh 0 $dirty postcopy | grep -E "停機時間|總遷移時間|progress"
  done
done
echo "全部完成！"
