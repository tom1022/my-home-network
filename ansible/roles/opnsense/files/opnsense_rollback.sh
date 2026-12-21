#!/bin/sh
# 適用前の複写から OPNsense を戻す。予約の本体と restore.yml・P2 の戻しが同じものを使う。
# rc.reload_all は /etc/rc.conf.d/ のテンプレートを作り直さないため、宣言する 5 つを別に作り直す。
# Nut は os-nut が無い状態へ戻ったときは失敗するが、このスクリプトの終了状態は最後の比較で決まるので影響しない。
# cp はロックを取らず、Zenarmor が古い内容を読んだまま保存すると戻した内容を上書きするので、
# 65 秒 (Zenarmor の保存の 1 周期) 待ってから比べ、違えばやり直す。
D=/tmp/opnsense-iac-preapply
# 複写の時点で無かったファイルには <名前>.absent の目印が置いてある。stage が作ったそのファイルを消して元に戻す。
restore_file() {
	if [ -e "$D/$1.absent" ]; then
		rm -f "$2"
	elif [ -e "$D/$1" ]; then
		cp -p "$D/$1" "$2"
	fi
}
attempt=1
while [ "$attempt" -le 3 ]; do
	cp -p "$D/config.xml" /conf/config.xml
	install -m 0640 "$D/config.xml" "/conf/backup/config-$(date +%s).xml"
	restore_file rc.conf.local /etc/rc.conf.local
	restore_file loader.conf.local /boot/loader.conf.local
	restore_file mimugmail.conf /usr/local/etc/pkg/repos/mimugmail.conf
	/usr/local/etc/rc.reload_all
	for t in Tailscale NodeExporter Hostdiscovery Dnsmasq Nut; do
		/usr/local/sbin/configctl template reload "OPNsense/$t"
	done
	for v in tailscale node_exporter hostwatch dnsmasq nut; do
		/usr/local/sbin/configctl "$v" restart
	done
	sleep 65
	/usr/local/bin/php "$D/opnsense_sections_compare.php" "$D/config.xml" /conf/config.xml "$D/managed_sections.txt" && exit 0
	attempt=$((attempt + 1))
done
exit 1
