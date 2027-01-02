package llvmjit;
our $VERSION = '0.01c';
$VERSION =~ s/c$//;

require XSLoader;
XSLoader::load('llvmjit', $VERSION);

# PERL_JIT_INLINE=N inlines the pp functions with up to N instructions
if (my $max = $ENV{PERL_JIT_INLINE}) {
    $max = 100 if $max !~ /^\d+$/ or $max == 1;
    for (@INC) {
        next if ref;
        if (-f "$_/auto/llvmjit/pp.bc") {
            _bitcode("$_/auto/llvmjit/pp.bc", $max);
            last;
        }
    }
}

# PERL_JIT_CACHE=1 caches the code in .jitcache next to the sources,
# PERL_JIT_CACHE=dir in dir
if (my $dir = $ENV{PERL_JIT_CACHE}) {
    _cache($dir eq '1' ? '' : $dir);
}

1;
__END__

=head1 NAME

llvmjit - the LLVM jit for perl -j

=head1 SYNOPSIS

    export PERL_JIT=llvm    # on x86-64, where -j is the bbv jit
    perl -j script.pl       # compile the subs on their first call
    perl -j10 script.pl     # compile the subs after 10 calls
    PERL5OPT=-j make test   # run everything jitted
    PERL_JIT_INLINE=1 perl -j script.pl  # inline the small pp functions
    PERL_JIT_CACHE=1 perl -j script.pl   # cache the code in .jitcache/

=head1 DESCRIPTION

With a perl configured with C<-Dusellvmjit>, the switch C<-j[N]>
compiles the main program before it runs, and the subroutines after I<N>
calls, by default on their first call, with the LLVM ORC jit in this
module, see L<perlrun/"-j[b][number]">. It is loaded by the first compile.
The jit is on without the switch too; C<-j0> and C<PERL_JIT=0> turn it
off.
On x86-64 perl uses the basic block versioning jit L<jit>
instead, and this jit only with C<PERL_JIT=llvm> in the environment.
A loop iteration counts as 1/16 call, so a sub called once with a hot
loop is compiled too, and continues jitted at the next iteration.

The jitted code calls the same functions for each op as the
interpreter, but without the dispatch of the run loop, and branches
directly to the next op, so it does not change the behaviour. The ops
run by nested run loops, sort blocks and regex code blocks, are compiled
with their sub. The code is freed with the sub.

The run loop enters the jitted code at the start of a sub, after a call
returned, and at the loop heads and loop exits. Recursive calls and the
returns from them stay in the jitted code. Other ops, as the targets of
goto or of a die caught by eval, run in the interpreter up to the next
entry.

Loading this module with C<use jit;> with C<-j0> has no effect.

libLLVM is only loaded as dependency of this module, when this jit is
used, so it does not interpose the symbols of other extensions.

On a C<-DDEBUGGING> perl C<-Dk> traces the compiled subroutines and
C<-Dkv> dumps their LLVM IR.

This is a cperl extension.

=head2 Inlining

If clang of the same LLVM was found, F<auto/llvmjit/pp.bc> holds the LLVM
bitcode of F<pp_hot.c>, F<pp.c> and F<pp_type.c>, with the typed and
native ops. With C<PERL_JIT_INLINE=1> in the
environment the jit calls the pp functions with up to 100 LLVM
instructions by name and LLVM inlines them, with C<PERL_JIT_INLINE=N>
the ones with up to I<N> instructions. The others are called as without
inlining. Loading the bitcode and compiling the bigger code take time,
so it is not the default.

=head2 The code cache

With C<PERL_JIT_CACHE=1> the jit saves the code of each compiled
optree of a file as an object file in the directory F<.jitcache> next to
the file, with C<PERL_JIT_CACHE=I<dir>> in I<dir>, and the next runs
load it instead of compiling the optree again. This saves the compile
time, most of the warm-up with C<PERL_JIT_INLINE>.

So one warm-up run dumps the prejitted code, and the later runs only
load and link it, without live jitting, and start faster:

    PERL_JIT_CACHE=1 PERL_JIT_INLINE=1 perl -j s.pl  # warm-up, dumps
    PERL_JIT_CACHE=1 PERL_JIT_INLINE=1 perl -j s.pl  # loads the code

Only the subs and loops which were compiled in the warm-up run are
cached: run it with the same switches and a representative input. The
others are still jitted live, and cached then.

The file name is the name of the source file with a hash of the perl,
the jit, LLVM, the CPU, the inlining, and of the ops of the optree, so a
changed source or perl compiles and caches new code. Old files are not
removed. Optrees without a source file, C<-e> and string evals, and with
ops of an extension without a pp function symbol are not cached.

The live code embeds the addresses of the ops and of perl's functions as
constants. The cached code refers to them as relocations, resolved to
the same immediates by the linker when loaded, so it is as fast,
besides the jumps to the entries, which are chains of compares instead
of a switch.

Only directories and files owned by the user and not writable by others
are used: the cached files are loaded as code.

=head2 Performance

The jit removes the dispatch of the run loop, the indirect call per op,
but not the work of the ops, which still handle all types of values. On
current CPUs, which predict the indirect calls of the run loop well,
this does not make perl faster. The inlined pp functions are not
specialized either, only the call is saved. A faster jit would need to
specialize the ops on the types of their values, as the tracing jit of
cperl #220.

Measured with F<ext/jit/bench.pl>, the median of 5 runs, with an
optimized perl (C<-O2>, LTO, without C<-DDEBUGGING>), gcc 16 and LLVM
22 on an AMD Ryzen 5 PRO 3350G. Warmed up, the cpu time in ms of a call
of the benchmark after a first call, which compiled it:

    benchmark  perl  perl -j  PERL_JIT_INLINE=1  PERL_JIT_INLINE=400
    concat       97       94                103                  103
    fib          39       39                 38                   41
    hash        167      175                175                  182
    loop        162      162                177                  183
    method      150      161                158                  171
    regex       135      136                141                  141
    sort        132      112                109                  124

The warm-up, the ms of the first call more than a warm call, mostly
compiling:

    benchmark  perl -j  PERL_JIT_INLINE=1  PERL_JIT_INLINE=400
    concat           6                 55                   95
    fib              7                 62                  161
    hash             2                  7                  108
    loop             5                 50                  147
    method           9                 45                  112
    regex            2                 43                   67
    sort             7                 29                  154

Cold, the cpu time in seconds of a process with one call, with the
start-up, loading libLLVM (0.02s) and the bitcode, and compiling:

    benchmark  perl  perl -j  PERL_JIT_INLINE=1  PERL_JIT_INLINE=400
    concat     0.11     0.14               0.29                 0.50
    fib        0.04     0.06               0.20                 0.47
    hash       0.17     0.19               0.28                 0.50
    loop       0.16     0.19               0.31                 0.54
    method     0.16     0.19               0.35                 0.67
    regex      0.14     0.15               0.28                 0.43
    sort       0.16     0.16               0.27                 0.65
    startup    0.00     0.02               0.09                 0.17

Warm, only the sort block, run by a nested run loop for each
comparison, is faster with the jit, by 15%; the others differ by up to
7% either way, about the noise of these measurements. The inlined pp
functions, compiled by clang and reoptimized by the jit, are not faster
than the ones of the gcc and LTO optimized perl, besides sort, and cost
much more compile time.

The tables above are from before the folding of the constant op fields
and the code cache. Counted with the hardware counters, the
instructions of a warm call in millions, of the inlined (C<PERL_JIT_INLINE=100>)
live and cached code (C<PERL_JIT_CACHE>), and of the first, cold run
with the start-up and compiling, or loading the cache:

    benchmark  perl  -j live  -j cached  first: perl  live  cached
    concat      895     839       868           1791  2478    1772
    fib         330     309       306            662  1391     648
    loop       1566    1439      1491           3134  3615    3018
    loop int    981     811       813           1964  2423    1662

C<loop int> is the loop with native C<int> lexicals. The cached code is
within 4% of the live code, and the cold run with the cache is faster
than the interpreter.

=head2 With types::infer

Since C<-j> runs L<types::infer> for all code first, the jit compiles
the native ops where the inferer proves the types of the lexicals.
Compared to the jit without it (C<old>), both built with C<-O2>, LTO,
without threads and C<-DDEBUGGING>, gcc 16 and LLVM 23 on the same CPU,
the median of 9 runs of F<bench.pl>, warm, ms per call. C<intloop> is
an integer C<while> loop, C<sieve> uses a native int array, C<collatz>
gets no native ops, as C<3*$n+1> may overflow:

    benchmark  old -j  new -j  PERL_JIT_INFER=0  infer, no -j
    collatz      1126    1152              1158          1198
    intloop       273     233               238           224
    sieve          43      32                43            31
    hash          177     180               183           182
    method        181     181               182           175

    benchmark  old INLINE=400  new INLINE=400
    collatz               824             775
    intloop               148             136
    sieve                  36              16
    hash                  178             197
    method                172             179

C<sieve> is 26% faster with C<-j>, 56% with inlining; most of the gain
is from the native ops, also without the jit (C<infer, no -j>). The
other benchmarks of F<bench.pl> (C<fib>, C<regex>, C<sort>, C<concat>,
C<loop>, C<nbody>) get no native ops and differ only by noise. Cold,
loading L<types::infer> costs no measurable start-up time, C<-j> stays
at 0.03s.

=cut
