#!/usr/local/bin/php
<?php

/*
 * 宣言の JSON (標準入力) と実機の config.xml を比べ、違う項目があるときだけ Config のロックを取って保存する。
 * 入力: {"system": {...}, "isc_dhcp_disabled_interfaces": [...]}
 * --check: ロック・保存・configd を一切呼ばず、項目ごとの差分だけを返す。
 *
 * write_config() や config.xml の直接の置き換えはロック・世代・イベントが抜けるので使わない。
 * save() は呼ぶたびに /conf/backup に世代を作るため、差分が無いときは呼ばない。
 */

require_once('legacy_bindings.inc');

use OPNsense\Core\Config;

/* config.xml 直下の区分 (それ以外は <system> の下) */
const ROOT_SECTIONS = ['dhcpd', 'OPNsense', 'ntpd'];
const TS_DEFAULT = 'https://controlplane.tailscale.com';

function out(array $r, int $code = 0): void
{
    echo json_encode($r, JSON_UNESCAPED_SLASHES) . PHP_EOL;
    exit($code);
}

/* 宣言を [パス配列 => 値 (文字列|null=要素なし|文字列の配列)] に平坦化する */
function flatten(array $system, array $isc): array
{
    $want = [];
    $scalar = function ($v) {
        if ($v === true) {
            return '1';
        }
        return ($v === false || $v === null) ? null : (string)$v;
    };
    foreach ($system as $k => $v) {
        if ($k === 'tailscale_login_server') {
            $want[] = [['OPNsense', 'tailscale', 'authentication', 'loginServer'], $scalar($v)];
        } elseif ($k === 'dnsserver') {
            $want[] = [['dnsserver'], array_map('strval', (array)$v)];
        } elseif (is_array($v)) {
            foreach ($v as $kk => $vv) {
                $want[] = [[$k, $k === 'webgui' && $kk === 'ssl_certref' ? 'ssl-certref' : $kk], $scalar($vv)];
            }
        } else {
            $want[] = [[$k], $scalar($v)];
        }
    }
    foreach ($isc as $if) {
        $want[] = [['dhcpd', $if, 'enable'], null];
    }
    return $want;
}

function find($root, array $path)
{
    $n = $root;
    foreach ($path as $p) {
        if (!isset($n->$p)) {
            return null;
        }
        $n = $n->$p;
    }
    return $n;
}

function actual($root, array $path)
{
    if ($path === ['dnsserver']) {
        $r = [];
        foreach ($root->system->dnsserver ?? [] as $d) {
            $r[] = (string)$d;
        }
        return $r;
    }
    $n = find(in_array($path[0], ROOT_SECTIONS, true) ? $root : $root->system, $path);
    if ($n === null) {
        return $path[count($path) - 1] === 'loginServer' ? TS_DEFAULT : null;
    }
    return (string)$n;
}

function diff($root, array $want): array
{
    $d = [];
    foreach ($want as [$path, $v]) {
        $a = actual($root, $path);
        if ($a !== $v) {
            $d[implode('/', $path)] = ['declared' => $v, 'actual' => $a];
        }
    }
    return $d;
}

function apply($root, array $want, array $diff): void
{
    foreach ($want as [$path, $v]) {
        if (!isset($diff[implode('/', $path)])) {
            continue;
        }
        $base = in_array($path[0], ROOT_SECTIONS, true) ? $root : $root->system;
        $leaf = array_pop($path);
        if ($path === [] && $leaf === 'dnsserver') {
            unset($base->dnsserver);
            foreach ($v as $s) {
                $base->addChild('dnsserver', htmlspecialchars($s));
            }
            continue;
        }
        $parent = $base;
        foreach ($path as $p) {
            $parent = isset($parent->$p) ? $parent->$p : $parent->addChild($p);
        }
        if ($v === null) {
            unset($parent->$leaf);
        } elseif (isset($parent->$leaf)) {
            $parent->$leaf = $v;
        } else {
            $parent->addChild($leaf, htmlspecialchars($v));
        }
    }
}

/* 差分のあった区分 → 後続処理 (Web UI が保存後に呼ぶものに合わせる)。deferred は呼び出し側が切り離して起動する */
function plan(array $diff): array
{
    $g = [];
    foreach (array_keys($diff) as $k) {
        $h = explode('/', $k)[0];
        if (in_array($h, ['hostname', 'domain', 'dnsserver', 'dnsallowoverride', 'timezone'])) {
            $g['general'] = true;
        } elseif (in_array($h, ['timeservers', 'ntpd'])) {
            $g['ntp'] = true;
        } elseif (in_array($h, ['webgui', 'ssh', 'primaryconsole', 'serialspeed'])) {
            $g['admin'] = true;
            if ($h === 'webgui') {
                $g['webgui'] = true;
            }
        } elseif ($h === 'dhcpd') {
            $g['dhcpd'] = true;
        } else {
            $g['tailscale'] = true;
        }
    }
    $now = [];
    $deferred = [];
    if (isset($g['general'])) {
        array_push($now, 'service restart timezone', 'service restart hostname', 'dns reload',
            'plugins configure dns', 'plugins configure dhcp', 'filter reload');
    }
    if (isset($g['admin'])) {
        array_push($now, 'filter reload', 'service restart login', 'dns reload',
            'plugins configure dns', 'plugins configure dhcp');
        $deferred[] = 'openssh restart';
        if (isset($g['webgui'])) {
            $deferred[] = 'webgui restart 3';
        }
    }
    if (isset($g['ntp'])) {
        $now[] = 'service restart ntpd';
    }
    // dhcpd が全インタフェースで無効だと dhcpd サービスが登録されず、`dhcpd restart` は何もしない (停止もしない)。
    // `plugins configure dhcp` は無効のとき pid ファイルで dhcpd を止める。
    if (isset($g['dhcpd'])) {
        $now[] = 'plugins configure dhcp';
    }
    return [array_keys($g), array_values(array_unique($now)), $deferred];
}

$check = in_array('--check', $argv, true);
$in = json_decode(file_get_contents('php://stdin'), true);
if (!is_array($in)) {
    out(['changed' => false, 'failed' => true, 'message' => 'stdin is not valid JSON'], 1);
}
$want = flatten($in['system'] ?? [], $in['isc_dhcp_disabled_interfaces'] ?? []);

$cfg = Config::getInstance();
$d = diff($cfg->object(), $want);
if ($check || !$d) {
    out(['changed' => $check ? (bool)$d : false, 'check' => $check, 'diff' => (object)$d]);
}

$cfg->lock();
$d = diff($cfg->object(), $want);
if (!$d) {
    $cfg->unlock();
    out(['changed' => false, 'check' => false, 'diff' => new stdClass()]);
}
apply($cfg->object(), $want, $d);
$cfg->save();
$cfg->unlock();

[$groups, $now, $deferred] = plan($d);
$ran = [];
foreach ($now as $c) {
    $o = [];
    exec('/usr/local/sbin/configctl ' . $c . ' 2>&1', $o, $rc);
    $o = trim(implode("\n", $o));
    $ran[$c] = $o;
    if ($rc !== 0 || preg_match('/Action not allowed or missing|Execute error/', $o)) {
        out(['changed' => true, 'failed' => true, 'message' => "configctl $c failed", 'output' => $o, 'diff' => $d], 1);
    }
}

/* 保存後に別のプロセス (Zenarmor 等) が古い内容で書き戻していないかを読み直して確かめる */
$cfg->forceReload();
$rest = diff($cfg->object(), $want);
if ($rest) {
    out(['changed' => true, 'failed' => true, 'message' => 'config.xml does not match the declaration after save', 'remaining' => $rest, 'diff' => $d], 1);
}
out(['changed' => true, 'check' => false, 'diff' => $d, 'groups' => $groups, 'ran' => array_keys($ran), 'deferred' => $deferred]);
