#!/system/bin/sh
# List the init scripts' chmod/chown as "<command> <mode or owner> <path>", to replay for nodes that
# modules create after init ran them: every section, or those whose "on" line matches $1
awk -v on="${1:-.}" '$1 == "on" { p = $0 ~ on } p && $1 ~ /^ch(mod|own)$/ { print $1, $2 (NF > 3 ? ":" $3 : ""), $NF }' \
    /vendor/etc/init/hw/init*.rc /vendor/etc/init/*.rc /system/etc/init/hw/init.rc
