#!perl
# Static COW strings [cperl #8]: SVf_IsCOW|SVppv_STATIC with SvLEN 0.
# The buffer is shared by all copies without any refcount, and is never
# written to nor freed. newSVpvn_static_ro() puts it into a read-only page
# where possible, so any write into it crashes.

use strict;
use warnings;

use Test::More;
use XS::APItest;

my @warnings;
$SIG{__WARN__} = sub { push @warnings, $_[0] };

note XS::APItest::static_ro_protected()
  ? "the static buffers are in read-only pages"
  : "the static buffers are not write protected";

my $str = "a static string, " x 4;
my $s   = XS::APItest::newSVpvn_static_ro($str);
my $addr = SvPVX_addr($s);

ok(SvIsCOW_static($s), 'new static COW string');
is($s, $str, 'with the value');

{
    my $c = $s;
    ok(SvIsCOW_static($c), 'a copy is a static COW');
    is(SvPVX_addr($c), $addr, 'which shares the buffer');
    my @a = ($c, $s);
    ok(SvIsCOW_static($a[0]) && SvIsCOW_static($a[1]),
       'list assignment copies');
    is(SvPVX_addr($a[1]), $addr, 'share the buffer');
    ok(!SvIsCOW(sv_mortalcopy($s)),
       'sv_setsv without PERL_CORE copies the string');
}

sub fresh { my $c = $s; $c }

my @mods = (
    [ 'append',          sub { $_[0] .= "end" },
                         $str . "end" ],
    [ 'repeat',          sub { $_[0] x= 2 },
                         $str x 2 ],
    [ 'substr lvalue',   sub { substr($_[0], 0, 1) = "A" },
                         "A" . substr($str, 1) ],
    [ 'substr ref',      sub { my $r = \substr($_[0], 2, 6); $$r = "STATIC" },
                         "a STATIC" . substr($str, 8) ],
    [ '4-arg substr',    sub { substr($_[0], 0, 2, "") },
                         substr($str, 2) ],
    [ 's///',            sub { $_[0] =~ s/static/dynamic/ },
                         "a dynamic" . substr($str, 8) ],
    [ 's///g in place',  sub { $_[0] =~ s/static/STATIC/g },
                         $str =~ s/static/STATIC/gr ],
    [ 's/^.//',          sub { $_[0] =~ s/^.// },
                         substr($str, 1) ],
    [ 's/// capture',    sub { $_[0] =~ s/(\w+)/\U$1/ },
                         "A" . substr($str, 1) ],
    [ 'tr///',           sub { $_[0] =~ tr/a-z/A-Z/ },
                         uc $str ],
    [ 'chop',            sub { chop $_[0] },
                         substr($str, 0, -1) ],
    [ 'vec',             sub { vec($_[0], 0, 8) = 65 },
                         "A" . substr($str, 1) ],
    [ 'reverse in place',sub { $_[0] = reverse $_[0] },
                         scalar reverse $str ],
    [ 'utf8::upgrade',   sub { utf8::upgrade($_[0]); $_[0] .= "\x{100}" },
                         $str . "\x{100}" ],
    [ 'read',            sub { open my $fh, '<', \"XY"; read($fh, $_[0], 2, 1) },
                         "aXY" ],
    [ 'assign',          sub { $_[0] = "other" },
                         "other" ],
    [ 'undef',           sub { undef $_[0]; $_[0] = 1 },
                         "1" ],
);
for my $m (@mods) {
    my ($name, $code, $want) = @$m;
    my $c = fresh();
    ok(SvIsCOW_static($c), "$name: fresh copy is a static COW");
    $code->($c);
    is($c, $want, "$name: modified the copy");
    ok(!SvIsCOW_static($c), "$name: the copy is no static COW anymore");
    isnt(SvPVX_addr($c), $addr, "$name: and has its own buffer");
    is($s, $str, "$name: the static string is unchanged");
}

{
    local $_ = $s;
    s/a/b/g;
    is($_, $str =~ s/a/b/gr, 's///g on a localized $_');
}

# hash keys: the static buffer is no shared HEK
{
    my %h;
    $h{$s} = 1;
    ok(exists $h{$str}, 'static COW as hash key');
    is($h{$s}, 1, 'static COW key lookup');
    my ($k) = keys %h;
    is($k, $str, 'key value');
    my %h2 = ($s => 2);
    is($h2{$str}, 2, 'hash list assignment');
}

# regex captures: the match string is a sv_setsv_cow copy
{
    my $c = $s;
    ok($c =~ /^(a static) (string)/, 'match on a static COW');
    is("$1|$2", 'a static|string', 'captures');
    $c .= "changed";
    is("$1|$2", 'a static|string', 'captures after the target changed');
    ok($s =~ /(static)/p, 'match the static source');
    is($1, 'static', 'capture');
    is(${^MATCH}, 'static', '${^MATCH}');
    is(${^POSTMATCH}, substr($str, 8), '${^POSTMATCH}');
}

# modifying the static source itself
{
    my $s2 = XS::APItest::newSVpvn_static_ro("another static string");
    my $a2 = SvPVX_addr($s2);
    my $c2 = $s2;
    $s2 .= "!";
    is($s2, "another static string!", 'append to the static source');
    ok(!SvIsCOW($s2), 'the source is no COW anymore');
    is($c2, "another static string", 'its copy is unchanged');
    is(SvPVX_addr($c2), $a2, 'and still shares the static buffer');
    undef $c2;
    $s2 = XS::APItest::newSVpvn_static_ro("\x{100}static");
    ok(utf8::is_utf8($s2), 'UTF-8 static string');
    my $c3 = $s2;
    is($c3, "\x{100}static", 'UTF-8 static copy');
    ok(SvIsCOW_static($c3), 'is a static COW');
    $c3 =~ s/static/dynamic/;
    is($c3, "\x{100}dynamic", 'UTF-8 modified copy');
    is($s2, "\x{100}static", 'UTF-8 static string unchanged');
}

# Devel::Peek shows the flag
SKIP: {
    skip "no Devel::Peek", 1 unless eval { require Devel::Peek; 1 };
    my $tmp = "cow_static_$$.tmp";
    my $c = $s;
    open my $olderr, '>&', \*STDERR or die "dup STDERR: $!";
    open STDERR, '>', $tmp or die "open $tmp: $!";
    Devel::Peek::Dump($c);
    open STDERR, '>&', $olderr or die "restore STDERR: $!";
    open my $fh, '<', $tmp or die "open $tmp: $!";
    my $dump = do { local $/; <$fh> };
    close $fh;
    unlink $tmp;
    like($dump, qr/FLAGS = 0x[0-9a-f]+ \((?:\w+,)*IsCOW,STATIC,.*\n.*LEN = 0\n/s,
         'Devel::Peek shows IsCOW,STATIC');
}

# sv_dup: a new thread shares the static buffer
SKIP: {
    require Config;
    skip "no threads", 3 unless $Config::Config{useithreads};
    require threads;
    my ($val, $a1, $ok) = threads->create({context => 'list'}, sub {
        my $c = $s;
        my $shared = SvIsCOW_static($c) && SvPVX_addr($c) == SvPVX_addr($s);
        $c .= "x";
        ("$s", SvPVX_addr($s), $shared && SvPVX_addr($c) != SvPVX_addr($s));
    })->join;
    is($val, $str, 'static COW in a thread');
    is($a1, $addr, 'the cloned static COW shares the buffer');
    ok($ok, 'copies in the thread share it, a modified one has its own');
}

is($s, $str, 'the static string is unchanged');
is(SvPVX_addr($s), $addr, 'and its buffer');
is("@warnings", "", 'no warnings');

done_testing;
