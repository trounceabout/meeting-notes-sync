#!/usr/bin/env perl
# bin/vault.pl
# A tiny stand-in for the Obsidian CLI that works directly on the vault's FILES.
# Why: the real CLI needs the Obsidian app running and re-opens the vault window on every call.
# A vault is just a folder of Markdown files, and Obsidian notices outside changes by itself, so the
# sync can use this instead: no app, no window.
#
# It mirrors the argument shapes and the messages of the real CLI for the few commands the sync uses:
#   vault.pl create       path="a/b.md" content="text"           (never overwrites; an existing note is an error)
#   vault.pl append       path="a/b.md" content="text" [inline] [raw]
#   vault.pl read         path="a/b.md"
#   vault.pl files        [folder="a"] [total]
#   vault.pl search       query="words"
#   vault.pl property:set name="Key" value="v" [type=text|list|date|number|checkbox] path="a/b.md"
#   vault.pl properties   path="a/b.md"
#   vault.pl version
# (content: \n and \t become newline and tab unless "raw" is given, like the real CLI.)
#
# Safety rules, enforced HERE (so they don't depend on how a command happens to be quoted):
#   * paths are relative to the vault, never absolute, never contain "..", never touch a dot-folder
#     such as .obsidian or .trash, and cannot reach outside the vault through a symlink;
#   * writes (create/append/property:set) only to .md files inside the folders listed in
#     MNS_VAULT_WRITE_DIRS (colon separated, relative to the vault); nothing else is writable;
#   * nothing is ever overwritten or deleted. (There is no delete, move or overwrite command.)
# Environment: MNS_VAULT_ROOT (required), MNS_VAULT_WRITE_DIRS, MNS_VAULT_READONLY=1 to refuse all writes.
use strict;
use warnings;
use Fcntl qw(O_WRONLY O_CREAT O_EXCL);
use Cwd qw(realpath);
use File::Basename qw(dirname);
use File::Path qw(make_path);

sub fail { my ($m, $code) = @_; print "Error: $m\n"; exit($code // 1); }

my $root = $ENV{MNS_VAULT_ROOT} // '';
fail('MNS_VAULT_ROOT is not set') unless length $root && -d $root;
$root = realpath($root);
my @write_dirs = grep { length } split /:/, ($ENV{MNS_VAULT_WRITE_DIRS} // '');
my $readonly = ($ENV{MNS_VAULT_READONLY} // '') eq '1';

my ($cmd, @args) = @ARGV;
fail('no command given', 2) unless defined $cmd;
my (%opt, %flag);
for my $a (@args) {
  if ($a =~ /^([a-z]+)=(.*)$/s) { $opt{$1} = $2; }   # key=value (the value may contain anything, even "=")
  else { $flag{$a} = 1; }
}
delete $opt{vault};   # "vault=Name" is accepted and ignored: the vault is fixed by MNS_VAULT_ROOT

# --- path safety ----------------------------------------------------------------
sub check_path {
  my ($p, $write) = @_;
  if (defined $p) { $p =~ s{/+}{/}g; $p =~ s{/$}{} if length($p) > 1; }   # tolerate "a//b/" like the real CLI
  fail('path is required') unless defined $p && length $p;
  fail('path must be a plain relative path') if $p =~ m{^/} || $p =~ /[\0\n\r]/;
  for my $seg (split m{/}, $p, -1) {
    fail('path must be a plain relative path') if $seg eq '' || $seg eq '.' || $seg eq '..' || $seg =~ /^\./;
  }
  if ($write) {
    fail('writes are turned off in this mode') if $readonly;
    fail('only .md notes can be written') unless $p =~ /\.md$/;
    my $ok = 0;
    for my $d (@write_dirs) { $ok = 1 if index($p, "$d/") == 0; }
    fail("writing is only allowed inside the notes and transcripts folders (not $p)") unless $ok;
  }
  # Symlink guard: the deepest part that exists must really live inside the vault, and the file itself
  # must not be a symlink.
  my $full = "$root/$p";
  # No part of the path may be a symlink (not just the file): a link inside the vault that points at another
  # vault folder (say Notes/x -> .obsidian or Other) would otherwise get around the write-folder rule.
  my $walk = $root;
  for my $seg (split m{/}, $p) {
    $walk .= "/$seg";
    fail('path goes through a symlink') if -l $walk;
  }
  my $probe = $full;
  $probe = dirname($probe) until -e $probe || $probe eq $root || length($probe) <= length($root);
  my $real = realpath($probe) // '';
  fail('path leaves the vault') unless $real eq $root || index($real, "$root/") == 0;
  return $full;
}

sub unescape {   # the real CLI turns \n and \t into a newline and a tab (unless "raw")
  my ($s) = @_;
  return $s if $flag{raw};
  $s =~ s/\\n/\n/g;
  $s =~ s/\\t/\t/g;
  return $s;
}
sub slurp { my ($f) = @_; open my $h, '<:raw', $f or fail("could not read $f"); local $/; my $t = <$h>; close $h; return $t; }
sub spit_atomic {   # write next to the target, then rename: a reader never sees half a file
  my ($f, $text) = @_;
  my $tmp = dirname($f) . "/.mns-vault-$$.tmp";
  my $mode = (stat $f)[2];
  open my $h, '>:raw', $tmp or fail("could not write $f");
  print $h $text;
  close $h or fail("could not write $f");
  chmod($mode & 07777, $tmp) if defined $mode;   # keep the note's permissions
  rename $tmp, $f or do { unlink $tmp; fail("could not write $f"); };
}

# --- commands -------------------------------------------------------------------
if ($cmd eq 'version') { print "1.0.0 (files backend)\n"; exit 0; }

if ($cmd eq 'read') {
  my $full = check_path($opt{path}, 0);
  fail("File \"$opt{path}\" not found.") unless -f $full;
  print slurp($full);
  exit 0;
}

if ($cmd eq 'files') {
  my $dir = $root;
  if (defined $opt{folder} && length $opt{folder}) { $dir = check_path($opt{folder}, 0); }
  my @out;
  if (-d $dir) {
    my @todo = ($dir);
    while (defined(my $d = shift @todo)) {
      opendir my $dh, $d or next;
      for my $e (sort readdir $dh) {
        next if $e =~ /^\./;
        my $f = "$d/$e";
        next if -l $f;
        if (-d $f) { push @todo, $f; }
        elsif (-f $f) { (my $rel = $f) =~ s{^\Q$root\E/}{}; push @out, $rel; }
      }
      closedir $dh;
    }
  }
  @out = sort @out;
  if ($flag{total}) { print scalar(@out), "\n"; } else { print "$_\n" for @out; }
  exit 0;
}

if ($cmd eq 'search') {
  my @words = grep { length } split /\s+/, lc($opt{query} // '');
  fail('query is required') unless @words;
  my @hits;
  my @todo = ($root);
  while (defined(my $d = shift @todo)) {
    opendir my $dh, $d or next;
    for my $e (readdir $dh) {
      next if $e =~ /^\./;
      my $f = "$d/$e";
      next if -l $f;
      if (-d $f) { push @todo, $f; next; }
      next unless -f $f && $e =~ /\.md$/;
      my $t = lc slurp($f);
      my $all = 1;
      for my $w (@words) { if (index($t, $w) < 0) { $all = 0; last; } }
      if ($all) { (my $rel = $f) =~ s{^\Q$root\E/}{}; push @hits, $rel; }
    }
    closedir $dh;
  }
  if (@hits) { print "$_\n" for sort @hits; } else { print "No matches found.\n"; }
  exit 0;
}

if ($cmd eq 'create') {
  fail('the overwrite option is not allowed', 1) if $flag{overwrite};
  fail('content is required') unless defined $opt{content};
  my $full = check_path($opt{path}, 1);
  fail("File \"$opt{path}\" already exists.") if -e $full;
  make_path(dirname($full));
  sysopen(my $h, $full, O_WRONLY | O_CREAT | O_EXCL, 0644) or fail("could not create $opt{path}");
  binmode $h, ':raw';
  print $h unescape($opt{content});
  close $h or fail("could not write $opt{path}");
  print "Created: $opt{path}\n";
  exit 0;
}

if ($cmd eq 'append') {
  fail('content is required') unless defined $opt{content};
  my $full = check_path($opt{path}, 1);
  fail("File \"$opt{path}\" not found.") unless -f $full;
  open my $h, '>>:raw', $full or fail("could not write $opt{path}");
  print $h ($flag{inline} ? '' : "\n"), unescape($opt{content});
  close $h or fail("could not write $opt{path}");
  print "Appended to: $opt{path}\n";
  exit 0;
}

# --- front matter (the "properties" block at the top of a note) ------------------
sub split_note {   # -> (the front matter text without its --- lines, or undef; the rest of the note)
  my ($t) = @_;
  my @l = split /^/, $t;
  return (undef, $t) unless @l && $l[0] =~ /^---[ \t]*\r?\n?$/;
  for my $i (1 .. $#l) {
    next unless $l[$i] =~ /^---[ \t]*\r?\n?$/;
    my $fm = join('', @l[1 .. $i - 1]);
    $fm =~ s/\r?\n\z//;
    return ($fm, join('', @l[$i + 1 .. $#l]));
  }
  return (undef, $t);   # no closing line: not front matter
}
sub yaml_scalar {
  my ($v, $type) = @_;
  return $v if $type =~ /^(number|checkbox|date|datetime)$/ && $v =~ /^[0-9A-Za-z:.\-+TZ ]+$/;
  my $needs = $v eq ''
    || $v =~ /^[\s\-?:,\[\]{}#&*!|>'"%@`]/ || $v =~ /\s$/ || $v =~ /: / || $v =~ / #/ || $v =~ /:$/
    || $v =~ /^(?:true|false|null|yes|no|on|off|~)$/i || $v =~ /^[-+]?[0-9][0-9_.eE+-]*$/ || $v =~ /^[-+]?\.[0-9]/ || $v =~ /^0[xob][0-9a-f_]+$/i || $v =~ /^[-+]?\.(?:inf|nan)$/i;
  return $v unless $needs;
  (my $q = $v) =~ s/\\/\\\\/g; $q =~ s/"/\\"/g;
  return "\"$q\"";
}

if ($cmd eq 'properties') {
  my $full = check_path($opt{path}, 0);
  fail("File \"$opt{path}\" not found.") unless -f $full;
  my ($fm) = split_note(slurp($full));
  print "$fm\n" if defined $fm && length $fm;
  exit 0;
}

if ($cmd eq 'property:set') {
  my ($name, $value, $type) = ($opt{name}, $opt{value}, $opt{type} // 'text');
  fail('name is required') unless defined $name && $name =~ /^[A-Za-z0-9_][A-Za-z0-9_ -]*$/;
  fail('value is required') unless defined $value;
  fail('value must be a single line') if $value =~ /[\n\r]/;
  my $full = check_path($opt{path}, 1);
  fail("File \"$opt{path}\" not found.") unless -f $full;
  my $text = slurp($full);
  my ($fm, $rest) = split_note($text);
  my @new;
  if ($type eq 'list') {
    my @items = grep { length } map { s/^\s+|\s+$//gr } split /,/, $value;
    @new = ("$name:", map { '  - ' . yaml_scalar($_, 'text') } @items);
  } else {
    @new = ("$name: " . yaml_scalar($value, $type));
  }
  my @lines = defined $fm ? split(/\r?\n/, $fm, -1) : ();
  my @out; my $done = 0;
  for (my $i = 0; $i < @lines; ) {
    if (!$done && $lines[$i] =~ /^\Q$name\E:(?:\s|$)/) {   # replace this key and its indented/list continuation lines
      push @out, @new; $done = 1; $i++;
      $i++ while $i < @lines && $lines[$i] =~ /^(?:[ \t]+|- )/;
      next;
    }
    push @out, $lines[$i++];
  }
  push @out, @new unless $done;
  my $body = join("\n", @out);
  spit_atomic($full, "---\n$body\n---\n" . $rest);
  print "Set $name: $value\n";
  exit 0;
}

fail("Command \"$cmd\" not found.", 2);
