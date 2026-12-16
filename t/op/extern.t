#!./perl -w
# test parsing, attribute handling of the core ffi.
# partially even calling it, but most of the functionality
# is tested in F<lib/ffi.t>.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl();
}

use Config;
use B ();
skip_all "no ffilib" if !$Config{useffi};
plan(tests => 68);

no warnings 'redefine';

sub has_sym { # 2
  my $cv = B::svref_2object(shift);
  my $flags = $cv->CvFLAGS;
  ok (($flags & B::CVf_EXTERN) && ($flags & B::CVf_ISXSUB),
      "CVf_EXTERN|CVf_ISXSUB ".sprintf("%x", $flags));
  ok ($cv->XFFI && $cv->FFILIB, "has CvXFFI sym ".$cv->XFFI.
                                " and CvFFLIB cif ".$cv->FFILIB);
}

sub check_labs_fields { # 3
  my $decl = shift;
  eval $decl;
  ok(!$@, "no errors $decl");
  has_sym(\&labs);
  undef *labs;
}

sub check_labs { # 4
  my $msg = shift;
  ok(!$@, "no errors $@");
  has_sym(\&labs);
  is(labs(-1), 1, $msg);
}
sub check_abs { # 4
  my $msg = shift;
  ok(!$@, "no errors $@");
  has_sym(\&abs);
  is(abs(-1), 1, $msg);
}

extern sub ffilabs() :symbol("labs");
has_sym(\&ffilabs);

eval 'extern sub labs() :int :symbol("abs");';
note 'extern sub labs() :int :symbol("abs");';
# CvFFILIB handle mixup. both do exist. labs is already defined here, with
# its CvFFILIB pointing to its ffi_cif.
has_sym(\&labs);

# different code-path than extern above. was broken
sub llabs() :native :symbol("labs") :int;
has_sym(\&llabs); # possible name mixup. both do exist

sub abs(int $i) :native :int;
check_abs("abs :native");

# non coretype, see F<lib/ffi.t> for all types
BEGIN { %long::; %ulong::; }
extern sub labs(long $i) :ulong;
check_labs("extern labs :ulong");
undef *ulong;
undef *long;

# equivalence of XFFI syms: abs
TODO: {
    local $TODO = "Windows abs vs :symbol(abs)" if $^O =~ /^(MSWin32|msys)/;

    extern sub abs(int $i) :int;
    #note 'extern sub abs(int $i) :int;';
    my $ori  = B::svref_2object(\&abs);
    my $xsym = B::svref_2object(\&labs);
    ok ((ref $ori->XFFI eq ref $xsym->XFFI) &&
        (${$ori->XFFI} == ${$xsym->XFFI}), "same CvXFFI sym") # 19
      or note $ori->XFFI, $xsym->XFFI;
    undef *labs;

    # equivalence of XFFI syms: labs
    $ori  = B::svref_2object(\&ffilabs);
    $xsym = B::svref_2object(\&llabs);
    ok ((ref $ori->XFFI eq ref $xsym->XFFI) &&
        (${$ori->XFFI} == ${$xsym->XFFI}), "same CvXFFI sym") # 20
      or note $ori->XFFI, $xsym->XFFI;
    undef *llabs;
}

# now call it with valid sigs and types
check_abs("extern labs");

eval 'sub abs(int $i) :native("c") :int;';
check_abs("abs :native('c')");

{
    my $c="c"; sub abs(int $i) :native($c) :int;
    check_abs("abs :native(\$name)");
}
# package variables as run-time attribute args. With threads the GV op
# was in the pad of the declared sub, not in the pad of the outer
# attributes->import call: assertion or pad corruption [cperl #22]
$libc = "c";
sub gv_labs(int $i) :native($libc) :int :symbol("labs");
is(gv_labs(-9), 9, ":native(\$pkgvar)");
{
    # an our var was used as lexical, which is empty [cperl #22]
    our $ourlibc = "c";
    extern sub our_labs(int $i) :native($ourlibc) :int :symbol("labs");
    is(our_labs(-10), 10, ":native(\$ourvar)");
}
# a lexical of an outer sub in a run-time eval: the offset of the FAKE
# entry in the pad of the declared sub was used in the outer pad.
# With threads it was the GV of ev_labs [cperl #22]
fresh_perl_is('my $lc = "c";
               sub ev { eval q{extern sub ev_labs(int $i) :native($lc) :int :symbol("labs"); 1}
                          or die $@; ev_labs($_[0]) }
               print ev(-11)',
              "11", {}, ":native(\$outer_lexical) in eval");
fresh_perl_is('my @a = (1,2); our %h = (k => 3); $l = "c";
               extern sub f_labs(int $i) :native($l) :int :symbol("labs");
               print f_labs(-4), $a[1], $h{k}, $l',
              "423c", {}, ":native(\$pkgvar) keeps the outer pad");

extern sub strchr(str $s, int $i) :str;
is(strchr("abcd", ord("c")), "cd", "strchr");

# coretype return types were lost without an existing int:: stash
fresh_perl_is('extern sub strlen(str $s) :int; print strlen("abc")',
              "3", {}, "return type without int stash");
fresh_perl_is('extern sub getpid() :int; print getpid() == $$ ? "ok" : "nok"',
              "ok", {}, "no args");
fresh_perl_is('use ffi; extern sub fabsf(float $x) :float;
               extern sub llabs(longlong $x) :longlong;
               print fabsf(-2.5), " ", llabs(-2**40)',
              "2.5 1099511627776", {}, "float and longlong");

# the return value must not change the args
extern sub ffi_labs(int $i) :int :symbol("labs");
my $neg = -3;
is(ffi_labs($neg), 3, "int arg");
is($neg, -3, "int arg unchanged");
is(join(",", map { ffi_labs(-5) } 1..2), "5,5", "const arg unchanged");
my $str = "abcd";
is(strchr($str, ord "c"), "cd", "str arg");
is($str, "abcd", "str arg unchanged");
ok(!defined strchr($str, ord "q"), "NULL str is undef");
is(join(",", map { strchr("abcd", ord $_) } "c", "a"), "cd,abcd",
   "const str arg unchanged");
# exact with long double NV also, cbrt(27.0) is not
extern sub fabs(num $x) :num;
is(fabs(-2.5), 2.5, "num return");
my $nan = "abc";
eval { ffi_labs($nan) };
like($@, qr/^Type of arg \$i to ffi_labs must be int \(not str\)/, "int type error");
my $undef;
eval { strchr($undef, 1) };
like($@, qr/^Type of arg \$s to strchr must be str \(not undef\)/, "str type error");
# [cperl #439] an object with a "" overload is passed as string
{
    package StrOvl; use overload '""' => sub { "abcd" };
}
is(strchr(bless({}, "StrOvl"), ord "c"), "cd", 'str arg with "" overload');
eval { strchr(bless({}, "NoOvl"), 1) };
like($@, qr/^Type of arg \$s to strchr must be str \(not NoOvl\)/,
     'str type error without "" overload');

# lexical extern subs. crashed in newMYSUB, and the name was not introduced
{
    my extern sub labs(int $i) :int;
    is(labs(-3), 3, "my extern sub");
    my $r = \&labs;
    is($r->(-4), 4, "ref to my extern sub");
    ok($r != \&main::labs, "my extern sub is not the package sub");
}
sub lex_labs { my extern sub labs(int $i) :int; labs($_[0]) }
is(lex_labs(-5) . lex_labs(6), "56", "my extern sub in a sub");
sub lex_closure { my $n = shift; my extern sub labs(int $i) :int; sub { labs($n) } }
is(lex_closure(-7)->(), 7, "my extern sub in a closure");
{
    use feature 'state';
    state extern sub labs(int $i) :int;
    is(labs(-8), 8, "state extern sub");
}
{
    # not labs: undef *labs below frees the package sub at run-time
    our extern sub toupper(int $c) :int;
    is(toupper(ord "a"), ord "A", "our extern sub");
}
# extern sub over a stub without a pad (from \&) crashed in newATTRSUB_x
my $stubref = \&tolower;
eval q{extern sub tolower(int $c) :int;};
is(eval q{tolower(ord "A")}, ord "a", "extern sub over a stub");

# check ffi fields without calling the ffi (wrong sig or rettype)
# These destroy labs() so do it at last
check_labs_fields("extern sub labs();");  # :void
check_labs_fields("extern sub labs() :int;");
check_labs_fields("sub labs() :native;"); # :void
check_labs_fields("sub labs() :native :int;");
