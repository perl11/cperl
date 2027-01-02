#!./perl

# The jit backend: with -j the subs are compiled and behave the same.
# See t/run/switchj.t for the -j switch.

use strict;
use Config;
use Test::More;

plan skip_all => "no -Dusellvmjit" unless $Config{usellvmjit};
# on x86-64 perl -j uses the bbv jit, see jit
$ENV{PERL_JIT} = 'llvm';

require llvmjit;
ok(defined $llvmjit::VERSION, "llvmjit loads without -j");

my $perl = $^X;
my @inc = map { "-I$_" } @INC;
sub run_j {
    my ($sw, $prog) = @_;
    return scalar `"$perl" @inc $sw -e '$prog' 2>&1`;
}

is(run_j('-j', 'print exists $INC{q(llvmjit.pm)} ? 1 : 0'), "1",
   "-j loads llvmjit.pm");
is(run_j('-j0', 'print exists $INC{q(llvmjit.pm)} ? 1 : 0'), "0",
   "no llvmjit.pm with -j0");
is(run_j('-j', 'sub f { my $n = shift; $n < 2 ? $n : f($n-1) + f($n-2) } print f(20)'),
   "6765", "recursive sub jitted");
is(run_j('-j', 'use Compress::Raw::Zlib; print Compress::Raw::Zlib::zlib_version() eq Compress::Raw::Zlib::ZLIB_VERSION() ? 1 : 0'),
   "1", "libLLVM's libz does not interpose the zlib of Compress::Raw::Zlib");

# the code cache: the second run loads the code of the first
{
    require File::Temp;
    my $dir = File::Temp::tempdir(CLEANUP => 1);
    chmod 0700, $dir;
    my $cache = "$dir/cache";
    my $script = "$dir/c.pl";
    open my $fh, '>', $script or die "$script: $!";
    print $fh <<'EOS';
no inline;
sub fib { my $n = shift; $n < 2 ? $n : fib($n-1) + fib($n-2) }
my $s = 0; for my $i (1..10000) { $s += $i * 2; $s %= 1000003 }
my @a = sort { $b <=> $a } 1..100;
print fib(15), " $s $a[0]\n";
EOS
    close $fh;
    for my $inline (0, 1) {
        local $ENV{PERL_JIT_CACHE} = $cache;
        local $ENV{PERL_JIT_INLINE} = $inline;
        my $want = "610 9700 100\n";
        is(scalar `"$perl" @inc -j "$script" 2>&1`, $want,
           "PERL_JIT_INLINE=$inline: first run, compiled");
        my @files = sort glob "$cache/c.pl.*.o";
        ok(@files >= 2, "the code of the main program and of fib cached")
            or diag "files: @files";
        my @mtime = map { (stat)[9] . (stat _)[1] } @files;
        is(scalar `"$perl" @inc -j "$script" 2>&1`, $want,
           "PERL_JIT_INLINE=$inline: second run, loaded");
        is_deeply([sort glob "$cache/c.pl.*.o"], \@files, "no new files");
        is_deeply([map { (stat)[9] . (stat _)[1] } @files], \@mtime,
                  "the cached files are not rewritten");
        unlink @files;
    }
    chmod 0777, $cache;
    local $ENV{PERL_JIT_CACHE} = $cache;
    is(scalar `"$perl" @inc -j "$script" 2>&1`, "610 9700 100\n",
       "a cache dir writable by others is ignored");
    is_deeply([glob "$cache/c.pl.*.o"], [], "nothing cached there");
}

done_testing;
