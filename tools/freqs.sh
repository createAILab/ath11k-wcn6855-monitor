#!/bin/bash
# Все разрешённые частоты карты: 2,4 ГГц, 5 ГГц (включая DFS), 6 ГГц (PSC-каналы, где живут точки 6 ГГц).
iw list | awk '
  /Band 1:/{b=1} /Band 2:/{b=2} /Band 4:/{b=4}
  /MHz \[/ && !/disabled/ {
    f=$2+0; c=$4; gsub(/[\[\]]/,"",c)
    if (b==4 && (c-5)%16!=0) next      # 6 ГГц: только PSC 5,21,37,53,69,85
    print f
  }' | sort -n | uniq | paste -sd,
