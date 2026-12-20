<?php
// 使い方: opnsense_sections_compare.php <a.xml> <b.xml> <区分の一覧 (1 行 1 path)>
// 宣言する区分の中身が 2 つの config.xml で一致すれば 0、違えば 1 (違う path だけを出し、値は出さない)。
// 保存のたびに空白や並びの書式が変わりうるので、文字列ではなく木で比べる。

function canon(SimpleXMLElement $n): string
{
    $attrs = [];
    foreach ($n->attributes() as $k => $v) {
        $attrs[$k] = (string)$v;
    }
    ksort($attrs);
    $s = '<' . $n->getName() . json_encode($attrs) . '>' . trim((string)$n);
    foreach ($n->children() as $c) {
        $s .= canon($c);
    }
    return $s . '</>';
}

function section(string $file, string $path): string
{
    $x = simplexml_load_file($file);
    if ($x === false) {
        fwrite(STDERR, "cannot parse $file\n");
        exit(2);
    }
    $nodes = $x->xpath('/*/' . $path);
    if (!$nodes) {
        return '<missing>';
    }
    return implode('', array_map('canon', $nodes));
}

if ($argc !== 4) {
    fwrite(STDERR, "usage: $argv[0] a.xml b.xml sections\n");
    exit(2);
}
$paths = array_filter(array_map('trim', file($argv[3])));
$diff = [];
foreach ($paths as $p) {
    if (section($argv[1], $p) !== section($argv[2], $p)) {
        $diff[] = $p;
    }
}
if ($diff) {
    echo 'sections differ: ' . implode(', ', $diff) . "\n";
    exit(1);
}
exit(0);
