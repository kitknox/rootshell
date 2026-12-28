//
//  AgentImageLog.swift
//  rootshell
//
//  The images a coding agent has looked at or made, from the session log it
//  keeps on its host. The log holds the pictures themselves, so one that was
//  since overwritten or deleted can still be shown. One script finds the
//  pane's agent, its log, and what was added since the last look.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// One picture in an agent's log.
nonisolated struct AgentImage: Equatable, Sendable {
    let log: String
    /// Where its line starts, and which picture of that line it is.
    let offset: Int64
    let index: Int
    let date: Date
    let size: Int64
    /// The same for the same picture.
    let tag: String
    /// Set when the log names a copy the agent keeps instead of holding it.
    let copy: String?
    /// What the agent opened or wrote; empty for a picture with no file.
    let path: String

    var name: String {
        path.isEmpty ? String(localized: "Image", comment: "Name of an image that has none") : (path as NSString).lastPathComponent
    }
}

nonisolated enum AgentImageLog {
    struct Listing: Equatable, Sendable {
        let log: String
        /// Where the next look starts.
        let next: Int64
        /// The host's clock.
        let now: Date
        let images: [AgentImage]
    }

    enum Reply: Equatable, Sendable {
        case listing(Listing)
        case noAgent
        case noPerl
    }

    /// `needles` are `NAME=value` pairs, one of which the pane's processes have
    /// in their environment.
    static func listCommand(
        needles: [String], title: String, screen: [String], log: String, from offset: Int64, nonce: String
    ) -> String {
        command(["list", nonce, title, screen.joined(separator: "\n"), log, "\(offset)"] + needles, nonce: nonce)
    }

    /// Phrases from the screen that would be in the log word for word. Agents
    /// wrap and style their text, so each is from the middle of one row.
    static func phrases(in rows: [String]) -> [String] {
        rows.compactMap { row in
            let run = row.split { !($0.isASCII && ($0.isLetter || $0.isNumber || " ,'-".contains($0))) }.max { $0.count < $1.count } ?? ""
            let words = run.split(separator: " ")
            return words.count >= 4 && run.count >= 20 ? words.prefix(8).joined(separator: " ") : nil
        }.suffix(20)
    }

    /// Parts of pictures, answered in this order.
    static func readCommand(_ parts: [(image: AgentImage, range: Range<Int64>)], nonce: String) -> String {
        command(["get", nonce] + parts.flatMap { image, range in
            [image.copy == nil ? "D" : "P", image.copy ?? image.log, "\(image.offset)", "\(image.index)", "\(range.lowerBound)", "\(range.count)"]
        }, nonce: nonce)
    }

    private static func command(_ arguments: [String], nonce: String) -> String {
        LoginShellCommand.runInPOSIXShell("""
            exec 2>/dev/null
            PATH="$PATH:/usr/bin:/bin"
            command -v perl >/dev/null || { echo '\(nonce) P'; echo '\(nonce) E'; exit 0; }
            exec perl -e \(LoginShellCommand.singleQuoted(script)) \(arguments.map(LoginShellCommand.singleQuoted).joined(separator: " "))
            """)
    }

    /// Nil when the reply was cut short.
    static func parseListing(_ data: Data, nonce: String) -> Reply? {
        var listing: (log: String, next: Int64, now: Date)?
        var images: [AgentImage] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if line == "\(nonce) P" { return .noPerl }
            if line == "\(nonce) X" { return .noAgent }
            if line == "\(nonce) E" { return listing.map { .listing(Listing(log: $0.log, next: $0.next, now: $0.now, images: images)) } }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if fields.first == "\(nonce) S", fields.count == 4, let now = TimeInterval(fields[1]), let next = Int64(fields[2]) {
                listing = (fields[3], next, Date(timeIntervalSince1970: now))
            } else if fields.first == "\(nonce) I", fields.count == 9, let log = listing?.log, let offset = Int64(fields[1]),
                      let index = Int(fields[2]), let time = TimeInterval(fields[3]), let size = Int64(fields[5]), size > 0 {
                images.append(AgentImage(
                    log: log, offset: offset, index: index, date: Date(timeIntervalSince1970: time), size: size, tag: fields[6],
                    copy: fields[4] == "P" ? fields[7] : nil, path: fields[8]))
            }
        }
        return nil
    }

    /// The parts in the reply, as many as arrived whole. One the host no longer
    /// has is empty.
    static func parseParts(_ data: Data, nonce: String) -> [Data] {
        var parts: [Data] = []
        var rest = data[...]
        let marker = Data("\(nonce) D ".utf8)
        while let start = rest.range(of: marker), let end = rest[start.upperBound...].firstIndex(of: 0x0A),
              let count = Int(String(decoding: rest[start.upperBound..<end], as: UTF8.self)), count >= 0,
              rest.endIndex - end > count {
            parts.append(rest[(end + 1)..<(end + 1 + count)])
            rest = rest[(end + 1 + count)...]
        }
        return parts
    }

    /// Perl, since nothing else that hosts have reads a 70 MB log in well under
    /// a second. Core language only: minimal installs lack the modules.
    private static let script = #"""
use strict; no warnings; binmode STDOUT; $| = 1;
$ENV{PATH} = ($ENV{PATH} // '') . ':/usr/bin:/bin:/usr/sbin:/sbin';
my $mode = shift;
sub bytes64 { my $s = shift; $s =~ tr#A-Za-z0-9+/##cd; $s =~ tr#A-Za-z0-9+/# -_#; join '', map { unpack 'u', chr(32 + int(length($_) * 3 / 4)) . $_ } $s =~ /(.{1,60})/gs }
sub utf { my $c = chr shift; utf8::encode($c); $c }
sub text { my $s = shift; $s =~ s/\\u([dD][89abAB]..)\\u([dD][c-fC-F]..)/utf(0x10000 + ((hex($1) & 0x3ff) << 10) + (hex($2) & 0x3ff))/ge; $s =~ s/\\u([0-9a-fA-F]{4})/utf(hex $1)/ge; $s =~ s/\\(.)/$1/gs; $s =~ s#^file://[^/]*## && $s =~ s/%([0-9a-fA-F]{2})/chr hex $1/ge; $s =~ s/[\0-\x1f\x7f]//g; $s }
if ($mode eq 'get') {
  my $N = shift;
  while (my ($kind, $file, $off, $n, $from, $len) = splice @ARGV, 0, 6) {
    my $b = '';
    if (open my $f, '<', $file) {
      binmode $f; seek $f, $kind eq 'P' ? $from : $off, 0;
      if ($kind eq 'P') { read $f, $b, $len }
      else { my ($l, $i) = (scalar(<$f>), 0); while ($l =~ /"(?:data|image_url)":"(?:data:[^",]*,)?([A-Za-z0-9+\/=]{64,})"/g) { if ($i++ == $n) { my $s = int($from / 3); $b = substr bytes64(substr $1, $s * 4, int(($from + $len + 2) / 3) * 4 - $s * 4), $from - $s * 3, $len; last } } }
    }
    print "$N D ", length $b, "\n$b\n";
  }
  exit;
}
my ($N, $title, $screen, $file, $off, @need) = @ARGV;
sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $s = <$f>; $s }
sub newest { (sort { (stat $b)[9] <=> (stat $a)[9] } @_)[0] }
sub env { my $p = shift; my $e = -r "/proc/$p/environ" ? slurp("/proc/$p/environ") : join "\0", split ' ', `ps -wwE -o command= -p $p`; "\0$e\0" }
sub fds { my $p = shift; -d "/proc/$p/fd" ? map({ readlink $_ } glob "/proc/$p/fd/*") : map({ /^n(.*)/ ? $1 : () } split /\n/, `lsof -a -p $p -Fn 2>/dev/null`) }
sub dir { my $p = shift; readlink("/proc/$p/cwd") || (map { /^n(.*)/ ? $1 : () } split /\n/, `lsof -a -p $p -d cwd -Fn 2>/dev/null`)[0] }
# Of several logs, the one that has what is on the pane's screen: two phrases
# of it at least, and more than the others.
sub onscreen {
  my @words = split /\n/, $screen; return if !@words; my @score;
  for my $log (@_) { open my $f, '<', $log or next; binmode $f; my $size = -s $f; seek $f, $size - 16e6, 0 if $size > 16e6; local $/; my $s = <$f>; push @score, [scalar(grep { index($s, $_) >= 0 } @words), $log] }
  @score = sort { $b->[0] <=> $a->[0] } @score; $score[0][0] > 1 && $score[0][0] > ($score[1] ? $score[1][0] : 0) ? $score[0][1] : undef;
}
sub epoch { my ($y, $m, $d, $h, $i, $s) = $_[0] =~ /(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)/ or return 0; $y-- if $m <= 2; my $e = int($y / 400); my $o = $y - $e * 400; my $j = int((153 * ($m + ($m > 2 ? -3 : 9)) + 2) / 5) + $d - 1; (($e * 146097 + $o * 365 + int($o / 4) - int($o / 100) + $j - 719468) * 24 + $h) * 3600 + $i * 60 + $s }
sub plain { my $s = lc shift; $s =~ s/[^a-z0-9]+//g; $s }
my @procs;
my @ps = split /\n/, `ps -axo pid=,stat=,tty=,etime=,command= 2>/dev/null`;
for (@ps) {
  my ($p, $stat, $tty, $t, $c) = /^\s*(\d+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(.*)/ or next; next if $tty =~ /^\?/ || $p == $$;
  my @w = split ' ', $c; my ($agent) = map { m#(?:^|/)(claude|codex|pi|omp|agy)(?:\.js)?$# ? $1 : () } @w[0 .. ($#w < 1 ? $#w : 1)];
  next unless $agent; my ($d, $h, $m, $s) = $t =~ /^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+)$/;
  push @procs, { agent => $agent, pid => $p, front => $stat =~ /\+/, tty => $tty, start => time - ((($d || 0) * 24 + ($h || 0)) * 60 + $m) * 60 - $s, cmd => $c };
}
# The pane's own process, by what its environment says: first its own token, then
# this very SSH connection. When that leaves several, or a multiplexer hands one
# pane's environment to all, or it says nothing, only the one whose log is on the
# pane's screen.
my (@mine, $unproven);
# A need is one or more NAME=value lines; a value that ends in a comma goes on.
sub has {
  my ($p, $n) = @_; $p->{env} //= env($p->{pid}); (my $e = $p->{env}) =~ tr/ /\0/;
  for (split /\n/, $n) { (my $v = $_) =~ tr/ /\0/; return 0 if index($e, "\0$v" . ($v =~ /,$/ ? '' : "\0")) < 0 } 1;
}
for my $n (@need) { @mine = grep { has($_, $n) && ($n !~ /^LC_/ || $_->{env} !~ /\0(?:ROOTPLEX|REX)_BLOCK_ID=/) } @procs; last if @mine }
# These count from one again in every server.
$unproven = 1 if $need[0] =~ /^TMUX_PANE=/ || $need[0] =~ /^HERDR_PANE_ID=/ && 1 < grep { m#(?:^|[\s/])herdr\s(?:.*\s)?server\b# } @ps;
if (!@mine && $ENV{SSH_CONNECTION} && $need[0] =~ /^LC_/) {
  @mine = grep { has($_, "SSH_CONNECTION=$ENV{SSH_CONNECTION}") && $_->{env} !~ /\0(?:LC_ROOTSHELL_PANE|ROOTPLEX_BLOCK_ID|REX_BLOCK_ID)=/ } @procs;
  $unproven = 1 if @mine > 1;
}
$unproven ||= grep { $need[0] =~ /^LC_/ && $_->{env} =~ /\0(?:TMUX|STY|ZELLIJ)=/ } @mine;
if (!@mine && $screen =~ /\n/) { $unproven = 1; @mine = sort { $b->{start} <=> $a->{start} } @procs; splice @mine, 8 if @mine > 8 }
# Whether a session that began then is this process's first one: right after it
# started, and no other in the folder started at about the same time. A later one
# could be of a process that is gone by now.
sub opened {
  my ($p, $at) = @_; my $w = dir($p->{pid});
  abs($at - $p->{start}) <= 15 && 1 == grep { $_->{agent} eq $p->{agent} && abs($_->{start} - $p->{start}) <= 15 && dir($_->{pid}) eq $w } @procs;
}
my @logs;
for my $p (@mine) {
  my $e = $p->{env} // env($p->{pid}); my $home = sub { $e =~ /\0$_[0]=([^\0]+)\0/ ? $1 : $_[1] };
  my $H = $home->('HOME', $ENV{HOME});
  my ($log, $called, $agent) = ('', '', $p->{agent});
  if ($agent eq 'claude') {
    my $d = $home->('CLAUDE_CONFIG_DIR', "$H/.claude"); my $s = slurp("$d/sessions/$p->{pid}.json");
    my ($id) = $s =~ /"sessionId":"([^"]+)"/; ($called) = $s =~ /"name":"([^"]+)"/;
    ($log) = glob "$d/projects/*/$id.jsonl" if $id;
  } elsif ($agent eq 'codex') {
    my $d = $home->('CODEX_HOME', "$H/.codex"); my $w = dir($p->{pid}); my $id;
    $log = newest(grep { m#/rollout-[^/]*\.jsonl$# } fds($p->{pid}));
    if (!$log) {
      # Most windows share a background process, which has every loaded session open.
      my %open; for my $s (map { /^\s*(\d+)\s.*(?:^|[\/\s])codex\b.*\bapp-server\b/ ? $1 : () } @ps) { $open{$_} = 1 for grep { m#/rollout-[^/]*\.jsonl$# } fds($s) }
      my @mine = grep { open my $h, '<', $_; my $l = <$h>; $l =~ /"cwd":"\Q$w\E"/ && $l !~ /"thread_source":"(?:subagent|guardian)/ } keys %open;
      ($id) = $p->{cmd} =~ /([0-9a-f]{8}-[0-9a-f-]{27})/;
      my $uuid = sub { $_[0] =~ /([0-9a-f]{8}-[0-9a-f-]{27})\.jsonl$/ ? $1 : '' };
      if (@mine > 1) {
        my %name; for (split /\n/, slurp("$d/session_index.jsonl")) { $name{$1} = plain(text($2)) if /"id":"([^"]+)","thread_name":"((?:[^"\\]|\\.)*)"/ }
        my @named = grep { plain($title) ne '' && ($name{$uuid->($_)} // '') eq plain($title) } @mine;
        # A session is locked when its window loads it.
        my $loaded = sub { (stat "$d/thread-writer-locks/" . $uuid->($_[0]) . ".lock")[9] // 0 };
        ($log) = @named == 1 ? @named : onscreen(@mine);
        ($log) = grep { $id && $uuid->($_) eq $id } @mine if !$log;
        ($log) = sort { $loaded->($a) <=> $loaded->($b) } grep { opened($p, $loaded->($_)) } @mine if !$log;
      } elsif (@mine && opened($p, (stat "$d/thread-writer-locks/" . $uuid->($mine[0]) . ".lock")[9] // 0)) { $log = $mine[0] }
      ($log) = glob "$d/sessions/*/*/*/rollout-*-$id.jsonl" if !$log && $id;
    }
  } elsif ($agent eq 'agy') {
    my %ids = map { m#/antigravity-cli/(?:brain|presence)/([0-9a-f-]{36})# ? ($1 => 1) : () } fds($p->{pid});
    my @l = grep { -f } map { "$H/.gemini/antigravity-cli/brain/$_/.system_generated/logs/transcript.jsonl" } keys %ids; $log = @l > 1 && onscreen(@l) || newest(@l);
  } elsif ($agent eq 'omp') {
    (my $t = $p->{tty}) =~ s#/#-#g; $t = "tty$t" if $t =~ /^s\d/; $log = (split /\n/, slurp("$H/.omp/agent/terminal-sessions/$t"))[1];
  } elsif ($agent eq 'pi') {
    my $w = dir($p->{pid}); (my $s = $w) =~ s#^/##; $s =~ s#[/\\:]#-#g; my $d = $home->('PI_CODING_AGENT_DIR', "$H/.pi/agent");
    $log = do { my @l = grep { (stat $_)[9] >= $p->{start} - 5 } glob "$d/sessions/--$s--/*.jsonl";
      my $began = sub { open my $h, '<', $_[0] or return 0; my $l = <$h>; $l =~ /"timestamp":"([^"]+)"/ ? epoch($1) : 0 };
      onscreen(@l) || (sort { $began->($b) <=> $began->($a) } grep { opened($p, $began->($_)) } @l)[0] };
  }
  push @logs, [$log, $called, $agent, $p->{front}] if $log && -r $log;
}
if ($unproven) { my $l = onscreen(map { $_->[0] } @logs); @logs = grep { $l && $_->[0] eq $l } @logs }
# A multiplexer the pane runs can hold several.
my ($best) = grep { plain($title) ne '' && plain($_->[1]) eq plain($title) } @logs;
if (!$best && @logs > 1) { my $l = onscreen(map { $_->[0] } @logs); ($best) = grep { $_->[0] eq $l } @logs if $l }
# Or run one behind another.
if (!$best) { my @front = grep { $_->[3] } @logs; ($best) = @logs == 1 ? @logs : @front == 1 ? @front : () }
my ($log, $agent) = $best ? @$best[0, 2] : ();
if (!$log) { print "$N X\n$N E\n"; exit }
$off = 0 if $log ne $file;
open my $f, '<', $log or exit; binmode $f;
# Relative paths are from the folder the session started in.
my $w; for (1 .. 5) { my $l = <$f> // last; ($w) = $l =~ /"cwd":"((?:[^"\\]|\\.)*)"/ and last } $w = text($w // ''); seek $f, $off, 0;
my (%path, @queue, @out, $end); $end = $off;
my $ext = qr/\.(?:png|jpe?g|gif|webp|heic|bmp|tiff?|svg)/i;
sub size64 { my $l = length $_[0]; my $p = $_[0] =~ /(=+)$/ ? length $1 : 0; int(($l - $p) * 3 / 4) }
while (my $l = <$f>) {
  my $at = $end; last if substr($l, -1) ne "\n"; $end += length $l;
  my $head = substr($l, 0, 400); my ($t) = $l =~ /"(?:timestamp|created_at)":"([^"]+)"/; $t = epoch($t);
  my @im;
  if ($agent eq 'claude' || $agent eq 'pi' || $agent eq 'omp') {
    if ($l =~ /"type":"(?:tool_use|toolCall)"/) {
      while ($l =~ /"type":"(?:tool_use|toolCall)","id":"([^"]+)","name":"[^"]+","(?:input|arguments)":\{[^{}]*?"(?:file_)?path":"((?:[^"\\]|\\.)*$ext)"/g) { $path{$1} = [text($2), $at] }
    }
    next unless $t && index($l, '"type":"image"') >= 0 && $l =~ /"tool_result"|"toolResult"/;
    my ($id) = $l =~ /"(?:tool_use_id|toolCallId)":"([^"]+)"/; my $p = delete $path{$id}; my ($n, %seen) = (0);
    while ($l =~ /"data":"([^"]*)"/g) {
      my $d = \$1; if ($$d =~ /^blob:sha256:([0-9a-f]{64})/) { my $h = $1; my ($b) = map { glob "$_/blobs/$h*" } $log =~ m#^(.*)/sessions/#; push @im, ['P', -s $b, substr($h, 0, 24), 0, $b, $p && $p->[0]] if $b; next }
      next if length $$d < 64; my $tag = substr($$d, -24); push @im, ['D', size64($$d), $tag, $n, '', $p && $p->[0]] unless $seen{$tag}++; $n++;
    }
  } elsif ($agent eq 'codex') {
    if ($l =~ /"type":"ImageView"[^{}]*"path":"((?:[^"\\]|\\.)*)"/) { push @queue, [text($1), $at]; next }
    if ($l =~ /"type":"UserMessage"/) { @queue = (); next }
    # The image itself follows in the tool's output.
    if ($l =~ /"kind":"image_gen|"type":"ImageGeneration"/ && $l =~ /"saved_?[pP]ath(?:_uri|Uri)?":"((?:[^"\\]|\\.)+)"/) { push @queue, [text($1), $at]; next }
    if (index($l, 'data:image/') >= 0 && $head =~ /tool_call_output|function_call_output/) {
      my $n = 0; while ($l =~ /"image_url":"data:image\/[^",]*,([A-Za-z0-9+\/=]{64,})"/g) { push @im, ['D', size64($1), substr($1, -24), $n++, '', (shift @queue // [])->[0]] }
    }
  } elsif ($agent eq 'agy') {
    if ($l =~ /"tool_calls"/) { @queue = map { my $s = text($_); $s =~ s/^"|"$//g; [$s, $at] } $l =~ /"(?:Path|AbsolutePath|ImagePaths?|OutputPath)":"((?:[^"\\]|\\.)*)"/g }
    if ($l =~ /"media":\[(.*?)\]/) { my $m = $1; while ($m =~ /"uri":"((?:[^"\\]|\\.)*)"/g) { my $p = text($1); push @im, ['P', -s $p, $p, 0, $p, (shift @queue // [])->[0]] if -f $p } }
  }
  for my $i (@im) { my $p = $i->[5] // ''; $p = "$w/$p" if $p ne '' && $p !~ m#^[/~]#; push @out, join("\t", "$N I", $at, $i->[3], $t, $i->[0], $i->[1], $i->[2], $i->[4], $p) . "\n" }
}
# A request whose picture is still to come is read again with it.
for (values %path, @queue) { $end = $_->[1] if $_->[1] < $end && $end - $_->[1] < 4e6 }
print "$N S\t", time, "\t$end\t$log\n", splice(@out, @out > 500 ? -500 : 0), "$N E\n";
"""#
}
