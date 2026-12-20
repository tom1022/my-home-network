#!/bin/sh
# 適用前の複写から OPNsense を戻す。予約の本体と restore.yml・P2 の戻しが同じものを使う。
# rc.reload_all は /etc/rc.conf.d/ のテンプレートを作り直さないため、宣言する 4 つを別に作り直す。
# cp はロックを取らず、Zenarmor が古い内容を読んだまま保存すると戻した内容を上書きするので、
# 65 秒 (Zenarmor の保存の 1 周期) 待ってから比べ、違えばやり直す。
D=/tmp/opnsense-iac-preapply
attempt=1
while [ "$attempt" -le 3 ]; do
	cp -p "$D/config.xml" /conf/config.xml
	install -m 0640 "$D/config.xml" "/conf/backup/config-$(date +%s).xml"
	[ -e "$D/rc.conf.local" ] && cp -p "$D/rc.conf.local" /etc/rc.conf.local
	[ -e "$D/loader.conf.local" ] && cp -p "$D/loader.conf.local" /boot/loader.conf.local
	[ -e "$D/mimugmail.conf" ] && cp -p "$D/mimugmail.conf" /usr/local/etc/pkg/repos/mimugmail.conf
	/usr/local/etc/rc.reload_all
	for t in Tailscale NodeExporter Hostdiscovery Dnsmasq; do
		/usr/local/sbin/configctl template reload "OPNsense/$t"
	done
	for v in tailscale node_exporter hostwatch dnsmasq; do
		/usr/local/sbin/configctl "$v" restart
	done
	sleep 65
	/usr/local/bin/php "$D/opnsense_sections_compare.php" "$D/config.xml" /conf/config.xml "$D/managed_sections.txt" && exit 0
	attempt=$((attempt + 1))
done
exit 1
