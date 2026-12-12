#!./perl
# native classes: class :native, is repr(CStruct|CUnion|CPointer).
# The C layout of the fields, and passing objects to and from extern subs.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}
use Config;
use ffi;
plan(tests => 37);

my $intsize = $Config{intsize};
my $ptrsize = $Config{ptrsize};

class Point :native { has int $x = 1; has int $y = 2; }
class Mixed is repr(CStruct) { has char $c; has double $d; has int16 $s; }
class Quoted is repr('CStruct') { has int $i; }
class Un is repr(CUnion) { has int $i; has double $d; has char $c; }
class Un2 :repr(CUnion) { has int $i; }
class Handle is repr(CPointer) {}
class WithPtr :native { has Handle $h; has str $s; has int $n; }

# layout
is(ffi::sizeof("Point"), 2 * $intsize, "sizeof int struct");
is(ffi::offsetof("Point", "x"), 0, "offsetof first field");
is(ffi::offsetof("Point", '$y'), $intsize, "offsetof second field");
is(ffi::offsetof("Point", "z"), undef, "offsetof unknown field");
my $doff = ffi::offsetof("Mixed", "d");
ok($doff >= 1 && $doff % 4 == 0, "double is aligned after char: $doff");
is(ffi::offsetof("Mixed", "s"), $doff + $Config{doublesize}, "int16 after double");
is(ffi::sizeof("Mixed") % $doff, 0, "trailing padding to the struct alignment");
is(ffi::sizeof("Quoted"), $intsize, "is repr('CStruct')");
is(ffi::sizeof("Un"), $Config{doublesize}, "union size is the largest field");
is(ffi::offsetof("Un", "d") + ffi::offsetof("Un", "c"), 0, "union fields at offset 0");
is(ffi::sizeof("Un2"), $intsize, ":repr(CUnion)");
is(ffi::sizeof("Handle"), $ptrsize, "repr(CPointer) is a pointer");
is(ffi::offsetof("WithPtr", "s"), $ptrsize, "CPointer field is a pointer");
is(ffi::sizeof(Point->new), 2 * $intsize, "sizeof object");

# the repr is no parent class
is("@Point::ISA", "Mu", "no repr(CStruct) in \@ISA");
is("@Handle::ISA", "Mu", "no repr(CPointer) in \@ISA");
my $p = Point->new;
is($p->x + $p->y, 3, "a native class is a class, not a role");

# Mu->new copies its args and defaults
my $v = 5;
my $p1 = Point->new($v, 6);
$v = 0;
is($p1->x, 5, "new copies the args");
$p1->x = 7;
is(Point->new->x, 1, "new copies the defaults");

# compile-time errors
for (['class E1 :native { has $x; }',
      qr/^Missing type for native field \$x in class E1/],
     ['class E2 :native { has int @x; }',
      qr/^Invalid native field \@x in class E2, must be a scalar/],
     ['class E3 :native { has Point $x; }',
      qr/^Invalid type Point for native field \$x in class E3/],
     ['class E4 is repr(CPointer) { has int $x; }',
      qr/^repr\(CPointer\) class E4 cannot have fields/],
     ['class E5 :native { }',
      qr/^Native class E5 has no fields/],
     ['class E6 is repr(CArray) { has int $x; }',
      qr/^Invalid class repr CArray/],
     ['class E7 is repr(CUnion) :native { has int $x; }',
      qr/^Conflicting class representation/],
    ) {
    my ($code, $err) = @$_;
    eval $code;
    like($@, $err, $code);
}

SKIP: {
    skip "no ffi", 11 unless $Config{useffi} && !is_miniperl();

    extern sub memset(Point $p, int $c, size_t $n) :ptr;
    extern sub memcpy(Point $d, Point $s, size_t $n) :Point;
    my $size = ffi::sizeof("Point");

    my $q = Point->new(3, 4);
    memset($q, 0, $size);
    is($q->x . "," . $q->y, "0,0", "the struct changed by C is copied back");

    my $dst = Point->new(0, 0);
    my $ret = memcpy($dst, Point->new(7, 9), $size);
    is($dst->x . "," . $dst->y, "7,9", "copied back into the destination");
    is(ref $ret, "Point", "a returned struct pointer is a new object");
    is($ret->x . "," . $ret->y, "7,9", "with the fields of the C struct");

    is(memset(undef, 0, 0), 0, "undef is passed as NULL");
    eval { memset(bless([], "Mixed"), 0, $size) };
    like($@, qr/^Type of arg \$p to memset must be Point \(not Mixed\)/,
         "wrong class");
    { no warnings "types"; eval { memset(Point->new("abc"), 0, $size) }; }
    like($@, qr/^Type of field \$x in Point must be a number \(not str\)/,
         "field type error");

    extern sub fopen(str $path, str $mode) :Handle;
    extern sub fclose(Handle $h) :int;
    my $h = fopen(__FILE__, "r");
    is(ref $h, "Handle", "returned repr(CPointer) object");
    is(fopen("/nonexistent/dir/file", "r"), undef, "NULL pointer is undef");

    extern sub wmemcpy(WithPtr $d, WithPtr $s, size_t $n) :ptr :symbol("memcpy");
    my $w = WithPtr->new;
    wmemcpy($w, WithPtr->new($h, "abc", 3), ffi::sizeof("WithPtr"));
    is($w->s . $w->n, "abc3", "str and int fields copied from C");
    is(fclose($w->h), 0, "CPointer field passed back to C");
}
