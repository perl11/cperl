#!./perl
# types::infer with two programs of the Computer Language Benchmarks
# Game: the same output with and without the pragma. Their lexicals are
# file scoped and used by the subs, so not much is typed there.

use strict;
use warnings;
use Test::More;
BEGIN { require './t/common.pl' }

for my $bench ([ 't/nbody.pl', 200 ], [ 't/spectral-norm.pl', 20 ]) {
    my ($file, $n) = @$bench;
    my $got = same_script("$file $n", $file, $n);
    like($got, qr/\A-?\d+\.\d{9}\n(?:-?\d+\.\d{9}\n)?exit 0\n\z/,
         "$file $n: output");
    # float only changes how integral floats are printed
    is(run_script("$file $n", '-Mtypes::infer=float'), $got,
       "$file $n: with float");
}

done_testing;
