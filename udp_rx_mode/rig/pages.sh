#!/bin/bash
# pages.sh <set <mode>|restore|show>   (runs on the SUT)
# Page backing for a run. Records the host's own values in
# /tmp/kambench/pages.before on the first set; restore puts them back.
#   4k    THP never (anonymous and shmem), no hugetlb pool: nothing gets huge pages
#   thp   THP madvise + shmem advise, no pool: memory that asks for huge pages
#         (the allocator's arenas, MADV_HUGEPAGE) gets them
#   huge  THP never, a hugetlb pool of HUGE_PAGES 2 MB pages: the allocator's arenas take
#         them (MAP_HUGETLB)
set -u
D=/tmp/kambench; mkdir -p $D; B=$D/pages.before
T=/sys/kernel/mm/transparent_hugepage
HUGE_PAGES=${HUGE_PAGES:-2560}
cur(){ echo "enabled=$(sed 's/.*\[\(.*\)\].*/\1/' $T/enabled) shmem=$(sed 's/.*\[\(.*\)\].*/\1/' $T/shmem_enabled) nr_hugepages=$(cat /proc/sys/vm/nr_hugepages) overcommit=$(cat /proc/sys/vm/nr_overcommit_hugepages) free=$(awk '/HugePages_Free/{print $2}' /proc/meminfo)"; }
pool(){
  want=$1
  sysctl -q -w vm.nr_overcommit_hugepages=0
  sysctl -q -w vm.nr_hugepages=$want
  got=$(cat /proc/sys/vm/nr_hugepages)
  if [ "$got" -lt "$want" ]; then
    sync; echo 3 > /proc/sys/vm/drop_caches; echo 1 > /proc/sys/vm/compact_memory; sleep 2
    sysctl -q -w vm.nr_hugepages=$want
  fi
}
case "$1" in
set)
  if [ ! -f $B ]; then
    { echo "enabled $(sed 's/.*\[\(.*\)\].*/\1/' $T/enabled)"
      echo "shmem_enabled $(sed 's/.*\[\(.*\)\].*/\1/' $T/shmem_enabled)"
      echo "nr_hugepages $(cat /proc/sys/vm/nr_hugepages)"
      echo "nr_overcommit_hugepages $(cat /proc/sys/vm/nr_overcommit_hugepages)"
    } > $B
  fi
  case "$2" in
    4k)   echo never > $T/enabled; echo never > $T/shmem_enabled; pool 0 ;;
    thp)  echo madvise > $T/enabled; echo advise > $T/shmem_enabled; pool 0 ;;
    huge) echo never > $T/enabled; echo never > $T/shmem_enabled; pool $HUGE_PAGES ;;
    *) echo "unknown mode $2"; exit 1 ;;
  esac
  echo "pages $2: $(cur)"
  ;;
restore)
  [ -f $B ] || { echo "no $B - nothing to restore"; exit 0; }
  while read -r k v; do
    case $k in
      enabled) echo $v > $T/enabled ;;
      shmem_enabled) echo $v > $T/shmem_enabled ;;
      nr_hugepages) pool $v ;;
      nr_overcommit_hugepages) sysctl -q -w vm.nr_overcommit_hugepages=$v ;;
    esac
  done < $B
  mv $B $B.restored.$(date +%s)
  echo "pages restored: $(cur)"
  ;;
show) echo "pages now: $(cur)" ;;
esac
