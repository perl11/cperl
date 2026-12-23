#! perl

use Config;
use File::Basename qw(&basename &dirname);
use File::Spec;
use Cwd;

# List explicitly here the variables you want Configure to
# generate.  Metaconfig only looks for shell variables, so you
# have to mention them as if they were shell variables, not
# %Config entries.  Thus you write
#  $startperl
# to ensure Configure will look for $Config{startperl}.
# Wanted:  $archlibexp

# This forces PL files to create target in same directory as PL file.
# This is so that make depend always knows where to find PL derivatives.
my $origdir = cwd;
chdir dirname($0);
my $file = basename($0, '.PL');
$file .= '.com' if $^O eq 'VMS';

open OUT,">",$file or die "Can't create $file: $!";

print "Extracting $file (with variable substitutions)\n";

# In this section, perl variables will be expanded during extraction.
# You can use $Config{...} to use Configure variables.

print OUT <<"!GROK!THIS!";
$Config{startperl}
    eval 'exec $Config{perlpath} -S \$0 \${1+"\$@"}'
    if \$running_under_some_shell;
--\$running_under_some_shell;
!GROK!THIS!

# In the following, perl variables are not expanded during extraction.
print OUT <<'!NO!SUBS!';

# Version 1.01, Reini Urban

use strict;
use warnings;
use 5.006_000;

use Config;
use File::Basename qw(basename dirname);
use File::Path qw(mkpath);
use File::Spec;
use File::Temp qw(tempfile);
use Getopt::Long ();
use Pod::Usage;
our $VERSION = 1.01;
$| = 1;

our ($Options, @PerlccOpts, $Input, $Output);

sub opt {
    my $opt = shift;
    return exists($Options->{$opt}) && ($Options->{$opt} || 0);
}

sub vprint {
    print "$0: @_\n" if opt('v');
}

sub _die {
    print STDERR "$0: ", @_;
    exit(1);
}

sub version {
    require B::C::Flags;
    no warnings 'once';
    my $BC_VERSION = $B::C::Flags::VERSION . ($B::C::REVISION || '');
    return "buildcc $VERSION, B-C-${BC_VERSION} built for $Config{perlpath} $Config{archname}\n";
}

# The options -m, -l, --pccdir, -o, -n and -v are ours. -o and -v are also
# passed to perlcc, as all the others.
sub parse_argv {
    $Options = {};
    Getopt::Long::Configure(qw(no_ignore_case pass_through no_auto_abbrev));
    Getopt::Long::GetOptions( $Options,
        'm',            # compile the modules to shared libraries
        'l:s',          # local pccdir, default ~/.perl5/pcc
        'pccdir=s',     # same as -l=path
        'o=s',          # output executable
        'dryrun|n',     # only write the makefile, and print the commands
        'v:i',          # verbose
        'help|h',
        'version',
    ) or pod2usage( -verbose => 0, -exitval => 2 );
    if (opt('version')) {
        print version();
        exit(0);
    }
    pod2usage( -verbose => exists $Options->{v} ? 2 : 0, -exitval => 0 ) if opt('help');
    # -l app.pl
    if (defined $Options->{l} and !@ARGV and $Options->{l} =~ /\.(p[lm]|t)\z/) {
        push @ARGV, $Options->{l};
        $Options->{l} = '';
    }
    @PerlccOpts = @ARGV;
    return unless opt('m');
    $Input = pop @PerlccOpts;
    pod2usage( -verbose => 0, -exitval => 2, -message => "$0: No input file specified" )
        unless defined $Input;
    _die("Input file $Input was not found\n") unless -f $Input;
    _die("-m with the Bytecode backend is not supported, use perlcc -B\n")
        if grep { $_ eq '-B' } @PerlccOpts;
    $Output = $Options->{o};
    unless (defined $Output) {
        ($Output = $Input) =~ s/\.(p[lm]|t)\z//;
        $Output .= '.exe' if $^O =~ /^(MSWin32|cygwin|msys)$/;
        _die("Will not write the output on top of the input file $Input\n")
            if $Output eq $Input;
    }
}

# The root directory for the compiled modules, as in perlcc
sub pcc_dir {
    my $dir = opt('pccdir');
    if (!$dir and exists $Options->{l}) {
        $dir = $Options->{l};
        $dir =~ s/^=//;
        $dir = '~/.perl5/pcc' unless length $dir;
    }
    unless ($dir) {
        $dir = $Config{sitearch}."/pcc";
        eval { mkpath $dir; } unless -d $dir;
        $dir = '~/.perl5/pcc' unless -d $dir and -w $dir;
    }
    $dir =~ s{^~(?=/|\z)}{$ENV{HOME} || '.'}e;
    unless (-d $dir) {
        eval { mkpath $dir; };
        _die("Failed to mkdir $dir\n") unless -d $dir;
    }
    return $dir;
}

# The non-standard @INC directories for the perl and perlcc calls, i.e. the
# -I and use lib directories, and the modules the compiler uses by itself.
# Those are not compiled to shared libraries.
sub inc_dirs {
    my @dirs = grep { !ref $_ } @INC;
    my $probe = q(print "D\t$_\n" for @INC; unshift @INC, @ARGV;)
      . q( for (qw(O B::C B::CC)) { eval "require $_" } print "M\t$_\n" for keys %INC;);
    my (%std, %compiler);
    open my $pipe, "-|", $^X, "-e", $probe, @dirs or _die("Cannot run $^X: $!\n");
    while (<$pipe>) {
        chomp;
        my ($type, $val) = split /\t/;
        $type eq 'D' ? $std{$val}++ : $compiler{$val}++;
    }
    close $pipe;
    _die("Cannot load B::C\n") unless $compiler{'B/C.pm'};
    my %seen;
    return ([ grep { !$std{$_} and !$seen{$_}++ and -d $_ } @dirs ], \%compiler);
}

sub quote {
    my $s = shift;
    return $s unless $s =~ /[\s"'\$&|;<>()*?#\\]/;
    return '"'.$s.'"' if $^O eq 'MSWin32';
    $s =~ s/'/'\\''/g;
    return "'$s'";
}

# Compile the script with -c, and get its %INC and the XS modules.
sub find_deps {
    my @inc = @_;
    my ($fh, $out) = tempfile("pccXXXXX", SUFFIX => ".dep", TMPDIR => 1);
    close $fh;
    my $dump = sprintf(
        q(CHECK { if (open my $pccfh, '>', %s) {)
       .q( print $pccfh "INC\t$_\t$INC{$_}\n" for grep { defined $INC{$_} and !ref $INC{$_} } sort keys %%INC;)
       .q( no warnings; print $pccfh "XS\t$_\n" for @DynaLoader::dl_modules;)
       .q( close $pccfh } }), "'$out'");
    open my $in, "<", $Input or _die("Cannot read $Input: $!\n");
    my $src = do { local $/; <$in> };
    close $in;
    my @cmd = ($^X, (map { "-I$_" } @inc), "-c", "-");
    vprint "Calling @cmd < $Input";
    open my $pipe, "|-", @cmd or _die("Cannot run $^X: $!\n");
    print $pipe $dump, "\n#line 1 \"$Input\"\n", $src;
    close $pipe;
    my $status = $?;
    my (%inc, %xs);
    if (open my $dep, "<", $out) {
        while (<$dep>) {
            chomp;
            my ($type, $key, $val) = split /\t/;
            if ($type eq 'INC') { $inc{$key} = $val } else { $xs{$key} = 1 }
        }
        close $dep;
    }
    unlink $out;
    _die("$Input did not compile\n") if $status or !%inc;
    return (\%inc, \%xs);
}

# Which of the used modules are compiled to shared libraries:
# The pure-perl modules, which did not come with perl.
sub pcc_modules {
    my ($inc, $xs, $pccdir, $compiler) = @_;
    my @core = grep { defined $_ and length $_ } @Config{qw(privlibexp archlibexp)};
    my %mods;
    for my $key (sort keys %$inc) {
        next unless $key =~ /^[\w\/]+\.pm\z/ and !$compiler->{$key};
        my $file = $inc->{$key};
        next unless -f $file;
        (my $module = $key) =~ s/\.pm\z//;
        $module =~ s{/}{::}g;
        next if $xs->{$module};
        my $abs = File::Spec->rel2abs($file);
        next if grep { index($abs, "$_/") == 0 } @core, File::Spec->rel2abs($pccdir);
        # XS modules which were not loaded via DynaLoader
        my @parts = split /::/, $module;
        (my $auto = $abs) =~ s{\Q$key\E\z}{"auto/".join("/",@parts)."/$parts[-1].$Config{dlext}"}e;
        next if -e $auto;
        $mods{$module} = $file;
    }
    return \%mods;
}

sub write_makefile {
    my ($mak, $pccdir, $inc, $mods, @inc) = @_;
    my $perlcc = File::Spec->catfile(dirname($0), "perlcc");
    $perlcc = "perlcc" unless -f $perlcc;
    my $incs = join(" ", map { quote("-I$_") } @inc);
    # not for the modules
    my @modopts = grep { !/^-(r|e|c|S|-check|-testsuite|-staticxs|-static|-shared|-sharedxs)$/ } @PerlccOpts;
    my $v = exists $Options->{v} ? " -v".($Options->{v} || '') : "";
    my $modopts = join(" ", map { quote($_) } @modopts) . $v;
    my $appopts = join(" ", map { quote($_) } @PerlccOpts) . $v;
    my (@libs, $rules);
    $rules = '';
    for my $module (sort keys %$mods) {
        my @parts = split /::/, $module;
        my $lib  = "\$(PCCDIR)/auto/".join("/", @parts)."/$parts[-1].$Config{dlext}";
        my $stub = "\$(PCCDIR)/".join("/", @parts).".pm";
        push @libs, $lib;
        # A module which fails to compile or to load is compiled into the executable
        $rules .= "$lib: ".quote($mods->{$module})."\n"
          . "\t-\$(PERLCC) $modopts -m$module --pccdir \$(PCCDIR) ".quote($mods->{$module})."\n"
          . "\t-\$(PERL) -I\$(PCCDIR) \$(INCS) -e \"require $module\" || \$(RM) $lib $stub\n\n";
    }
    my @src = map { quote($inc->{$_}) } grep { -f $inc->{$_} } sort keys %$inc;
    open my $fh, ">", $mak or _die("Cannot write $mak: $!\n");
    print $fh "# $mak generated by buildcc $VERSION for $Input. Do not edit.\n",
      "PERL   = ", quote($^X), "\n",
      "INCS   = $incs\n",
      "PCCDIR = ", quote($pccdir), "\n",
      "PERLCC = \$(PERL) \$(INCS) ", quote($perlcc), "\n",
      "RM     = \$(PERL) -e \"unlink \@ARGV\"\n\n",
      "all: ", quote($Output), "\n\n",
      quote($Output), ": ", join(" ", quote($Input), @libs, @src), "\n",
      "\t\$(PERL) -I\$(PCCDIR) \$(INCS) ", quote($perlcc), " $appopts -o ", quote($Output), " ", quote($Input), "\n\n",
      $rules;
    close $fh;
}

sub main {
    parse_argv();
    my ($incdirs, $compiler) = inc_dirs();
    my @inc = @$incdirs;
    my $perlcc = File::Spec->catfile(dirname($0), "perlcc");
    $perlcc = "perlcc" unless -f $perlcc;
    unless (opt('m')) { # pass thru perlcc
        my @cmd = ($^X, (map { "-I$_" } @inc), $perlcc, @PerlccOpts);
        push @cmd, "-o", $Options->{o} if defined $Options->{o};
        push @cmd, "-v".($Options->{v} || '') if exists $Options->{v};
        push @cmd, "--dryrun" if opt('dryrun');
        vprint "Calling @cmd";
        my $rc = system(@cmd);
        exit($rc ? ($rc >> 8) || 1 : 0);
    }
    my $pccdir = pcc_dir();
    @inc = grep { File::Spec->rel2abs($_) ne File::Spec->rel2abs($pccdir) } @inc;
    my ($inc, $xs) = find_deps(@inc);
    my $mods = pcc_modules($inc, $xs, $pccdir, $compiler);
    vprint "modules: ".join(" ", sort keys %$mods);
    (my $mak = $Input) =~ s/\.(p[lm]|t)\z//;
    $mak .= ".mak";
    write_makefile($mak, $pccdir, $inc, $mods, @inc);
    my $make = $Config{make} || 'make';
    my @cmd = ($make, "-f", $mak);
    push @cmd, "-n" if opt('dryrun');
    vprint "Calling @cmd";
    my $rc = system(@cmd);
    exit($rc ? ($rc >> 8) || 1 : 0);
}

main();

__END__

=head1 NAME

buildcc - build an executable with shared modules from a perl script

=head1 SYNOPSIS

    buildcc -o hello hello.pl  # pass thru perlcc
    buildcc -m app.pl          # detects the dependencies of app.pl, writes them to app.mak,
                               # and compiles all into shared modules and app
    buildcc -l -m app.pl       # use the local ~/.perl5/pcc/ path
    buildcc -l=~/pcc -m app.pl # use the local ~/pcc/ path

=head1 DESCRIPTION

F<buildcc> is a C<perlcc -m> frontend to detect and maintain perlcc compiled
perl modules as compiled shared libraries.

With C<-m> it compiles the script with C<perl -c> to detect the used
modules, and creates a F<.mak> makefile for the script, with one rule for
every module and one for the executable. Then it calls C<make>, which
compiles only the new and changed modules with C<perlcc -m>, and at last
the script itself with C<perlcc>. The executable loads the compiled modules
from the F<pcc> directory at run-time, and needs to be relinked only when
the script or any of its modules changed.

Only pure-perl modules which did not come with perl are compiled to shared
libraries, i.e. not the modules in F<privlib> and F<archlib>, no XS
modules, and no modules which are used by the compiler itself. Those are
compiled into the executable or loaded at run-time, as without C<buildcc>.

A module which fails to compile with C<perlcc -m>, or which cannot be
loaded then, is removed from the F<pcc> directory and compiled into the
executable.

Use C<perl -Ilib buildcc> or C<PERL5LIB> to add perl include directories.

Without C<-m> all options are passed thru to perlcc verbatim.

=head1 OPTIONS

=over 4

=item -m

Create a F<.mak> for the module dependencies, compile the modules to shared
libraries, and create the target.

=item -l [path]

Use the given local path as root directory for the compiled shared modules.
Default: F<~/.perl5/pcc>

Without C<-l> and C<--pccdir> F<'sitearch'/pcc> is used if it is writable,
and F<~/.perl5/pcc> if not.

=item --pccdir path

Same as C<-l=path>

=item -o file

The name of the executable. Default: the name of the script without suffix.

=item -n|--dryrun

Only write the F<.mak> file and print the commands to be called.

=item -v

Be verbose. Also passed to perlcc.

=item --version

=item -h|--help

=back

All other options are passed to perlcc, for the modules and the script.
C<-r>, C<-e>, C<-c>, C<-S>, C<--check>, C<--testsuite> and the C<--static>
and C<--shared> options only for the script.

=head1 FILES

    script.mak                     the makefile
    <pccdir>/Mod/Name.pm           loads the shared library
    <pccdir>/auto/Mod/Name/Name.so the compiled module

=head1 SEE ALSO

L<perlcc>, L<B::C>

=cut

# Local Variables:
#   mode: cperl
#   cperl-indent-level: 4
#   fill-column: 100
# End:
# vim: expandtab shiftwidth=4:
!NO!SUBS!

close OUT or die "Can't close $file: $!";
chmod 0755, $file or die "Can't reset permissions for $file: $!\n";
exec("$Config{'eunicefix'} $file") if $Config{'eunicefix'} ne ':';
chdir $origdir;
