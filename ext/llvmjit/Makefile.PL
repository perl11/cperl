use strict;
use ExtUtils::MakeMaker;
use Config;

# Only built with -Dusellvmjit, see Configure and win32/FindExt.pm
my $llvm = $Config{llvm_config} || 'llvm-config';
my %llvm;
for my $opt (qw(includedir libdir bindir version ldflags libs system-libs)) {
    my $v = `$llvm --$opt`;
    die "$llvm --$opt failed\n" if $?;
    $v =~ s/\s+\z//;
    $llvm{$opt} = $v;
}
# the LLVM C headers need C99
my $std = $Config{gccversion} ? ' -std=gnu11' : '';

# The bitcode of the pp functions, to inline them. It needs the clang
# and llvm-link of this LLVM, older bitcode would also do.
my ($clang, $llvmlink) = map { "$llvm{bindir}/$_$Config{_exe}" }
                         qw(clang llvm-link);
my $bitcode = -x $clang && -x $llvmlink;
if ($bitcode) {
    my ($major) = $llvm{version} =~ /^(\d+)/;
    my ($cmajor) = `$clang --version` =~ /clang version (\d+)/;
    $bitcode = $cmajor && $cmajor <= $major;
}
print "$clang not found, the jit will not inline the pp functions\n"
    unless $bitcode;

WriteMakefile(
    NAME          => 'llvmjit',
    VERSION_FROM  => 'llvmjit.pm',
    ABSTRACT_FROM => 'llvmjit.pm',
    # not bench.pl
    PM            => { 'llvmjit.pm' => '$(INST_LIB)/llvmjit.pm' },
    INC           => "-I$llvm{includedir}",
    CCFLAGS       => "$Config{ccflags}$std",
    LIBS          => ["$llvm{ldflags} $llvm{libs} $llvm{'system-libs'}"],
    # libLLVM is often outside the default library path
    LDDLFLAGS     => "$Config{lddlflags} -Wl,-rpath,$llvm{libdir}",
    clean         => { FILES => 'pp_hot.bc pp.bc pp_type.bc' },
);

sub MY::postamble {
    return '' unless $bitcode;
    # the defines of perl and the options which change the semantics,
    # not the gcc options clang rejects, as -fpcc-struct-return or -flto=4
    my $ccflags = join " ", grep {
        /^-[DUI]/ || /^-m/
        || /^-f(?:wrapv|no-strict-aliasing|(?:un)?signed-char)$/
    } split " ", $Config{ccflags};
    # PIC, as the jitted code is far from the globals of perl
    my $flags = "-c -emit-llvm -O2 -g0 -w $ccflags $Config{cccdlflags}"
              . " -DPERL_CORE -I../..";
    my $bc = '$(INST_ARCHAUTODIR)$(DFSEP)pp.bc';
    return <<"EOT";
pure_all :: $bc

$bc : ../../pp_hot.c ../../pp.c ../../pp_type.c ../../perl.h ../../config.h \$(INST_ARCHAUTODIR)\$(DFSEP).exists
	$clang $flags ../../pp_hot.c -o pp_hot.bc
	$clang $flags ../../pp.c -o pp.bc
	$clang $flags ../../pp_type.c -o pp_type.bc
	$llvmlink pp_hot.bc pp.bc pp_type.bc -o $bc
EOT
}
