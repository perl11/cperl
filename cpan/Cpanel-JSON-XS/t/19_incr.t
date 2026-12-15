#! perl

use strict;
no warnings;
use Test::More $] < 5.008 ? (tests => 39) : (tests => 740);

use Cpanel::JSON::XS;

sub splitter {
   my ($coder, $text) = @_;

   for (0 .. length $text) {
      my $a = substr $text, 0, $_;
      my $b = substr $text, $_;

      $coder->incr_parse ($a);
      $coder->incr_parse ($b);

      my $data = $coder->incr_parse;
      ok ($data);
      ok ($coder->encode ($data) eq $coder->encode ($coder->decode ($text)), "data");
      ok ($coder->incr_text =~ /^\s*$/, "tailws");
   }
}

if ($] >= 5.008) {
  splitter +Cpanel::JSON::XS->new->canonical   , '  ["x\\"","\\u1000\\\\n\\nx",1,{"\\\\" :5 , "": "x"}]';
  splitter +Cpanel::JSON::XS->new->canonical   , '[ "x\\"","\\u1000\\\\n\\nx" , 1,{"\\\\ " :5 , "": " x"} ] ';
}
splitter +Cpanel::JSON::XS->new->canonical, '"test"';
splitter +Cpanel::JSON::XS->new->canonical, ' "5" ';

diag "skip lvalue incr_text for 5.6" if $] < 5.008;
exit if $] < 5.008;

{
   my $text = '[5],{"":1} , [ 1,2, 3], {"3":null}';
   my $coder = new Cpanel::JSON::XS;
   for (0 .. length $text) {
      my $a = substr $text, 0, $_;
      my $b = substr $text, $_;

      $coder->incr_parse ($a);
      $coder->incr_parse ($b);

      my $j1 = $coder->incr_parse; ok ($coder->incr_text =~ s/^\s*,//, "cskip1");
      my $j2 = $coder->incr_parse; ok ($coder->incr_text =~ s/^\s*,//, "cskip2");
      my $j3 = $coder->incr_parse; ok ($coder->incr_text =~ s/^\s*,//, "cskip3");
      my $j4 = $coder->incr_parse; ok ($coder->incr_text !~ s/^\s*,//, "cskip4");
      my $j5 = $coder->incr_parse; ok ($coder->incr_text !~ s/^\s*,//, "cskip5");

      ok ('[5]' eq encode_json ($j1), "cjson1");
      ok ('{"":1}' eq encode_json ($j2), "cjson2");
      ok ('[1,2,3]' eq encode_json ($j3), "cjson3");
      ok ('{"3":null}' eq encode_json ($j4), "cjson4");
      ok (!defined $j5, "cjson5");
   }
}

{
   my $text = '[x][5]';
   my $coder = new Cpanel::JSON::XS;
   $coder->incr_parse ($text);
   ok (!eval { $coder->incr_parse }, "sparse1");
   ok (!eval { $coder->incr_parse }, "sparse2");
   $coder->incr_skip;
   ok ('[5]' eq $coder->encode (scalar $coder->incr_parse), "sparse3");
}

{
   my $coder = Cpanel::JSON::XS->new->max_size (5);
   ok (!$coder->incr_parse ("[    "), "incsize1");
   eval { !$coder->incr_parse ("]  ") }; ok ($@ =~ /6 bytes/, "incsize2 $@");
}

{
   my $coder = Cpanel::JSON::XS->new->max_depth (3);
   ok (!$coder->incr_parse ("[[["), "incdepth1");
   eval { !$coder->incr_parse (" [] ") }; ok ($@ =~ /maximum nesting/, "incdepth2 $@");
}

# contributed by yuval kogman, reformatted to fit style
{
   my $coder = Cpanel::JSON::XS->new;
   
   my $res = eval { $coder->incr_parse("]") };
   my $e = $@; # test more clobbers $@, we need it twice
   
   ok (!$res, "unbalanced bracket");
   ok ($e, "got error");
   like ($e, qr/malformed/, "malformed json string error");
   
   $coder->incr_skip;
   
   is_deeply (eval { $coder->incr_parse("[42]") }, [42], "valid data after incr_skip");
}

# GH 123
{
   my $text = '[1][5]';
   my $coder = new Cpanel::JSON::XS;
   $coder->incr_parse ($text);
   $coder->incr_text;
   is ($@, '', 'incr_text allowed after incr_parse init');
   ok (eval { $coder->incr_parse }, "incr_parse2");
   # here incr_text might be at incr_pos 3 or chopped
   $coder->incr_reset;
   $coder->incr_text;
   is ($@, '', 'incr_text is allowed after incr_reset');
   is (encode_json($coder->incr_parse($text)), '[1]', "incr_parse1");
   is (encode_json($coder->incr_parse), '[5]', "incr_parse2");
}

# allow_singlequote: } inside single-quoted string must not close the object
{
   my $coder = Cpanel::JSON::XS->new->allow_singlequote(1);

   # feed partial input: the } is inside the single-quoted value, must not trigger done
   ok (!defined $coder->incr_parse("{'a':'}'"), "sqstr-incr: } inside single-quote does not close object");

   # complete the object
   my $r = $coder->incr_parse("}");
   ok (defined $r, "sqstr-incr: object completes after closing brace");
   is_deeply ($r, {a => "}"}, "sqstr-incr: decoded value correct");
}

# allow_singlequote: chunked streaming with structural chars inside single-quoted string
{
   my $coder = Cpanel::JSON::XS->new->allow_singlequote(1);

   # feed one byte at a time to exercise every state transition
   my $json = "{'x':'}[{'}";
   my $r;
   for my $ch (split //, $json) {
      $r = $coder->incr_parse($ch);
   }
   ok (defined $r, "sqstr-incr chunked: defined result");
   is_deeply ($r, {x => "}[{"}, "sqstr-incr chunked: decoded value correct");
}

# allow_singlequote: backslash inside single-quoted string does not cause premature end
{
   my $coder = Cpanel::JSON::XS->new->allow_singlequote(1);

   ok (!defined $coder->incr_parse("{'k':'a\\'"), "sqstr-incr BS: partial with escaped quote waits");
   my $r = $coder->incr_parse("b'}");
   ok (defined $r, "sqstr-incr BS: completes after full input");
   is_deeply ($r, {k => "a'b"}, "sqstr-incr BS: decoded value correct");
}

# allow_singlequote: single-quoted array element containing structural chars
{
   my $coder = Cpanel::JSON::XS->new->allow_singlequote(1);
   my $r;
   $r = $coder->incr_parse("['he");
   ok (!defined $r, "sqstr-incr array: partial waits");
   $r = $coder->incr_parse("llo}']");
   ok (defined $r, "sqstr-incr array: completes");
   is_deeply ($r, ['hello}'], "sqstr-incr array: value correct");
}


# Changing input scalar UTF-8ness after partial parsing preserves incr_pos.
{
   my $coder = Cpanel::JSON::XS->new->utf8;
   my $first = qq|{"\x{e9}|;
   utf8::downgrade ($first, 1);
   my $second = q|":1}|;
   utf8::upgrade ($second);

   ok (!defined $coder->incr_parse ($first), "incr-pos upgrade: partial input waits");
   $coder->utf8 (0);
   is_deeply ($coder->incr_parse ($second), { "\x{e9}" => 1 },
              "incr-pos upgrade: preserves position across byte-to-UTF-8 conversion");
}

{
   my $coder = Cpanel::JSON::XS->new;
   my $first = qq|{"\x{c3}\x{a9}|;
   utf8::upgrade ($first);
   my $second = q|":1}|;

   ok (!defined $coder->incr_parse ($first), "incr-pos downgrade: partial input waits");
   $coder->utf8 (1);
   is_deeply ($coder->incr_parse ($second), { "\x{e9}" => 1 },
              "incr-pos downgrade: preserves position across UTF-8-to-byte conversion");
}

{
    my $json = Cpanel::JSON::XS->new->max_size(64);
    ok( !eval { my $v = $json->incr_parse("\0" . 'x' x 100); 1 }, 'raw NUL' );
    $json = Cpanel::JSON::XS->new->max_size(64);
    ok( !eval { $json->incr_parse('[' . 'x' x 100); 1 }, 'void context' );
}

ok( !eval { my @v = Cpanel::JSON::XS->new->incr_parse('1'); 1 }, "require explicit allow_nonref for bare scalars" );
is_deeply( [ Cpanel::JSON::XS->new->incr_parse('"a" [1]') ], [ 'a', [1] ] );
is_deeply( [ Cpanel::JSON::XS->new->allow_nonref->incr_parse('1 ') ], [1] );

{
    # the first text is long enough for the one-shot validation, the second is malformed
    my $text = '["' . "\xc3\xa9" x 20 . qq("] ["\xff\xfe"]);
    eval { my @v = Cpanel::JSON::XS->new->utf8->incr_parse($text) };
    like( $@, qr/malformed UTF-8/, "Catch malformed UTF-8" );
    is_deeply( [ Cpanel::JSON::XS->new->utf8->incr_parse(qq(["\xc3\xa9"] [1])) ], [ ["\x{e9}"], [1] ] );
}

# wide characters make the downgrade croak: the incr state must stay consistent
{
  my $dec = Cpanel::JSON::XS->new->utf8->allow_nonref;
  eval { $dec->incr_parse("[1] ") };
  eval { $dec->incr_parse("[1]\x{feff}[2]") };
  eval { $dec->incr_skip };
  ok( 1, "incr_skip after a failed downgrade does not corrupt the buffer" );
}

# a NUL byte between values must not stall the parser
{
  my $dec = Cpanel::JSON::XS->new;
  my @v = $dec->incr_parse("[1]\x00[2]");
  is( scalar @v, 1, "complete value before a NUL byte is returned" );
  my $x = eval { $dec->incr_parse("[3]") };
  like( $@, qr/unexpected NUL byte/, "NUL byte in incr_parse is an error" );
  $dec->incr_skip;
  is( $dec->incr_text, "[2][3]", "incr_skip drops the NUL byte" );
  is( scalar(() = Cpanel::JSON::XS->new->incr_parse("[1]")), 1, "no NUL, no error" );
}

# allow_barekey: the incr scanner ends the value earlier than the decoder
{
  my $dec = Cpanel::JSON::XS->new->allow_barekey;
  my @v = eval { $dec->incr_parse("\x7b\x5d\x22\x3a\x22\x23\x22\x7d") };
  is( scalar @v, 1, "allow_barekey incr_parse does not underflow incr_pos" );
}

# incr_text copies and assigned strings share their buffer (COW):
# appending must not write into the other string
{
  my $dec = Cpanel::JSON::XS->new;
  $dec->incr_parse('["' . 'a' x 100);
  my $peek = $dec->incr_text;
  $dec->incr_parse('b') for 1 .. 400;
  is( $peek, '["' . 'a' x 100, "a copy of incr_text is not changed by later input" );

  $dec = Cpanel::JSON::XS->new;
  $dec->incr_parse('');
  my $src = ' ' x 90;
  $dec->incr_text = $src;
  $dec->incr_parse('{"attacker":"data"}');
  is( $src, ' ' x 90, "a string assigned to incr_text is not changed by later input" );

  $dec = Cpanel::JSON::XS->new;
  $dec->incr_parse('[1');
  $dec->incr_parse($dec->incr_text) for 1 .. 10;
  is( length $dec->incr_text, 2048, "incr_parse(incr_text) appends a copy of itself" );

  $dec = Cpanel::JSON::XS->new;
  $dec->incr_parse('[');
  undef $dec->incr_text;
  is_deeply( $dec->incr_parse('[1]'), [1], "incr_parse after undef incr_text" );
}

# no text is dropped after a bare scalar or a \r-terminated comment
{
  my $dec = Cpanel::JSON::XS->new->allow_nonref;
  my @v = $dec->incr_parse('1[2]');
  is_deeply( \@v, [ 1, [2] ], "bare scalar followed by an array" );
  is( $dec->incr_text, '', "nothing left after bare scalar and array" );
  @v = Cpanel::JSON::XS->new->relaxed->incr_parse(qq([1,#c\r2] ["hidden"]\n));
  is_deeply( \@v, [ [ 1, 2 ], ["hidden"] ], "relaxed: comment ended by \\r" );
}

is( scalar(() = Cpanel::JSON::XS->new->max_depth->incr_parse('[1]')), 1,
    "incr_parse with max_depth() (unlimited)" );

# only JSON white space is skipped between documents
eval { my @v = Cpanel::JSON::XS->new->utf8->incr_parse("[1]\x01[2]") };
like( $@, qr/malformed JSON string/, "control byte between documents is an error" );

# incr_text replaced through a kept reference: the scanner state is reset
{
  my $dec = Cpanel::JSON::XS->new->utf8;
  $dec->incr_parse('');
  my $ref = \$dec->incr_text;
  $dec->incr_parse('[' . '1,' x 50);
  undef $$ref;
  $$ref = 'xy';
  eval { my @v = $dec->incr_parse };
  like( $@, qr/malformed JSON string.*before "xy"/, "replaced incr_text is scanned from the start" );
}
