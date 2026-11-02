#!/usr/bin/perl
# Fabric lint engine (BB 1.7). scripts/lint.sh parses the arguments, takes the run folder's locks and execs this
# engine, which runs every selected rule of scripts/lint/rules/ in one pass over the tree:
#
# - One walk of Sources/ and Tests/ lists the Swift files (and the Python files under Tests/), with Fixtures/
#   folders excluded by their root-relative path, in byte order.
# - Each file is read once, by one of a fixed number of forked workers, which builds only the views the file's
#   rules need (scripts/lint/lib/Lint/Views.pm) and hands the file to every rule that examines it.
# - The few external tools (swift package, swift format, jq, git) start before the scan, run beside it, and are
#   collected after it. Their number depends on the rules selected, never on the number of files.
# - Findings are records sorted into the order the former bash script printed them in, so the output is
#   byte-identical to it (scripts/lint/parity.sh).
#
# Every failure of the machinery (a worker that dies, a file that cannot be read, a tool that fails, a rule that
# examined no file while its folder holds Swift files) is an internal error: exit 70, never "clean". The stderr
# line `lint: read N files once, started K tools` reports the work done, which lint's tests pin.
#
# Exit status: 0 clean, 1 findings, 64 bad arguments, 70 internal error.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::RealBin/lib";
use File::Glob qw(bsd_glob);
use POSIX ();
use Storable qw(nstore retrieve);
use Lint::Views;
use Lint::Lists;
use Lint::RunFolder;

# The number of forked workers that read the files. Fixed, so a run's process count never depends on the tree.
my $WORKERS = 8;
# The phase of the findings about a rule's allowlist and debt entries: after every finding of the rule itself.
my $LIST_PHASE = 1_000_000;

my %opt = (rules => 'all', base => 'develop', rule_dirs => [], skip_rules => '', build_args => []);
my $parent = $$;
my @errors;

# usage_error($message): a bad argument, exit 64.
sub usage_error {
    print STDERR "lint: $_[0]\n";
    exit 64;
}

while (@ARGV) {
    my $arg = shift @ARGV;
    if ($arg eq '--root') { $opt{root} = shift @ARGV }
    elsif ($arg eq '--own-root') { $opt{own_root} = shift @ARGV }
    elsif ($arg eq '--work') { $opt{work} = shift @ARGV }
    elsif ($arg eq '--rules') { $opt{rules} = shift @ARGV }
    elsif ($arg eq '--cache-path') { $opt{cache_path} = shift @ARGV }
    elsif ($arg eq '--scratch-path') { $opt{scratch_path} = shift @ARGV }
    elsif ($arg eq '--rule-dir') { push @{ $opt{rule_dirs} }, shift @ARGV }
    elsif ($arg eq '--base') { $opt{base} = shift @ARGV }
    elsif ($arg eq '--changed') { $opt{changed} = 1 }
    elsif ($arg eq '--gate') { $opt{gate} = 1 }
    elsif ($arg eq '--list-rules') { $opt{list_rules} = 1 }
    elsif ($arg eq '--debt-owner') { $opt{debt_owner} = shift @ARGV }
    elsif ($arg eq '--skip-rules') { $opt{skip_rules} = shift @ARGV }
    elsif ($arg eq '--package-json') { $opt{package_json} = shift @ARGV }
    elsif ($arg eq '--symbol-graphs') { $opt{symbol_graphs} = shift @ARGV }
    elsif ($arg eq '--graph-build') { $opt{graph_build} = shift @ARGV }
    elsif ($arg eq '--build-arg') { push @{ $opt{build_args} }, shift @ARGV }
    else { usage_error("unknown argument $arg") }
}

# The run folder belongs to this run: it goes when the engine ends, whatever the outcome. Its run.lock goes last and
# nothing in the deletion dies (Lint::RunFolder), so a concurrent run's sweep never takes the folder while it is
# still in use and the exit status stays the run's own.
END {
    if ($$ == $parent && defined $opt{work} && -d $opt{work}) {
        my $status = $?;
        Lint::RunFolder::remove_run_folder($opt{work});
        $? = $status;
    }
}
$SIG{INT} = $SIG{TERM} = $SIG{HUP} = sub { exit 70 };

# ---------------------------------------------------------------------------------------------------------------
# Helpers shared with the rule modules.
package Lint;

# The checked root and the run context, set by the engine before any rule runs.
our ($ROOT, %CONTEXT);

# finding($rule, $path, $line, $message): the text of one finding, `L<n> <path>:<line>: <message>`.
sub finding {
    my ($rule, $path, $line, $message) = @_;
    return "$rule $path:$line: $message";
}

# hits(\@lines, $regex): the 1-based numbers of the lines that match.
sub hits {
    my ($lines, $regex) = @_;
    my @numbers;
    for my $index (0 .. $#$lines) {
        push @numbers, $index + 1 if $lines->[$index] =~ $regex;
    }
    return @numbers;
}

# pattern($ere): a POSIX extended regular expression of the former grep calls as a Perl regex. ASCII semantics
# (/a), bytes in and out; every pattern of the rules is written so Perl reads it as grep -E did.
sub pattern {
    my ($ere) = @_;
    return qr/$ere/a;
}

# slurp($path): the bytes of a file, or undef when it cannot be read.
sub slurp {
    my ($path) = @_;
    open(my $fh, '<:raw', $path) or return undef;
    local $/;
    my $content = <$fh>;
    close $fh;
    return defined $content ? $content : '';
}

# path_list($name): the old-style path list scripts/<name> of the checked root, read once per run.
my %path_lists;
sub path_list {
    my ($name) = @_;
    $path_lists{$name} //= Lint::Lists::path_list("$Lint::ROOT/scripts/$name");
    return $path_lists{$name};
}

# characters($text, $count): the first `count` characters of a tool's message (UTF-8 when it decodes as UTF-8,
# bytes otherwise), as the former script's `${MESSAGE:0:count}` gave them.
sub characters {
    my ($text, $count) = @_;
    my $copy = $text;
    if (utf8::decode($copy)) {
        my $cut = substr($copy, 0, $count);
        utf8::encode($cut);
        return $cut;
    }
    return substr($text, 0, $count);
}

# ---------------------------------------------------------------------------------------------------------------
# One source file as the rules see it: its lines (without their newlines) and lazily built views.
package Lint::File;

sub new { my ($class, %fields) = @_; return bless {%fields}, $class }
sub rel { $_[0]{rel} }
sub kind { $_[0]{kind} }
sub key { $_[0]{key} }
sub walk { $_[0]{walk} }
sub lines { $_[0]{lines} }
sub code { $_[0]{code} //= Lint::Views::code_lines($_[0]{lines}) }
sub nostr { $_[0]{nostr} //= Lint::Views::nostr_lines($_[0]->code) }
sub stripped { $_[0]{stripped} //= Lint::Views::stripped_lines($_[0]{lines}) }
sub l16 { $_[0]{l16} //= Lint::Views::split_lines($_[0]{lines}) }
sub python { $_[0]{python} //= Lint::Views::python_lines($_[0]{lines}) }

# ---------------------------------------------------------------------------------------------------------------
# The tools of one tool job: each run forks and execs one command with its output in files of the run folder.
package Lint::Tools;

sub new {
    my ($class, $work, $job) = @_;
    return bless { work => $work, job => $job, started => 0, errors => [], step => 0 }, $class;
}

# run($argv, okmax => N, merge => 0|1, stdin => FILE): runs a command and waits for it. Exit statuses up to okmax
# are normal; anything higher is an internal error that carries the command's standard error. With merge, standard
# error is appended to the output file afterwards. Returns { ok, status, out, err }.
sub run {
    my ($self, $argv, %options) = @_;
    my $okmax = $options{okmax} // 0;
    my $step = ++$self->{step};
    my $out = "$self->{work}/tool.$self->{job}.$step.out";
    my $err = "$self->{work}/tool.$self->{job}.$step.err";
    $self->{started}++;
    my $pid = fork;
    if (!defined $pid) {
        push @{ $self->{errors} }, ["cannot start $argv->[0]: $!", ''];
        return { ok => 0, status => -1, out => $out, err => $err };
    }
    if ($pid == 0) {
        open(STDOUT, '>', $out) or POSIX::_exit(126);
        open(STDERR, '>', $err) or POSIX::_exit(126);
        if (defined $options{stdin}) { open(STDIN, '<', $options{stdin}) or POSIX::_exit(126) }
        { no warnings 'exec'; exec { $argv->[0] } @$argv; }
        POSIX::_exit(127);
    }
    waitpid($pid, 0);
    my $status = ($? & 127) ? 128 + ($? & 127) : $? >> 8;
    if ($status > $okmax || !-f $out || !-f $err) {
        push @{ $self->{errors} }, ["$argv->[0] exited with status $status (limit $okmax)", Lint::slurp($err) // ''];
        return { ok => 0, status => $status, out => $out, err => $err };
    }
    if ($options{merge}) {
        my $text = Lint::slurp($err);
        open(my $fh, '>>', $out) or do {
            push @{ $self->{errors} }, ["cannot merge the output of $argv->[0]", ''];
            return { ok => 0, status => $status, out => $out, err => $err };
        };
        print $fh $text;
        close $fh;
    }
    return { ok => 1, status => $status, out => $out, err => $err };
}

# run_parallel(\@argvs, okmax => N): runs every command at once and waits for all of them; the results, in the order
# of the commands, are those of run(). A job uses it for independent commands of one stage (L6's jq calls).
sub run_parallel {
    my ($self, $argvs, %options) = @_;
    my $okmax = $options{okmax} // 0;
    my (@results, %index_of);
    for my $index (0 .. $#$argvs) {
        my $argv = $argvs->[$index];
        my $step = ++$self->{step};
        my $out = "$self->{work}/tool.$self->{job}.$step.out";
        my $err = "$self->{work}/tool.$self->{job}.$step.err";
        $self->{started}++;
        $results[$index] = { ok => 0, status => -1, out => $out, err => $err, argv => $argv };
        my $pid = fork;
        if (!defined $pid) {
            push @{ $self->{errors} }, ["cannot start $argv->[0]: $!", ''];
            next;
        }
        if ($pid == 0) {
            open(STDOUT, '>', $out) or POSIX::_exit(126);
            open(STDERR, '>', $err) or POSIX::_exit(126);
            { no warnings 'exec'; exec { $argv->[0] } @$argv; }
            POSIX::_exit(127);
        }
        $index_of{$pid} = $index;
    }
    for my $pid (keys %index_of) {
        waitpid($pid, 0);
        my $result = $results[ $index_of{$pid} ];
        my $status = ($? & 127) ? 128 + ($? & 127) : $? >> 8;
        $result->{status} = $status;
        if ($status > $okmax || !-f $result->{out} || !-f $result->{err}) {
            push @{ $self->{errors} }, ["$result->{argv}[0] exited with status $status (limit $okmax)", Lint::slurp($result->{err}) // ''];
            next;
        }
        $result->{ok} = 1;
    }
    delete $_->{argv} for @results;
    return @results;
}

# ---------------------------------------------------------------------------------------------------------------
package main;

my $ENGINE_DIR = $FindBin::RealBin;

# load_rules(@folders): every rule module (L<n>.pm) of the folders, ordered by number. A module returns its rule
# as a hash: id, wants, scan, finish, tools, bases, whole_tree, lists, prepare. `lists` is { allow, debt, folders,
# owners }: owners, when present, are the packages that may own the rule's debt entries.
sub load_rules {
    my @rules;
    my %seen;
    for my $folder (@_) {
        opendir(my $dh, $folder) or do { print STDERR "lint: internal error: cannot read the rules in $folder\n"; exit 70 };
        my @names = sort grep { /^L[0-9]+\.pm$/ } readdir $dh;
        closedir $dh;
        for my $name (@names) {
            my $rule = do "$folder/$name";
            if (ref $rule ne 'HASH' || !defined $rule->{id}) {
                my $why = $@ || $! || 'it does not return a rule';
                print STDERR "lint: internal error: cannot load the rule $folder/$name: $why\n";
                exit 70;
            }
            if ($seen{ $rule->{id} }++) {
                print STDERR "lint: internal error: two rules are called $rule->{id}\n";
                exit 70;
            }
            ($rule->{number}) = $rule->{id} =~ /^L([0-9]+)$/;
            $rule->{own} = $folder eq "$ENGINE_DIR/rules" ? 1 : 0;
            push @rules, $rule;
        }
    }
    return sort { $a->{number} <=> $b->{number} } @rules;
}

my @all_rules = load_rules("$ENGINE_DIR/rules", @{ $opt{rule_dirs} });

if ($opt{list_rules}) {
    print "$_->{id}\n" for @all_rules;
    exit 0;
}

defined $opt{root} && defined $opt{work} or usage_error('the engine needs --root and --work (run scripts/lint.sh)');
our $ROOT;
$ROOT = $opt{root};
$Lint::ROOT = $ROOT;

my @rules;
if ($opt{rules} eq 'all') {
    @rules = @all_rules;
} else {
    my %wanted = map { $_ => 1 } grep { $_ ne '' } split /,/, $opt{rules};
    my %known = map { $_->{id} => 1 } @all_rules;
    my @unknown = sort grep { !$known{$_} } keys %wanted;
    usage_error("unknown rule " . join(', ', @unknown) . "; known rules: " . join(' ', map { $_->{id} } @all_rules)) if @unknown;
    @rules = grep { $wanted{ $_->{id} } } @all_rules;
}
# --skip-rules LIST: the selected rules but these; scripts/test.sh lints every rule but L6 before its build and L6 on
# the build's symbol graphs after it. An unknown id is a usage error, as in --rules.
if ($opt{skip_rules} ne '') {
    my %skipped = map { $_ => 1 } grep { $_ ne '' } split /,/, $opt{skip_rules};
    my %known = map { $_->{id} => 1 } @all_rules;
    my @unknown = sort grep { !$known{$_} } keys %skipped;
    usage_error("unknown rule " . join(', ', @unknown) . "; known rules: " . join(' ', map { $_->{id} } @all_rules)) if @unknown;
    @rules = grep { !$skipped{ $_->{id} } } @rules;
}

# --debt-owner PACKAGE: lists the debt entries of the selected rules that the package owns (the first word of the
# reason, `path  # C-NET: why`) and nothing else: no file is scanned. Exit 0 when the package owns none, 1 when it
# owns some (its migration is not done), 64 when no selected rule names the package among its owners, so a misspelt
# package never reads as "nothing left".
if (defined $opt{debt_owner}) {
    my $owner = $opt{debt_owner};
    my %known = map { $_ => 1 } map { @{ $_->{lists}{owners} || [] } } grep { $_->{lists} } @rules;
    usage_error("--debt-owner $owner: no selected rule has debt that package can own; owners: "
        . join(' ', sort keys %known)) unless $known{$owner};
    my $count = 0;
    for my $rule (grep { $_->{lists} && $_->{lists}{debt} } @rules) {
        for my $entry (@{ Lint::Lists::entry_list($ROOT, "scripts/debt/$rule->{id}.txt") }) {
            my $entry_owner = Lint::Lists::entry_owner($entry);
            next unless defined $entry_owner && $entry_owner eq $owner;
            print STDOUT Lint::finding($rule->{id}, $entry->{file}, $entry->{line}, "$entry->{key}  # $entry->{reason}") . "\n";
            $count++;
        }
    }
    STDOUT->flush;
    print STDERR "lint: $owner owns $count debt entr" . ($count == 1 ? 'y' : 'ies') . "\n";
    exit($count ? 1 : 0);
}

my $tools_started = 0;

# internal_error($message, $detail): records that the tooling failed, so the run can never end as clean.
sub internal_error {
    my ($message, $detail) = @_;
    push @errors, [$message, $detail // ''];
}

# ---------------------------------------------------------------------------------------------------------------
# Changed files (--changed): the paths that differ between the merge base of --base and the working tree, plus
# untracked files. Per-file rules examine only these; whole-tree rules still read everything they need.
my $changed;
if ($opt{changed}) {
    my $tools = Lint::Tools->new($opt{work}, 'changed');
    my $diff = $tools->run(['git', '-C', $ROOT, 'diff', '--name-only', '-z', '--no-renames', '--relative', '--merge-base', $opt{base}]);
    my $untracked = $tools->run(['git', '-C', $ROOT, 'ls-files', '-z', '--others', '--exclude-standard']);
    $tools_started += $tools->{started};
    internal_error(@$_) for @{ $tools->{errors} };
    $changed = {};
    for my $result ($diff, $untracked) {
        next unless $result->{ok};
        $changed->{$_} = 1 for grep { $_ ne '' } split /\0/, (Lint::slurp($result->{out}) // '');
    }
}

# ---------------------------------------------------------------------------------------------------------------
# The walk: Swift files under Sources/ and Tests/ and Python files under Tests/, outside Fixtures/ folders (and,
# for Python, __pycache__/), in the order find(1) visits them; symbolic links to folders are not followed.
my @walked;
sub walk_folder {
    my ($rel) = @_;
    opendir(my $dh, "$ROOT/$rel") or do { internal_error("cannot read the folder $rel: $!"); return };
    my @names = grep { $_ ne '.' && $_ ne '..' } readdir $dh;
    closedir $dh;
    for my $name (@names) {
        my $child = "$rel/$name";
        if (!-l "$ROOT/$child" && -d _) {
            next if $name eq 'Fixtures';
            walk_folder($child);
            next;
        }
        if ($name =~ /\.swift\z/) {
            push @walked, { rel => $child, kind => 'swift' };
        } elsif ($name =~ /\.py\z/ && $child =~ m{^Tests/} && $child !~ m{/__pycache__/}) {
            push @walked, { rel => $child, kind => 'py' };
        }
    }
}
for my $top ('Sources', 'Tests') {
    walk_folder($top) if !-l "$ROOT/$top" && -d "$ROOT/$top";
}
for my $index (0 .. $#walked) { $walked[$index]{walk} = $index }
my @files = sort { $a->{rel} cmp $b->{rel} } @walked;
for my $index (0 .. $#files) { $files[$index]{key} = $index }

my %context = (
    root => $ROOT, own_root => $opt{own_root} // $ROOT, work => $opt{work}, cache_path => $opt{cache_path},
    scratch_path => $opt{scratch_path}, changed => $changed, files => \@files, package_json => $opt{package_json},
    symbol_graphs => $opt{symbol_graphs}, graph_build => $opt{graph_build}, build_args => $opt{build_args},
);
%Lint::CONTEXT = %context;

# Which rules examine which file; a file no selected rule examines is never read.
my (%wanted_count, @to_read);
for my $file (@files) {
    my @indexes;
    for my $index (0 .. $#rules) {
        my $rule = $rules[$index];
        next unless $rule->{wants} && $rule->{wants}->($file->{rel}, $file->{kind});
        next if $changed && !$rule->{whole_tree} && !$changed->{ $file->{rel} };
        push @indexes, $index;
        $wanted_count{$index}++;
    }
    next unless @indexes;
    $file->{rules} = \@indexes;
    push @to_read, $file;
}

# Rules load their lists before the workers fork, so each list is read once.
for my $rule (@rules) { $rule->{prepare}->(\%context) if $rule->{prepare} }

# ---------------------------------------------------------------------------------------------------------------
# Tool jobs: each rule's tools run in a forked job beside the scan; the job stores its results for the parent.
my @jobs;
for my $index (0 .. $#rules) {
    my $rule = $rules[$index];
    next unless $rule->{tools};
    for my $job ($rule->{tools}->(\%context)) {
        my $name = "$rule->{id}-$job->{name}";
        my $store = "$opt{work}/job.$name.sto";
        my $pid = fork;
        if (!defined $pid) { internal_error("cannot start the tool job $name: $!"); next }
        if ($pid == 0) {
            my $tools = Lint::Tools->new($opt{work}, $name);
            my $result = eval { $job->{run}->($tools, \%context) };
            my $failure = $@;
            my $stored = eval {
                nstore({ result => $result, started => $tools->{started}, errors => $tools->{errors}, failure => $failure }, $store);
                1;
            };
            POSIX::_exit($stored ? 0 : 3);
        }
        push @jobs, { rule => $index, name => $job->{name}, label => $name, pid => $pid, store => $store };
    }
}

# ---------------------------------------------------------------------------------------------------------------
# Workers: worker k reads the files i with i % WORKERS == k and runs their rules.
my @workers;
for my $worker (0 .. $WORKERS - 1) {
    my $shard = "$opt{work}/shard.$worker";
    my $pid = fork;
    if (!defined $pid) { internal_error("cannot start worker $worker: $!"); next }
    if ($pid == 0) {
        if (defined $ENV{FABRIC_LINT_KILL_WORKER} && $ENV{FABRIC_LINT_KILL_WORKER} eq "$worker") {
            kill 'KILL', $$;
        }
        my %result = (findings => [], facts => {}, examined => {}, errors => [], read => 0);
        my $seq = 0;
        for (my $i = $worker; $i < @to_read; $i += $WORKERS) {
            my $entry = $to_read[$i];
            my $content = Lint::slurp("$ROOT/$entry->{rel}");
            if (!defined $content) {
                push @{ $result{errors} }, "cannot read $entry->{rel}: $!";
                next;
            }
            $result{read}++;
            my @lines = split /\n/, $content, -1;
            pop @lines if @lines && $lines[-1] eq '';
            my $file = Lint::File->new(%$entry, lines => \@lines);
            for my $index (@{ $entry->{rules} }) {
                my $rule = $rules[$index];
                $result{examined}{$index}++;
                my ($found, $facts) = $rule->{scan} ? $rule->{scan}->($file, \%context) : ([], undef);
                for my $finding (@{ $found || [] }) {
                    push @{ $result{findings} }, [
                        $index, $finding->{phase} // 0, $finding->{key} // $entry->{key}, $seq++, $finding->{text},
                        $finding->{path}, $finding->{symbol},
                    ];
                }
                push @{ $result{facts}{$index} }, [$entry->{key}, $entry->{rel}, $facts] if defined $facts;
            }
        }
        my $stored = eval { nstore(\%result, $shard); 1 };
        POSIX::_exit($stored ? 0 : 3);
    }
    push @workers, { index => $worker, pid => $pid, shard => $shard };
}

# exit_status_text($?): how a child ended, for an internal error.
sub exit_status_text {
    my ($raw) = @_;
    return ($raw & 127) ? "was killed by signal " . ($raw & 127) : "exited with status " . ($raw >> 8);
}

my (@findings, %facts, %examined);
my $files_read = 0;
for my $worker (@workers) {
    waitpid($worker->{pid}, 0);
    if ($? != 0) {
        internal_error("worker $worker->{index} " . exit_status_text($?));
        next;
    }
    my $shard = eval { retrieve($worker->{shard}) };
    if (!$shard) {
        internal_error("cannot read the results of worker $worker->{index}");
        next;
    }
    push @findings, @{ $shard->{findings} };
    internal_error($_) for @{ $shard->{errors} };
    $files_read += $shard->{read};
    for my $index (keys %{ $shard->{facts} }) { push @{ $facts{$index} }, @{ $shard->{facts}{$index} } }
    $examined{$_} += $shard->{examined}{$_} for keys %{ $shard->{examined} };
}
for my $index (keys %facts) { @{ $facts{$index} } = sort { $a->[0] <=> $b->[0] } @{ $facts{$index} } }

my %job_results;
for my $job (@jobs) {
    waitpid($job->{pid}, 0);
    if ($? != 0) {
        internal_error("tool job $job->{label} " . exit_status_text($?));
        next;
    }
    my $stored = eval { retrieve($job->{store}) };
    if (!$stored) {
        internal_error("cannot read the results of tool job $job->{label}");
        next;
    }
    $tools_started += $stored->{started};
    $job->{errors} = $stored->{errors};
    if ($stored->{failure}) {
        internal_error("tool job $job->{label} failed: $stored->{failure}");
        next;
    }
    $job_results{ $job->{rule} }{ $job->{name} } = { result => $stored->{result}, errors => $stored->{errors} };
}

# ---------------------------------------------------------------------------------------------------------------
# Rules that decide after the scan (cross-file facts, tool output), the guards, and the list mechanics.
my $seq = 1 << 40;
my %rule_errors;
for my $index (0 .. $#rules) {
    my $rule = $rules[$index];
    my @rule_errors;
    my %finish = (
        %context,
        facts => $facts{$index} || [],
        jobs => $job_results{$index} || {},
        error => sub { push @rule_errors, [@_] },
    );
    # Tool errors print in the rule's place, before the rule's own conclusions, as the former script printed them.
    for my $job (@jobs) {
        next unless $job->{rule} == $index && $job->{errors};
        push @rule_errors, @{ $job->{errors} };
    }
    if ($rule->{finish}) {
        for my $finding (@{ $rule->{finish}->(\%finish) || [] }) {
            push @findings, [
                $index, $finding->{phase} // 0, $finding->{key} // 0, $seq++, $finding->{text},
                $finding->{path}, $finding->{symbol},
            ];
        }
    }
    if ($rule->{wants}) {
        my $wanted = $wanted_count{$index} // 0;
        my $seen = $examined{$index} // 0;
        if ($seen != $wanted && !@errors) {
            push @rule_errors, ["rule $rule->{id} examined $seen of the $wanted files it wants"];
        }
        if ($wanted == 0 && !$changed) {
            for my $base (@{ $rule->{bases} || [] }) {
                if (holds_swift("$ROOT/$base")) {
                    push @rule_errors, ["rule $rule->{id} examined no file although $base holds Swift files"];
                }
            }
        }
    }
    $rule_errors{$index} = \@rule_errors;
}

# holds_swift($folder): whether a folder holds a Swift file within six levels outside Fixtures/ folders; an
# independent check of the walk for the zero-files guard.
sub holds_swift {
    my ($folder) = @_;
    return 0 unless -d $folder;
    my $pattern = '';
    for my $depth (1 .. 6) {
        $pattern .= '/*';
        for my $path (bsd_glob(quotemeta($folder) . "$pattern.swift")) {
            next if substr($path, length $folder) =~ m{/Fixtures/};
            return 1;
        }
    }
    return 0;
}

# Allowlists and debt (rules that declare `lists`): a finding with a path that an allowlist entry matches is
# lifted, then one that a debt entry matches; entries without a reason, stale entries and, with --gate, debt
# entries the base lacks are findings of the rule. A rule of scripts/lint/rules/ that the base has neither the module
# nor the debt list of is being introduced: its debt list is the seed that comes with it, so --gate takes it whole
# (the next change can only shrink it). Rules of --rule-dir are always gated.
my %base_debt;
if ($opt{gate}) {
    my @gated = grep { $_->{lists} && $_->{lists}{debt} } @rules;
    my @asked = map {
        (["scripts/debt/$_->{id}.txt", $_], $_->{own} ? (["scripts/lint/rules/$_->{id}.pm", $_]) : ())
    } @gated;
    if (@asked) {
        my $tools = Lint::Tools->new($opt{work}, 'gate');
        my $verify = $tools->run(['git', '-C', $ROOT, 'rev-parse', '--verify', '--quiet', "$opt{base}^{commit}"]);
        if ($verify->{ok}) {
            my $input = "$opt{work}/gate.in";
            open(my $fh, '>', $input) or internal_error("cannot write $input");
            print $fh "$opt{base}:$_->[0]\n" for @asked;
            close $fh;
            my $batch = $tools->run(['git', '-C', $ROOT, 'cat-file', '--batch'], stdin => $input);
            if ($batch->{ok}) {
                my $text = Lint::slurp($batch->{out}) // '';
                my %on_base;
                for my $ask (@asked) {
                    my $file = $ask->[0];
                    if ($text =~ s/\A[0-9a-f]+ blob ([0-9]+)\n//) {
                        my $size = $1;
                        $on_base{$file} = substr($text, 0, $size);
                        substr($text, 0, $size + 1) = '';
                    } elsif ($text !~ s/\A[^\n]* missing\n//) {
                        internal_error("unreadable answer of git cat-file for $file");
                    }
                }
                for my $rule (@gated) {
                    my $file = "scripts/debt/$rule->{id}.txt";
                    next if !defined $on_base{$file} && $rule->{own} && !defined $on_base{"scripts/lint/rules/$rule->{id}.pm"};
                    $base_debt{$file} = Lint::Lists::entry_keys($on_base{$file} // '');
                }
            }
        } else {
            @{ $tools->{errors} } = ();
            internal_error("--gate base $opt{base} is not a commit of $ROOT");
        }
        $tools_started += $tools->{started};
        internal_error(@$_) for @{ $tools->{errors} };
    }
}

my @kept;
my %by_rule;
push @{ $by_rule{ $_->[0] } }, $_ for @findings;
for my $index (0 .. $#rules) {
    my $rule = $rules[$index];
    my $list = $by_rule{$index} || [];
    if (!$rule->{lists}) { push @kept, @$list; next }
    my $id = $rule->{id};
    my $allow = $rule->{lists}{allow} ? Lint::Lists::entry_list($ROOT, "scripts/allow/$id.txt") : [];
    my $debt = $rule->{lists}{debt} ? Lint::Lists::entry_list($ROOT, "scripts/debt/$id.txt") : [];
    my %used;
    FINDING: for my $finding (@$list) {
        my ($path, $symbol) = @$finding[5, 6];
        if (defined $path) {
            for my $entry (@$allow, @$debt) {
                if (Lint::Lists::entry_matches($entry, $path, $symbol)) {
                    $used{$entry}++;
                    next FINDING;
                }
            }
        }
        push @kept, $finding;
    }
    my $order = 0;
    for my $entry (@$allow, @$debt) {
        my $kind = $entry->{file} =~ m{^scripts/allow/} ? 'allowlist' : 'debt';
        my @problems;
        push @problems, "$kind entry $entry->{key} has no reason; write `path[:symbol]  # reason`" unless defined $entry->{reason};
        push @problems, "$kind entry $entry->{key} names a folder; $id takes files only" if $entry->{folder} && !$rule->{lists}{folders};
        if ($kind eq 'debt' && $rule->{lists}{owners} && defined $entry->{reason}) {
            my $owner = Lint::Lists::entry_owner($entry);
            my %owners = map { $_ => 1 } @{ $rule->{lists}{owners} };
            push @problems, "debt entry $entry->{key} names no owning package; start its reason with one of "
                . join(' ', @{ $rule->{lists}{owners} }) . ' and a colon' unless defined $owner && $owners{$owner};
        }
        my $judged = !$changed || (!$entry->{folder} && $changed->{ $entry->{path} });
        if (!$used{$entry} && $judged) {
            push @problems, $kind eq 'allowlist'
                ? "stale allowlist entry $entry->{key}: it lifts no finding of $id; delete it"
                : "stale debt entry $entry->{key}: the debt is paid; delete it";
        }
        if ($kind eq 'debt' && $opt{gate} && $base_debt{ $entry->{file} } && !$base_debt{ $entry->{file} }{ $entry->{key} }) {
            push @problems, "debt entry $entry->{key} is not on $opt{base}; debt only shrinks";
        }
        for my $problem (@problems) {
            push @kept, [$index, $LIST_PHASE + ($kind eq 'debt' ? 1 : 0), $entry->{line}, $order++,
                Lint::finding($id, $entry->{file}, $entry->{line}, $problem)];
        }
    }
}

@kept = sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] || $a->[2] <=> $b->[2] || $a->[3] <=> $b->[3] } @kept;

# ---------------------------------------------------------------------------------------------------------------
# Output: findings on stdout; internal errors, the work line and the summary on stderr.
for my $index (0 .. $#rules) {
    for my $error (@{ $rule_errors{$index} || [] }) { push @errors, $error }
}
for my $error (@errors) {
    print STDERR "lint: internal error: $error->[0]\n";
    print STDERR $error->[1] if defined $error->[1] && $error->[1] ne '';
}
print STDOUT "$_->[4]\n" for @kept;
print STDERR "lint: read $files_read files once, started $tools_started tools\n";
if (@errors) {
    print STDERR "lint: " . scalar(@errors) . " internal error(s); the run proves nothing\n";
    exit 70;
}
if (@kept) {
    print STDERR "lint: " . scalar(@kept) . " finding(s)\n";
    exit 1;
}
print STDERR "lint: clean\n";
exit 0;
