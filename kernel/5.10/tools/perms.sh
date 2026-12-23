#!/system/bin/sh
# replay the vendor init scripts' chmod/chown for nodes that modules created after boot
for f in /vendor/etc/init/hw/*.rc /vendor/etc/init/*.rc /system/etc/init/hw/init.rc; do
    grep -hE '^[[:space:]]+(chmod|chown) ' "$f"
done | while read -r cmd a b c; do
    case "$cmd" in
        chmod) [ -e "$b" ] && chmod "$a" "$b" 2>/dev/null ;;
        chown) if [ -n "$c" ]; then [ -e "$c" ] && chown "$a:$b" "$c" 2>/dev/null; else [ -e "$b" ] && chown "$a" "$b" 2>/dev/null; fi ;;
    esac
done
