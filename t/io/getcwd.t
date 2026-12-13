#!./perl -w

BEGIN {
    chdir 't' if -d 't';
    require "./test.pl";
    set_up_inc('../lib');
}

use Config;

$Config{d_getcwd}
  or plan skip_all => "no getcwd";

my $cwd = Internals::getcwd();
ok(!defined $cwd || $cwd ne "",
   "Internals::getcwd() returned a reasonable result");

if (defined $cwd) {
    ok(-d $cwd, "check a success result is a directory");
}

# [cperl #270] resolves symlinks, also with $ENV{PWD} pointing to it
SKIP: {
    skip "no symlinks", 1 unless $Config{d_symlink} && defined $cwd;
    my $dir = tempfile();
    my $sym = tempfile();
    mkdir $dir or skip "mkdir $dir: $!", 1;
    unless (symlink($dir, $sym) && chdir $sym) {
        rmdir $dir;
        skip "symlink $sym: $!", 1;
    }
    my $real = do {
        local $ENV{PWD} = "$cwd/$sym";
        Internals::getcwd();
    };
    chdir $cwd or die "chdir $cwd: $!";
    unlink $sym;
    rmdir $dir;
    is($real, "$cwd/$dir", "Internals::getcwd() resolves symlinks");
}

done_testing();
