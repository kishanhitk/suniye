#!/bin/bash
# compare.sh <folder A> <folder B>: days and questions must be the same; the phrases for the page are compared alone.
for i in 1 2 3 4 5; do
  rows=$(wc -l < "$1/$i.tsv" | tr -d ' '); times=$(awk -F'\t' '$2 != "-"' "$1/$i.tsv" | wc -l | tr -d ' ')
  days=$(diff <(cut -f1-4 "$1/$i.tsv") <(cut -f1-4 "$2/$i.tsv") | grep -c '^<')
  phrases=$(diff <(cut -f5 "$1/$i.tsv") <(cut -f5 "$2/$i.tsv") | grep -c '^<')
  echo "table $i: $rows questions, $times with a time, $days rows with other days, $phrases with another phrase"
  diff <(cut -f1-4 "$1/$i.tsv") <(cut -f1-4 "$2/$i.tsv") | head -6
  diff <(cut -f5 "$1/$i.tsv") <(cut -f5 "$2/$i.tsv") | head -4 | cat -v
done
