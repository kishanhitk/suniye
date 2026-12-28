#!/bin/bash
# run.sh <program> <folder>: reads the questions with five clocks and writes one table for each.
program=$1; out=$2; mkdir -p "$out"
CLOCK=1 TODAY=2026-02-02 WEEK=monday ZONE=Asia/Kolkata "$program" questions.txt > "$out/1.tsv" &
CLOCK=1 TODAY=2027-01-15 WEEK=sunday ZONE=America/New_York "$program" questions.txt > "$out/2.tsv" &
CLOCK=1 TODAY=2026-11-01 WEEK=monday ZONE=Europe/Berlin "$program" questions.txt > "$out/3.tsv" &
CLOCK=1 TODAY=2026-04-12 WEEK=sunday ZONE=America/Havana "$program" questions.txt > "$out/4.tsv" &
CLOCK=1 TODAY=2026-02-02 WEEK=monday ZONE=Asia/Kolkata "$program" random.txt > "$out/5.tsv" &
wait
