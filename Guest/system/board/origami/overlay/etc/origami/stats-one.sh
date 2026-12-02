#!/bin/sh
kb() { awk -v k="$1:" '$1 == k { print $2 }' /proc/meminfo; }
ksm() { cat "/sys/kernel/mm/ksm/$1" 2>/dev/null || echo 0; }
printf '{"totalKiB":%s,"availableKiB":%s,"ksmShared":%s,"ksmSharing":%s,"pageSize":%s}\n' \
    "$(kb MemTotal)" "$(kb MemAvailable)" "$(ksm pages_shared)" "$(ksm pages_sharing)" "$(getconf PAGESIZE 2>/dev/null || echo 4096)"
