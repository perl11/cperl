#!/bin/bash
# usage: measure.sh <perltree> <outdir>
# builds OpWalk in <perltree>/ext/OpWalk and runs the measurement programs
set -e
T=$1; OUT=$2
SRC=${3:-/var/tmp/opcompress/ext/OpWalk}
mkdir -p "$OUT"
cd "$T"
if [ ! -d ext/OpWalk ]; then cp -r "$SRC" ext/OpWalk; fi
cd ext/OpWalk
../../miniperl -I../../lib Makefile.PL PERL_CORE=1 >/dev/null
make -s >/dev/null 2>&1 || make
cd "$T"
B="./perl -Ilib -Iext/OpWalk/blib/lib -Iext/OpWalk/blib/arch -MOpWalk"
# 1. perl -c mktables
OPWALK_CHECK=1 $B -c lib/unicore/mktables 2> "$OUT/mktables.walk" >/dev/null || true
# 2. Pod::Text over perlfunc.pod
$B -MPod::Text -e 'Pod::Text->new->parse_from_file("pod/perlfunc.pod", "/dev/null")' 2> "$OUT/podtext.walk" || true
# 3. module set
$B -MPOSIX -MData::Dumper -MStorable -MTest::More -MPod::Simple -e 0 2> "$OUT/modules.walk" || true
# 4. a slice of the core test suite, compile only
: > "$OUT/tests.walk"
for f in t/op/*.t; do
    OPWALK_CHECK=1 $B -It/lib -c "$f" 2>> "$OUT/tests.walk" >/dev/null || true
done
grep -h '^OPWALK' "$OUT/tests.walk" > "$OUT/tests.walk.tmp" && mv "$OUT/tests.walk.tmp" "$OUT/tests.walk"
for w in mktables podtext modules tests; do
    echo "== $w"; perl "$SRC/agg.pl" < "$OUT/$w.walk"
done > "$OUT/summary.txt"
cat "$OUT/summary.txt"
