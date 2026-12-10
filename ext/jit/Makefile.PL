use strict;
use ExtUtils::MakeMaker;
use Config;

# Only built with -Dusellvmjit, see Configure and win32/FindExt.pm
my $llvm = $Config{llvm_config} || 'llvm-config';
my %llvm;
for my $opt (qw(includedir libdir ldflags libs system-libs)) {
    my $v = `$llvm --$opt`;
    die "$llvm --$opt failed\n" if $?;
    $v =~ s/\s+\z//;
    $llvm{$opt} = $v;
}
# the LLVM C headers need C99
my $std = $Config{gccversion} ? ' -std=gnu11' : '';

WriteMakefile(
    NAME          => 'jit',
    VERSION_FROM  => 'jit.pm',
    ABSTRACT_FROM => 'jit.pm',
    INC           => "-I$llvm{includedir}",
    CCFLAGS       => "$Config{ccflags}$std",
    LIBS          => ["$llvm{ldflags} $llvm{libs} $llvm{'system-libs'}"],
    # libLLVM is often outside the default library path
    LDDLFLAGS     => "$Config{lddlflags} -Wl,-rpath,$llvm{libdir}",
);
