#! /usr/bin/env perl
# cperl #14: natively typed arrays, my int @a, with the native array ops
use strict;
use Config;
my @plan;
BEGIN {
  if ($ENV{PERL_CORE}) {
    unshift @INC, ('t', '../../lib');
  } else {
    unshift @INC, 't', "blib/arch", "blib/lib";
  }
  require TestBC;
  # skips MSWin32 in core, as c.t
  prepare_c_tests();

  $ENV{SKIP_SLOW_TESTS} = 1 if $Config{ccflags} =~ /-flto/;
  if (!$Config{usecperl} or $] < 5.032) {
    @plan = (skip_all => 'no native arrays');
  } elsif ($ENV{SKIP_SLOW_TESTS}) {
    @plan = (skip_all => 'SKIP_SLOW_TESTS');
  } else {
    @plan = (tests => 6);
  }
}
use Test::More @plan;

# arrays with values from BEGIN, the native element ops, shaped arrays,
# foreach copies, the in-place sort, the native pad arrays of subs
my $script = <<'EOF';
my int @a; my uint @u; my int @s[4]; my int @e;
my num @n;
BEGIN { @a = (5, -2, 3); @u = (4294967295, 2); $s[1] = 7; @n = (1.5, -0.25) }
my int $sum = 0;
for my int $i (0..$#a) { $sum += $a[$i] }
print "$sum ", scalar(@a), " $u[0] $u[1] @s $n[0] $n[1]\n";
for my int $i (0..9) { $a[$i] = $i * 2 }
$sum = 0;
for my int $x (@a) { $sum += $x }
$s[3] += 2; $s[0]++; $n[2] = $n[0] * 2; $u[1]--;
@a = sort { $a <=> $b } (reverse @a);
print "$sum $#a $a[0] $a[-1] @s $u[1] $n[2]\n";
sub f { my int @l; push @l, $_[0]; $l[0] + 1 }
print f(41), " ", f(1), " ", scalar(@e), "\n";
my $r = \@a; $$r[1] = 9; print "$a[1] ", ref($r), "\n";
our $g; BEGIN { my int @x = (7, 8); $g = \@x }
push @$g, "9.5"; print "@$g\n";
EOF
my $expected = '^6 3 4294967295 2 0 7 0 0 1.5 -0.25
90 9 0 18 1 7 0 2 1 3
42 2 0
9 ARRAY
7 8 9$';
$expected =~ s/\n/\\n/g;
$expected = qr/$expected/;

ctest(1, $expected, 'C', 'ccode14n', $script, 'C native arrays');
ctest(2, $expected, 'C,-O3', 'ccode14n', $script, 'C,-O3 native arrays');

# The Bytecode compiler: the av_native instruction converts the pushed
# boxed values. ByteLoader does not run code with lexical variables
# since 5.22 (multiconcat, the pads), see t/bytecode.t, so the output is
# only checked when a plain array works.
use B::Asmdata qw(%insn_data);
ok(exists $insn_data{av_native}, 'B::Asmdata av_native');
{
  my $X = $^X =~ m/\s/ ? qq{"$^X"} : $^X;
  my $Mblib = Mblib();
  my %src = (bcode14n => 'my int @a; my uint @s[3]; BEGIN { @a = (3, 4); $s[1] = 5 } print $a[1], $s[1], scalar(@s);',
             bcode14p => 'my @a; my @s; BEGIN { @a = (3, 4); @s = (0, 5, 0) } print $a[1], $s[1], scalar(@s);');
  for (keys %src) {
    open my $f, '>', "$_.pl"; print $f $src{$_}; close $f;
    system("$X $Mblib -MO=Bytecode,-o$_.plc $_.pl 2>/dev/null");
  }
  my $disassemble = $ENV{PERL_CORE} ? 'script/disassemble' : 'blib/script/disassemble';
  my $asm = `$X $Mblib $disassemble bcode14n.plc 2>&1`;
  like($asm, qr/av_pushx.*?av_pushx.*?av_native\s+4096\b.*?av_native\s+16384\b/s,
       'Bytecode av_native');
  my $out = `$X $Mblib -MByteLoader bcode14n.plc 2>&1`;
  is($?, 0, 'ByteLoader loads native arrays');
 SKIP: {
    my $plain = `$X $Mblib -MByteLoader bcode14p.plc 2>&1`;
    skip "ByteLoader runs no lexicals", 1 if $plain ne '453';
    is($out, '453', 'ByteLoader native arrays');
  }
  unlink map { ("$_.pl", "$_.plc") } keys %src;
}
