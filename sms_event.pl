#!/usr/local/bin/perl
use strict;
use warnings;
use POSIX 'strftime';
use File::Basename qw(dirname basename);
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempfile);
use Sys::Hostname qw(hostname);
use Encode qw(decode encode FB_CROAK);
use Fcntl qw(O_RDWR O_CREAT LOCK_EX);

# Logs are written as uucp:dialer with 0600 permissions after migration.
# umask 0077 ensures new files created by this script are never world-readable.
umask(0077);

my @ALLOW_PHONES = ("79991234567", "79992345678");
my $COMMAND_CHAR = "#";

my $COMMAND_SECRET = '';
if (open(my $sf, '<', '/usr/local/etc/smsd.secret')) {
    $COMMAND_SECRET = <$sf> // '';
    close $sf;
    $COMMAND_SECRET =~ s/^\s+|\s+$//g;
}

my $SEND_BACK_REPORT = "YES";
my $MAX_SMS_LENGTH = 900;
my $MAX_LOG_LENGTH = 2000;
my $SENDSMS = "/usr/local/bin/sendsms";
my $MAX_LOG_SIZE_KB = 512;
my $LOG_BACKUP_COUNT = 7;
my $USE_GZIP = "NO";
my $MAX_OUTPUT_BYTES = 65536;

# Single source of truth for SMS-triggerable commands.
# Must match case branches in smstools_configd_wrapper.sh and the
# execute_<cmd> actions in actions_smstools.conf / sudoers.d/smstools.
my @ALLOWED_COMMANDS = ("date", "uptime", "reboot");

my $RATE_DIR = "/var/log/smstools/rate";
my $RATE_MAX = 20;
my $RATE_WINDOW = 3600;
my $RATE_MIN_INTERVAL = 2;

my $SMS_LOG = "/var/log/smstools/sms.log";
my $CTRL_LOG = "/var/log/smstools/smsctrl.log";
my $COMMAND_LOG = "/var/log/smstools/sms_commands.log";

# OPNsense configd bridge. If present, whitelisted SMS commands are executed
# through configd (execute_<cmd>) instead of a local shell.
my $CONFIGCTL = "/usr/local/sbin/configctl";

my $HOSTNAME = hostname();
$HOSTNAME =~ s/\..*//;

sub which {
    my ($cmd) = @_;
    for my $dir (split /:/, $ENV{PATH} // '') {
        next unless length $dir;
        my $p = "$dir/$cmd";
        return $p if -f $p && -x $p;
    }
    return undef;
}

sub sanitize_log {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/[\x00-\x1f\x7f]/./g;
    return $s;
}

sub sanitize_output {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/[\x00-\x09\x0b-\x1f\x7f]/./g;
    return $s;
}

# Normalize to a UTF-8 byte string (UTF8 flag off) so length() and substr()
# operate on bytes, matching what sendsms and the log files expect.
sub to_utf8_bytes {
    my ($s) = @_;
    return '' unless defined $s;
    return utf8::is_utf8($s) ? encode('UTF-8', $s, FB_CROAK) : $s;
}

# Truncate a UTF-8 byte string to at most $max bytes without cutting
# through the middle of a multi-byte character.
sub truncate_utf8_bytes {
    my ($s, $max) = @_;
    return '' unless defined $s;
    return $s if length($s) <= $max;
    my $cut = $max;
    while ($cut > 0) {
        my $b = ord(substr($s, $cut, 1));
        if (($b & 0xC0) == 0x80) {
            $cut--;
        } else {
            last;
        }
    }
    return substr($s, 0, $cut);
}

sub log_message {
    my ($msg) = @_;
    my $ts = strftime("%b %d %Y %H:%M:%S", localtime);
    open(my $fh, '>>', $CTRL_LOG) or return;
    print $fh $ts . " " . $HOSTNAME . " " . sanitize_log($msg) . "\n";
    close $fh;
}

sub rotate_logs {
    my ($logfile) = @_;
    return unless -f $logfile && !-l $logfile;

    my $lockfile = "$logfile.rotate.lock";
    open(my $lock, '>>', $lockfile) or return;
    flock($lock, LOCK_EX) or do { close $lock; return; };

    my $limit = $MAX_LOG_SIZE_KB * 1024;
    my $size = -s $logfile // 0;
    if ($size <= $limit) { close $lock; return; }

    log_message("Rotating log: $logfile (" . int($size / 1024) . "KB)");

    my $ts = strftime("%Y%m%d_%H%M%S", localtime);
    my $archive = "$logfile.$ts";
    my $ok = 0;

    if ($USE_GZIP eq "YES") {
        my $gzip = which('gzip');
        if ($gzip) {
            my $pid = fork();
            if (defined $pid) {
                if ($pid == 0) {
                    open(STDOUT, '>', "$archive.gz") or exit 1;
                    open(STDERR, '>', '/dev/null');
                    exec($gzip, '-c', $logfile);
                    exit 127;
                }
                waitpid($pid, 0);
                if (($? >> 8) == 0) { $archive .= ".gz"; $ok = 1; }
            }
        }
    }

    if (!$ok) {
        if (!copy($logfile, $archive)) {
            log_message("ERROR: backup failed: $!");
            close $lock;
            return;
        }
    }

    if (open(my $fh, '>', $logfile)) { close $fh; }
    else { log_message("ERROR: truncate failed: $!"); close $lock; return; }

    # No chown/chmod here: the file was created by this process (uucp:dialer)
    # and new files inherit ownership from the running user. umask(0077)
    # guarantees 0600 on creation.

    cleanup_old_backups($logfile);
    close $lock;
}

sub cleanup_old_backups {
    my ($logfile) = @_;
    my $dir = dirname($logfile);
    my $base = basename($logfile);

    opendir(my $dh, $dir) or return;
    my @all = readdir($dh);
    closedir $dh;

    my @backups = map { "$dir/$_" }
                  grep { /^\Q$base\E\.\d{8}_\d{6}(?:\.gz)?$/ } @all;
    return unless @backups;

    @backups = sort { -M $b <=> -M $a } @backups;
    for (my $i = $LOG_BACKUP_COUNT; $i < @backups; $i++) {
        if (unlink $backups[$i]) {
            log_message("Removed old backup: $backups[$i]");
        } else {
            log_message("WARN: unlink failed: $backups[$i]: $!");
        }
    }
}

sub decode_ucs2 {
    my ($raw) = @_;
    my $out = eval { encode('UTF-8', decode('UCS-2BE', $raw, FB_CROAK)) };
    return defined $out ? $out : undef;
}

sub parse_sms_file {
    my ($file) = @_;
    my %r = (
        sender        => '',
        body          => '',
        raw_body      => '',
        is_ucs2       => 0,
        decode_failed => 0,
        headers       => [],
    );

    open(my $fh, '<', $file) or return \%r;
    binmode $fh;
    local $/;
    my $content = <$fh>;
    close $fh;
    $content = '' unless defined $content;

    my ($head, $body) = split /\r?\n\r?\n/, $content, 2;
    $head //= '';
    $body //= '';

    $r{is_ucs2} = 1 if $head =~ /Alphabet:\s*UCS2/;

    for my $line (split /\r?\n/, $head) {
        if ($line =~ /^From:\s*(.+)$/) {
            my $s = $1;
            $s =~ s/^\s+|\s+$//g;
            $r{sender} = $s;
        }
        push @{$r{headers}}, $line if $line =~ /^(?:Received|Sent|Subject):/;
    }

    $r{raw_body} = $body;

    if ($r{is_ucs2} && length $body) {
        my $decoded = decode_ucs2($body);
        if (defined $decoded) {
            $r{body} = $decoded;
        } else {
            $r{decode_failed} = 1;
            $r{body} = '';
        }
    } else {
        $r{body} = $body;
    }

    return \%r;
}

sub redact_secret {
    my ($s) = @_;
    return $s unless defined $s && length $s;
    return $s unless length $COMMAND_SECRET;
    $s =~ s/\Q$COMMAND_SECRET\E/[REDACTED]/g;
    return $s;
}

sub log_sms {
    my ($r) = @_;
    my $ts = strftime("%b %d %Y %H:%M:%S", localtime);

    open(my $fh, '>>', $SMS_LOG) or return;
    print $fh "====== SMS received: $ts ======\n";
    print $fh "From: " . sanitize_log($r->{sender}) . "\n" if length $r->{sender};
    print $fh sanitize_log($_) . "\n" for @{$r->{headers}};

    if ($r->{decode_failed}) {
        print $fh "\nMessage body:\n[UCS2 decode failed; hex dump]\n";
        my $raw = $r->{raw_body};
        for (my $i = 0; $i < length $raw; $i += 16) {
            my $chunk = substr($raw, $i, 16);
            my $hex = unpack('H*', $chunk);
            $hex =~ s/(.{2})/$1 /g;
            print $fh sprintf("%04x: %-48s\n", $i, $hex);
        }
    } elsif (length $r->{body}) {
        my $body = redact_secret($r->{body});
        print $fh "\nMessage body:\n" . sanitize_output($body);
    } else {
        print $fh "\n[No message body]\n";
    }
    print $fh "\n";
    close $fh;
}

sub kill_tree {
    my ($pid) = @_;
    kill('KILL', -$pid);
    kill('KILL', $pid);
}

# Legacy shell execution path. Used only when configctl is not available
# (non-OPNsense / Linux). $cmd is guaranteed to be one of @ALLOWED_COMMANDS:
# an exact string match, no shell metacharacters can enter here.
sub safe_execute_shell {
    my ($cmd) = @_;
    my $timeout = ($cmd =~ /\b(?:ping|curl|wget|nc)\b/) ? 30 : 60;

    pipe(my $r, my $w) or return "ERROR: pipe: $!";
    my $pid = fork();
    if (!defined $pid) {
        close $r; close $w;
        return "ERROR: fork: $!";
    }
    if ($pid == 0) {
        close $r;
        setpgrp(0, 0);
        open(STDIN, '<', '/dev/null');
        open(STDOUT, '>&', $w);
        open(STDERR, '>&', $w);
        close $w;
        exec('/bin/sh', '-c', $cmd);
        exit 127;
    }
    close $w;

    return _capture_child($pid, $r, $timeout);
}

# OPNsense configd execution path. Invokes `configctl smstools execute_<cmd>`,
# which runs the wrapper behind configd. The wrapper has its own case-based
# whitelist, so even if $cmd somehow got past Perl (it cannot), configd would
# reject it.
sub safe_execute_configd {
    my ($cmd) = @_;
    my $timeout = ($cmd =~ /\b(?:ping|curl|wget|nc)\b/) ? 30 : 60;

    pipe(my $r, my $w) or return "ERROR: pipe: $!";
    my $pid = fork();
    if (!defined $pid) {
        close $r; close $w;
        return "ERROR: fork: $!";
    }
    if ($pid == 0) {
        close $r;
        setpgrp(0, 0);
        open(STDIN, '<', '/dev/null');
        open(STDOUT, '>&', $w);
        open(STDERR, '>&', $w);
        close $w;
        exec('sudo', '-n', $CONFIGCTL, 'smstools', "execute_$cmd");
        exit 127;
    }
    close $w;

    my $raw = _capture_child($pid, $r, $timeout);
    return $raw if $raw =~ /^ERROR:/;

    # The wrapper returns the raw command output on success, or a JSON error
    # envelope on rejection. Try to parse defensively.
    my $data = eval {
        require JSON::PP;
        JSON::PP->new->utf8->decode($raw);
    };
    if (defined $data && ref($data) eq 'HASH') {
        if ($data->{ok}) {
            return defined $data->{output} ? $data->{output}
                 : defined $data->{executed} ? $data->{executed}
                 : $raw;
        }
        return "ERROR: " . ($data->{error} // "command rejected by configd");
    }
    return $raw;
}

sub _capture_child {
    my ($pid, $r, $timeout) = @_;
    my $output = '';
    my $truncated = 0;
    my $deadline = time() + $timeout;
    my $caught = '';

    eval {
        local $SIG{ALRM} = sub { die "TIMEOUT\n" };
        alarm($timeout);
        while (1) {
            if (time() >= $deadline) { $truncated = 2; last; }
            my $n = sysread($r, my $buf, 4096);
            if (!defined $n) { $caught = "read: $!"; last; }
            last if $n == 0;
            if (length($output) + $n > $MAX_OUTPUT_BYTES) {
                my $space = $MAX_OUTPUT_BYTES - length($output);
                $output .= substr($buf, 0, $space) if $space > 0;
                $truncated = 1;
                last;
            }
            $output .= $buf;
        }
        alarm(0);
    };
    $caught = $@ if $@;
    alarm(0);
    close $r;

    my $is_timeout = ($caught eq "TIMEOUT\n") || $truncated == 2;

    if ($is_timeout) {
        kill_tree($pid);
        waitpid($pid, 0);
        return "ERROR: timeout ($timeout seconds)";
    }
    if ($caught) {
        kill_tree($pid);
        waitpid($pid, 0);
        return "ERROR: $caught";
    }
    kill_tree($pid) if $truncated == 1;
    waitpid($pid, 0);
    my $exit = $? >> 8;

    $output .= "\n... [truncated at $MAX_OUTPUT_BYTES bytes]" if $truncated == 1;
    $output = "Exit: $exit\n" . $output if $exit != 0;
    return $output;
}

sub safe_execute {
    my ($cmd) = @_;
    if (-x $CONFIGCTL) {
        return safe_execute_configd($cmd);
    }
    return safe_execute_shell($cmd);
}

sub check_rate_limit {
    my ($phone) = @_;

    my $safe = $phone;
    $safe =~ s/[^0-9A-Za-z+]//g;
    return 1 if $safe eq '';

    if (!-d $RATE_DIR || -l $RATE_DIR) {
        mkdir($RATE_DIR, 0700);
    }
    return 1 unless -d $RATE_DIR && !-l $RATE_DIR;

    my $file = "$RATE_DIR/$safe";
    my $now = time();

    sysopen(my $fh, $file, O_RDWR | O_CREAT, 0600) or return 1;
    flock($fh, LOCK_EX) or do { close $fh; return 1; };

    seek($fh, 0, 0);
    my @stamps;
    while (my $line = <$fh>) {
        chomp $line;
        push @stamps, $line if $line =~ /^\d+$/;
    }

    @stamps = grep { $_ >= $now - $RATE_WINDOW } @stamps;

    my $deny = 0;
    if (@stamps) {
        $deny = 1 if $now - $stamps[-1] < $RATE_MIN_INTERVAL;
        $deny = 1 if @stamps >= $RATE_MAX;
    }

    if (!$deny) {
        push @stamps, $now;
        seek($fh, 0, 0);
        truncate($fh, 0);
        print $fh join("\n", @stamps) . "\n";
    }

    close $fh;
    return !$deny;
}

sub send_sms {
    my ($phone, $msg) = @_;

    if (!-x $SENDSMS) {
        log_message("ERROR: $SENDSMS not executable");
        return 0;
    }

		# Capture stderr to a temp file so failures from sendsms are not lost.
		# Directory is provisioned by smsd-init.sh (uucp:dialer, 0750).
		# UNLINK => 1: stderr is already copied into log_message(), so the
		# temp file is removed as soon as the filehandle is closed.
	my ($efh, $errfile);
	eval {
    ($efh, $errfile) = tempfile(
        'sendsms_err.XXXXXXXX',
        DIR    => '/var/log/smstools',
        UNLINK => 1,
    );
};
	if (!defined $efh) {
    log_message("ERROR: tempfile for sendsms stderr failed: $@");
    return 0;
}

    my $pid = fork();
    if (!defined $pid) {
        log_message("ERROR: fork: $!");
        close $efh;
        return 0;
    }
    if ($pid == 0) {
        open(STDIN,  '<', '/dev/null');
        open(STDOUT, '>', '/dev/null');
        open(STDERR, '>&', $efh) or exit 126;
        close $efh;
        # Reset umask so sendsms creates the outgoing spool file with group
        # access (0660) instead of inheriting 0600 from umask(0077).
        umask(0007);
        exec($SENDSMS, $phone, $msg);
        exit 127;
    }
    waitpid($pid, 0);
    my $exit = $? >> 8;

    my $err = '';
    seek($efh, 0, 0);
    {
        local $/;
        $err = <$efh> // '';
    }
    close $efh;

    waitpid($pid, 0);
    my $exit = $? >> 8;

    my $err = '';
    if (open(my $rfh, '<', $errfile)) {
        local $/;
        $err = <$rfh> // '';
        close $rfh;
    }
    unlink $errfile;

    if ($exit != 0) {
        $err = sanitize_log($err);
        $err =~ s/\s+$//;
        if (length $err > 300) {
            $err = truncate_utf8_bytes($err, 300) . "... [truncated]";
        }
        log_message("ERROR: sendsms exit=$exit" . (length $err ? ": $err" : " (no stderr)"));
        return 0;
    }
    return 1;
}

sub process_received {
    my ($r, $file) = @_;

    my $phone = $r->{sender};
    if (!length $phone) {
        log_message("ERROR: no sender in $file");
        return 0;
    }

    if ($phone !~ /^\+?\d{10,15}$/) {
        log_message("INFO: service SMS from '" . sanitize_log($phone) . "'");
        return 1;
    }

    my $norm = $phone;
    $norm =~ s/^\+//;

    my $allowed = 0;
    for my $p (@ALLOW_PHONES) {
        my $pn = $p;
        $pn =~ s/^\+//;
        if ($pn eq $norm) { $allowed = 1; last; }
    }

    if (!$allowed) {
        log_message("BLOCKED: unauthorized sender " . sanitize_log($phone));
        return 1;
    }

    log_message("Authorized SMS from " . sanitize_log($phone));

    if ($r->{decode_failed}) {
        log_message("ERROR: UCS2 decode failed for SMS from " . sanitize_log($phone));
        return 1;
    }

    my $command = '';
    if (length $COMMAND_SECRET) {
        if ($r->{body} =~ /\Q$COMMAND_CHAR\E\s*(\S+)\s+([^\n]+)/
            && $1 eq $COMMAND_SECRET) {
            $command = $2;
            $command =~ s/^\s+|\s+$//g;
        } else {
            log_message("SECURITY: bad/missing command secret from " . sanitize_log($phone));
            return 1;
        }
    } else {
        if ($r->{body} =~ /\Q$COMMAND_CHAR\E([^\n]+)/) {
            $command = $1;
            $command =~ s/^\s+|\s+$//g;
        }
    }

    if (!length $command) {
        log_message("WARN: no command in SMS from " . sanitize_log($phone));
        return 1;
    }

    if (!check_rate_limit($norm)) {
        log_message("RATE LIMIT: " . sanitize_log($phone));
        return 1;
    }

    # Whitelist enforcement. This is the only path to execution.
    # $command must be an exact string match against @ALLOWED_COMMANDS.
    my $whitelisted = 0;
    for my $c (@ALLOWED_COMMANDS) {
        if ($c eq $command) { $whitelisted = 1; last; }
    }
    if (!$whitelisted) {
        log_message("SECURITY: blocked command '" . sanitize_log($command) . "' from " . sanitize_log($phone));
        return 1;
    }

    my $output = safe_execute($command);
    $output = to_utf8_bytes($output);
    $output = redact_secret($output);

    my $ts = strftime("%b %d %Y %H:%M:%S", localtime);
    my $log_out = $output;
    if (length($log_out) > $MAX_LOG_LENGTH) {
        $log_out = truncate_utf8_bytes($log_out, $MAX_LOG_LENGTH) . "... [truncated]";
    }

    if (open(my $cf, '>>', $COMMAND_LOG)) {
        print $cf "=== $ts ===\n";
        print $cf "Sender: " . sanitize_log($phone) . "\n";
        print $cf "Command: " . sanitize_log($command) . "\n";
        print $cf "Output (" . length($output) . " chars, logged " . length($log_out) . "):\n";
        print $cf sanitize_output($log_out) . "\n\n";
        close $cf;
    }

    if ($SEND_BACK_REPORT eq "YES") {
        my $sms = $output;
        my $truncated = 0;
        if (length($sms) > $MAX_SMS_LENGTH) {
            $sms = truncate_utf8_bytes($sms, $MAX_SMS_LENGTH);
            $truncated = 1;
        }
        $sms .= "... [truncated]" if $truncated;
        if (send_sms($phone, $sms)) {
            log_message("Reply sent to " . sanitize_log($phone) . " (" . length($sms) . " chars)");
        } else {
            log_message("ERROR: reply to " . sanitize_log($phone) . " failed");
        }
    }

    return 1;
}

# ---- Startup ----

# Warn if launched as root. After migration, smsd runs as uucp:dialer and
# this script must inherit that identity. Running as root creates root-owned
# logs and defeats privilege separation. Do not die: keep migration smooth.
if ($> == 0) {
    my $warn = "WARN: sms_event.pl running as root (uid=0); expected uucp:dialer";
    log_message($warn);
    print STDERR "$warn\n";
}

make_path(dirname($SMS_LOG), dirname($CTRL_LOG), dirname($COMMAND_LOG));

# Ensure log files exist. Ownership and mode are inherited from the running
# user (uucp:dialer) via umask(0077). No chown/chmod here: after migration
# wwwonly has no direct read access to any of these files.
for my $logfile ($SMS_LOG, $CTRL_LOG, $COMMAND_LOG) {
    sysopen(my $fh, $logfile, O_RDWR | O_CREAT, 0600) or next;
    close $fh;
}

rotate_logs($CTRL_LOG);
rotate_logs($COMMAND_LOG);
rotate_logs($SMS_LOG);

if (@ARGV < 2) {
    log_message("ERROR: usage: $0 <status> <file>");
    print STDERR "ERROR: usage: $0 <status> <file>\n";
    exit 1;
}

my ($status, $file) = @ARGV;

if (!-f $file) {
    log_message("ERROR: file not found: $file");
    print STDERR "ERROR: file not found: $file\n";
    exit 1;
}

if ($status eq 'RECEIVED') {
    my $parsed = parse_sms_file($file);
    log_sms($parsed);
    if (!process_received($parsed, $file)) {
        log_message("ERROR: processing failed");
        exit 1;
    }
}

log_message("Completed status=$status");
exit 0;
