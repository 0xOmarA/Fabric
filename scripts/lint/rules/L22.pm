# L22 Task-group loops (BB 1.7; docs/TESTING.md section 3; BB CR-W13-14): a plain task group keeps every child that
# has ended until the group hands it out (`next()`, `waitForAll()`, iterating the group) or the group's scope ends.
# A loop that adds children to such a group and never takes them back therefore holds one ended child per pass:
# FabricHost's control loop (`readControl` before commit 2298d472) kept about 2.9 KB of live heap per control line
# for the host's whole life. The tracked groups of BB 3.7 (`withTrackedTaskGroup`, `withTrackedThrowingTaskGroup`)
# wrap a plain group, so they hold ended children the same way; their discarding siblings
# (`withTrackedDiscardingTaskGroup`, `withTrackedThrowingDiscardingTaskGroup`) free them as the standard ones do. So,
# in Sources/ and Tests/, an `addTask` (or `addTaskUnlessCancelled`) on a non-discarding `withTaskGroup`,
# `withThrowingTaskGroup`, `withTrackedTaskGroup` or `withTrackedThrowingTaskGroup` group inside a loop is a finding
# unless:
#
# - the loop runs over an async sequence (`for await`, `for try await`, a `while` whose condition awaits, as in
#   `while let line = try await lines.next()`), and the loop itself drains the group (`next()`, `nextResult()`,
#   `waitForAll()`, `reduce`, `for await _ in group`), since such a loop runs for as long as its source lasts and
#   a drain after it comes too late; or
# - the loop is any other (`for x in items`, a `while` or `repeat` on a condition) and the group's body drains the
#   group anywhere: the fan-out whose results are collected afterwards, or the sliding window that refills as
#   children end.
#
# Anything else is a discarding task group, which frees each child as it ends. The message names the one the file may
# use: `withTrackedDiscardingTaskGroup` in Sources/ outside Sources/FabricCore/Time/, where L23 refuses raw groups,
# and `withDiscardingTaskGroup` elsewhere. Each finding carries the function it sits in as its symbol, so an allowlist
# or debt entry names one function.
package Lint::Rule::L22;

use strict;
use warnings;
use Lint::SwiftText;

# The packages that may own L22 debt (lint --debt-owner): those whose files held the hits when the rule was seeded.
my @OWNERS = qw(C-AGENT C-APP C-MEDIA-VOIP-NOTIFY P-LATENCY-UI);

# The message of a finding in a loop over an async sequence, up to the remedy.
my $ASYNC_MESSAGE = 'in a loop of a non-discarding task group that the loop never drains (next()/waitForAll()): every ended child stays allocated until the group ends; ';
# The message of a finding in any other loop, up to the remedy.
my $BOUNDED_MESSAGE = 'in a loop of a non-discarding task group whose body never drains it (next()/waitForAll()/for await in the group): ';
# The remedy where L23 refuses raw task groups (BB 3.7): Sources/ outside the time kernel.
my $TRACKED_REMEDY = 'use withTrackedDiscardingTaskGroup (BB 3.7, CR-W13-14)';
# The remedy everywhere else (Tests/, Sources/FabricCore/Time/).
my $PLAIN_REMEDY = 'use withDiscardingTaskGroup (BB CR-W13-14)';
# The folder that builds the tracked groups from the raw ones (L23's exemption).
my $TIME_FOLDER = 'Sources/FabricCore/Time/';

# A task-group call, plain or tracked (BB 3.7), with arguments or with only its trailing closure (the child type
# inferred): whether it discards.
my $GROUP_CALL = qr/(?<![A-Za-z0-9_])with(?:Tracked)?(?:Throwing)?(Discarding)?TaskGroup\s*(?=[({])/a;
# The parameter list of a closure up to its `in`: `group in`, `(group) in`, `[x] group in`, `group -> T in`.
my $CLOSURE_PARAMETER = qr/\G\s*(?:\[[^\]]*\]\s*)?\(?\s*([A-Za-z_][A-Za-z0-9_]*)\s*\)?\s*(?:->\s*[^{}]*?)?\bin\b/a;
# A loop keyword (a `for:` argument label and a member `.for` are none).
my $LOOP = qr/(?<![A-Za-z0-9_.])(for|while|repeat)\b(?!\s*:)/a;

# groups($string): every task-group call of the text with a closure body, as { open, close, discarding, name }.
sub groups {
    my ($string) = @_;
    my @groups;
    while ($string =~ /$GROUP_CALL/g) {
        my $discarding = defined $1 ? 1 : 0;
        my $after = pos($string);
        my $open = $after;
        if (substr($string, $after, 1) eq '(') {
            my $arguments_close = Lint::SwiftText::matching($string, $after);
            if (substr($string, $arguments_close + 1) =~ /\A(\s*)\{/) {
                $open = $arguments_close + 1 + length $1;
            } else {
                my $inside = index(substr($string, $after, $arguments_close - $after), '{');
                next if $inside < 0;
                $open = $after + $inside;
            }
        }
        my $close = Lint::SwiftText::matching($string, $open);
        pos($string) = $open + 1;
        my $name = $string =~ $CLOSURE_PARAMETER ? $1 : '$0';
        push @groups, { open => $open, close => $close, discarding => $discarding, name => $name };
        pos($string) = $after;
    }
    return @groups;
}

# header_end($string, $from): the offset of the `{` that opens a loop's body: the first one outside parentheses and
# square brackets after the keyword, or undef when the text ends first.
sub header_end {
    my ($string, $from) = @_;
    my $depth = 0;
    for my $index ($from .. length($string) - 1) {
        my $char = substr($string, $index, 1);
        if ($char eq '(' || $char eq '[') { $depth++ }
        elsif ($char eq ')' || $char eq ']') { $depth-- if $depth > 0 }
        elsif ($char eq '{' && $depth == 0) { return $index }
        elsif ($char eq '}' && $depth == 0) { return undef }
    }
    return undef;
}

# outside($offset, \@spans): whether an offset lies outside every [open, close] span.
sub outside {
    my ($offset, $spans) = @_;
    for my $span (@$spans) {
        return 0 if $offset > $span->[0] && $offset < $span->[1];
    }
    return 1;
}

# drains($string, $name, $from, $to, \@nested): whether the text between two offsets, outside the nested groups,
# takes children back from the group called `name`.
sub drains {
    my ($string, $name, $from, $to, $nested) = @_;
    my $quoted = quotemeta $name;
    my $part = substr($string, $from, $to - $from);
    while ($part =~ /(?<![A-Za-z0-9_])$quoted\s*\.\s*(?:next|nextResult|waitForAll|reduce)\s*\(|(?<![A-Za-z0-9_.])for\s+(?:try\s+)?await\s+[^{}]*?\bin\s+$quoted(?![A-Za-z0-9_])/ga) {
        return 1 if outside($from + $-[0], $nested);
    }
    return 0;
}

return {
    id => 'L22',
    bases => ['Sources', 'Tests'],
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^(?:Sources|Tests)/} },
    scan => sub {
        my ($file) = @_;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        return ([]) unless $string =~ /TaskGroup/;
        my $rel = $file->rel;
        my $remedy = ($rel =~ m{^Sources/} && index($rel, $TIME_FOLDER) != 0) ? $TRACKED_REMEDY : $PLAIN_REMEDY;
        my @groups = groups($string);
        my %reported;
        my @findings;
        for my $group (grep { !$_->{discarding} } @groups) {
            my ($open, $close, $name) = @$group{qw(open close name)};
            my @nested = map { [$_->{open}, $_->{close}] }
                grep { $_->{open} > $open && $_->{open} < $close } @groups;
            my $own_drain = drains($string, $name, $open, $close, \@nested);
            my $body = substr($string, $open, $close - $open);
            my @loops;
            while ($body =~ /$LOOP/g) {
                my $start = $open + $-[0];
                my $keyword = $1;
                next unless outside($start, \@nested);
                next if $keyword eq 'while' && substr($string, 0, $start) =~ /\}\s*\z/;
                my $body_open = header_end($string, $start + length $keyword);
                next unless defined $body_open && $body_open < $close;
                my $header = substr($string, $start, $body_open - $start);
                my $kind = ($keyword eq 'for' && $header =~ /\Afor\s+(?:try\s+)?await\b/a)
                    || ($keyword eq 'while' && $header =~ /(?<![A-Za-z0-9_])await\b/a) ? 'async' : 'bounded';
                push @loops, { start => $start, open => $body_open, close => Lint::SwiftText::matching($string, $body_open), kind => $kind };
            }
            next unless @loops;
            my $quoted = quotemeta $name;
            while ($body =~ /(?<![A-Za-z0-9_])$quoted\s*\.\s*(addTask(?:UnlessCancelled)?)\b/ga) {
                my ($at, $call) = ($open + $-[0], $1);
                next unless outside($at, \@nested);
                for my $loop (grep { $at > $_->{open} && $at < $_->{close} } @loops) {
                    my $fine = $loop->{kind} eq 'async'
                        ? drains($string, $name, $loop->{start}, $loop->{close}, \@nested)
                        : $own_drain;
                    next if $fine;
                    next if $reported{$at}++;
                    my $line = Lint::SwiftText::line_of($text, $at);
                    my $message = ($loop->{kind} eq 'async' ? $ASYNC_MESSAGE : $BOUNDED_MESSAGE) . $remedy;
                    my $function = Lint::SwiftText::function_before($string, $at);
                    push @findings, {
                        line => $line, order => scalar @findings,
                        text => Lint::finding('L22', $file->rel, $line, "`$name.$call` in $function, $message"),
                        path => $file->rel, symbol => $function,
                    };
                    last;
                }
            }
        }
        @findings = sort { $a->{line} <=> $b->{line} || $a->{order} <=> $b->{order} } @findings;
        return (\@findings);
    },
};
