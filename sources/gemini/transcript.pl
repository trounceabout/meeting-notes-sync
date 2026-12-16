#!/usr/bin/env perl
# sources/gemini/transcript.pl
# Turns the text of a Gemini "Notes by Gemini" Google Doc (all tabs, as the Drive connector returns it)
# into transcript lines, WITHOUT any AI involved, so the words are copied exactly.
#
#   stdin : the doc text
#   stdout: one line per spoken turn, "Speaker Name: text", with a blank line where the doc had a
#           timestamp heading (### **00:01:55**). Prints nothing if the doc has no Transcript tab.
#
# Text is not altered: only the bold markers around speaker names and the structural headings go.
# (Markdown escapes such as \* are left alone: Obsidian shows them as the plain character.)
use strict;
use warnings;

local $/;
my $doc = <STDIN>;
$doc = '' unless defined $doc;

# The Transcript tab starts at a top-level heading whose text ends in "Transcript" (an emoji comes
# first; "Transcript***" is how the doc export closes the bold). Everything before it is other tabs.
my $start;
while ($doc =~ /^# \*\*[^\n]*?Transcript\*+[ \t]*$/mg) { $start = $-[0]; last; }
exit 0 unless defined $start;
my $tab = substr($doc, $start);

my @out;
my $pending_gap = 0;
for my $line (split /\n/, $tab) {
  $line =~ s/\r$//;
  last if $line =~ /^### \*\*Transcription ended/;       # footer: end of the spoken part
  if ($line =~ /^### \*\*\d{1,2}:\d{2}:\d{2}\*\*\s*$/) { $pending_gap = 1; next; }   # timestamp heading
  if ($line =~ /^\*\*(.+?):\*\*[ \t]*(.*)$/) {
    my ($who, $said) = ($1, $2);
    push @out, '' if $pending_gap && @out;
    $pending_gap = 0;
    push @out, "$who: $said";
  }
  # anything else (tab heading, date line, blank/whitespace lines) is structure, not speech
}
print join("\n", @out), "\n" if @out;
