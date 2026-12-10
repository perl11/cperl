#!./perl

# The jit backend: with -j the subs are compiled and behave the same.
# See t/run/switchj.t for the -j switch.

use strict;
use Config;
use Test::More;

plan skip_all => "no -Dusellvmjit" unless $Config{usellvmjit};

require jit;
ok(defined $jit::VERSION, "jit loads without -j");

my $perl = $^X;
my @inc = map { "-I$_" } @INC;
sub run_j {
    my ($sw, $prog) = @_;
    return scalar `"$perl" @inc $sw -e '$prog' 2>&1`;
}

is(run_j('-j', 'print exists $INC{q(jit.pm)} ? 1 : 0'), "1",
   "-j loads jit.pm");
is(run_j('', 'print exists $INC{q(jit.pm)} ? 1 : 0'), "0",
   "no jit.pm without -j");
is(run_j('-j', 'sub f { my $n = shift; $n < 2 ? $n : f($n-1) + f($n-2) } print f(20)'),
   "6765", "recursive sub jitted");
is(run_j('-j', 'use Compress::Raw::Zlib; print Compress::Raw::Zlib::zlib_version() eq Compress::Raw::Zlib::ZLIB_VERSION() ? 1 : 0'),
   "1", "libLLVM's libz does not interpose the zlib of Compress::Raw::Zlib");

done_testing;
