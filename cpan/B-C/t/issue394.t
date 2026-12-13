#! /usr/bin/env perl
# https://github.com/rurban/perl-compiler/issues/394
# Without C99 designated initializers only the first union member, a pointer,
# can be initialized statically. IVs wider than pointers (32bit -Duse64bitint)
# were truncated in the static sv_u and UNOP_AUX_item initializers.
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

  $ENV{SKIP_SLOW_TESTS} = 1 if $Config{ccflags} =~ /-flto/;
  $ENV{SKIP_SLOW_TESTS} = 1 if $^O =~ /MSWin32|cygwin/ and is_CI();

  if ($ENV{SKIP_SLOW_TESTS}) {
    @plan = (skip_all => 'SKIP_SLOW_TESTS, timeout on CI');
  } elsif ($Config{ivsize} < 8) {
    @plan = (skip_all => 'no 64-bit IV');
  } else {
    @plan = (tests => 2);
  }
}
use Test::More @plan;

my $script = <<'EOF';
my $i = 1099511627777; my $n = -1099511627778; my $u = 18446744073709551615;
my $big = 9223372036854775807; my $m = -5;
my @a = (4294967296, 4294967297, 7); my %h = (k => 'v');
print "$i $n $u $big $m $a[-1] $a[1] $h{k}\n";
EOF
my $expected = '^1099511627777 -1099511627778 18446744073709551615 9223372036854775807 -5 7 4294967297 v$';

ctest(1, $expected, 'C', 'ccode394i', $script, 'C99 initializers');
ctest(2, $expected, 'C,-fno-c99', 'ccode394i', $script, '#394 C89 initializers of wide IVs');
