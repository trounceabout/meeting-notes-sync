#!/usr/bin/env perl
# lib/stream.pl
# Reads the output of  claude -p --output-format stream-json --verbose  (one JSON object per line)
# so the script can get at the EXACT text a connector tool returned, instead of trusting the
# model to copy it.
#
#   stream.pl result  FILE                         final answer text of the run
#   stream.pl session FILE                         the session id (a UUID)
#   stream.pl docs    FILE TOOL IDFIELD OUTDIR     for every call of connector tool TOOL, save what it
#                                                  returned to OUTDIR/<id>.txt, where <id> is the call's
#                                                  IDFIELD argument (e.g. the Google Doc id)
#                                                  Prints one line per file that Claude Code itself
#                                                  parked on disk ("persisted"), so the caller can
#                                                  delete them afterwards.
use strict;
use warnings;
use JSON::PP;
use Encode ();

my ($cmd, $file, @rest) = @ARGV;
die "usage: stream.pl result|session|docs FILE ...\n" unless defined $file;

open my $fh, '<:raw', $file or die "cannot read $file: $!\n";
my @events;
while (my $line = <$fh>) {
  next unless $line =~ /^\s*\{/;
  my $o = eval { JSON::PP->new->utf8->decode($line) } or next;
  push @events, $o;
}
close $fh;

binmode STDOUT, ':utf8';

if ($cmd eq 'result') {
  for my $o (reverse @events) {
    next unless ($o->{type} // '') eq 'result';
    print $o->{result} // '', "\n";
    exit 0;
  }
  exit 1;   # no result event: the run died before finishing
}

if ($cmd eq 'session') {
  for my $o (@events) {
    next unless defined $o->{session_id};
    my $s = $o->{session_id};
    if ($s =~ /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/) { print "$s\n"; exit 0; }
  }
  exit 1;
}

if ($cmd eq 'docs') {
  my ($tool, $idfield, $outdir) = @rest;
  die "docs needs TOOL IDFIELD OUTDIR\n" unless defined $outdir;
  my $home = $ENV{HOME} // '';

  # 1. which tool calls asked for which id
  my %id_for;
  for my $o (@events) {
    next unless ($o->{type} // '') eq 'assistant';
    for my $c (@{ $o->{message}{content} || [] }) {
      next unless ref $c eq 'HASH' && ($c->{type} // '') eq 'tool_use' && ($c->{name} // '') eq $tool;
      my $id = $c->{input}{$idfield};
      $id_for{ $c->{id} } = $id if defined $id && !ref $id && $id =~ /^[A-Za-z0-9_-]{6,200}$/;
    }
  }

  # 2. what each call returned
  for my $o (@events) {
    next unless ($o->{type} // '') eq 'user';
    for my $c (@{ $o->{message}{content} || [] }) {
      next unless ref $c eq 'HASH' && ($c->{type} // '') eq 'tool_result';
      my $id = $id_for{ $c->{tool_use_id} // '' };
      next unless defined $id;
      my $text = $c->{content};
      $text = join('', map { ref $_ ? ($_->{text} // '') : $_ } @$text) if ref $text eq 'ARRAY';
      next unless defined $text;

      # Big results are parked in a file and the model only sees a stub with the path.
      if ($text =~ /<persisted-output>/ && $text =~ m{Full output saved to: (\S+)}) {
        my $path = $1;
        # Only ever follow a path of the exact shape Claude Code creates, under the user's own folder.
        next unless $path =~ m{^\Q$home\E/\.claude/projects/[^/]+/[0-9a-f-]{36}/tool-results/toolu_[A-Za-z0-9]+\.txt$};
        next unless -f $path && !-l $path;
        open my $pf, '<:raw', $path or next;
        local $/;
        my $raw = <$pf>;
        close $pf;
        $text = eval { Encode::decode('UTF-8', $raw, Encode::FB_CROAK) } // next;
        print "persisted $path\n";
      }

      # The Drive connector wraps the document as {"fileContent": "..."}.
      if ($text =~ /^\s*\{/) {
        my $j = eval { JSON::PP->new->decode($text) };
        $text = $j->{fileContent} if ref $j eq 'HASH' && defined $j->{fileContent} && !ref $j->{fileContent};
      }

      open my $out, '>:utf8', "$outdir/$id.txt" or die "cannot write $outdir/$id.txt: $!\n";
      print $out $text;
      close $out;
    }
  }
  exit 0;
}

die "unknown command: $cmd\n";
