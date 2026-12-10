#!/usr/local/bin/perl
use strict;
use warnings;
use POSIX 'strftime';
use File::Basename qw(dirname basename);
use File::Copy qw(copy);
use File::Path qw(make_path);
use Sys::Hostname qw(hostname);
use Encode qw(decode FB_CROAK);
use Fcntl qw(O_RDWR O_CREAT LOCK_EX);

umask(0027);

# ============ CONFIGURATION ============
my @ALLOW_PHONES = ("79991234567", "79991234568");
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
my $COMMAND_MODE = "LIST";    # "ALL" or "LIST"
my $MAX_LOG_SIZE_KB = 512;
my $LOG_BACKUP_COUNT = 7;
my $USE_GZIP = "NO";
my $MAX_OUTPUT_BYTES = 65536;

my @ALLOWED_COMMANDS = ();
# For LIST mode:
@ALLOWED_COMMANDS = ("date", "uptime", "reboot");

my $RATE_DIR = "/var/tmp/sms_rate";
my $RATE_MAX = 20;         # max commands
my $RATE_WINDOW = 3600;    # within seconds
my $RATE_MIN_INTERVAL = 2; # not more than 1 command per N seconds

my $SMS_LOG = "/var/tmp/sms.log";
my $CTRL_LOG = "/var/log/smsctrl.log";
my $COMMAND_LOG = "/var/log/sms_commands.log";

my $HOSTNAME = hostname();
$HOSTNAME =~ s/\..*//;

# ============ HELPERS ============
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

sub log_message {
    my ($msg) = @_;
    my $ts = strftime("%b %d %Y %H:%M:%S", localtime);
    open(my $fh, '>>', $CTRL_LOG) or return;
    print $fh $ts . " " . $HOSTNAME . " " . sanitize_log($msg) . "\n";
    close $fh;
}

# ============ LOG ROTATION ============
sub rotate_logs {
    my ($logfile) = @_;
    return unless -f $logfile;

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

    # Defense-in-depth: re-apply owner/group/mode after truncation in case
    # rotation is ever changed to unlink+create.
    my $gid  = ($logfile eq $SMS_LOG) ? getgrnam('wwwonly') : getgrnam('wheel');
    my $mode = ($logfile eq $SMS_LOG) ? 0640 : 0600;
    chown(0, $gid, $logfile) if defined $gid;
    chmod($mode, $logfile);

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

# ============ SMS PARSING ============
sub parse_sms_file {
    my ($file) = @_;
    my %r = (sender => '', body => '', is_ucs2 => 0, headers => []);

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
    $r{body} = $body;
    return \%r;
}

sub decode_ucs2 {
    my ($body) = @_;
    my $out = eval { decode('UCS-2', $body, FB_CROAK) };
    return defined $out ? $out : undef;
}

sub redact_secret {
    my ($s) = @_;
    return $s unless defined $s && length $s;
    return $s unless length $COMMAND_SECRET;
    $s =~ s/\Q$COMMAND_SECRET\E/[SECRET-REDACTED]/g;
    return $s;
}

sub log_sms {
    my ($r) = @_;
    my $ts = strftime("%b %d %Y %H:%M:%S", localtime);

    open(my $fh, '>>', $SMS_LOG) or return;
    print $fh "====== SMS received: $ts ======\n";
    print $fh "From: " . sanitize_log($r->{sender}) . "\n" if length $r->{sender};
    print $fh sanitize_log($_) . "\n" for @{$r->{headers}};

    # Redact command secret from body before writing to the world-readable
    # (wwwonly-readable) log, otherwise wwwonly can read the secret and use
    # it to spoof root commands via SMS.
    my $body = redact_secret($r->{body} // '');

    if (length $body) {
        print $fh "\nMessage body:\n";
        if ($r->{is_ucs2}) {
            my $decoded = decode_ucs2($body);
            if (defined $decoded) {
                print $fh $decoded;
            } else {
                print $fh "[UCS2 decode failed; hex dump]\n";
                for (my $i = 0; $i < length $body; $i += 16) {
                    my $chunk = substr($body, $i, 16);
                    my $hex = unpack('H*', $chunk);
                    $hex =~ s/(.{2})/$1 /g;
                    print $fh sprintf("%04x: %-48s\n", $i, $hex);
                }
            }
        } else {
            print $fh $body;
        }
    } else {
        print $fh "[No message body]\n";
    }
    print $fh "\n";
    close $fh;
}

# ============ SAFE EXECUTION ============
sub kill_tree {
    my ($pid) = @_;
    kill('KILL', -$pid);
    kill('KILL', $pid);
}

sub safe_execute {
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

# ============ RATE LIMIT ============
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

# ============ SEND SMS ============
sub send_sms {
    my ($phone, $msg) = @_;

    if (!-x $SENDSMS) {
        log_message("ERROR: $SENDSMS not executable");
        return 0;
    }

    my $pid = fork();
    if (!defined $pid) {
        log_message("ERROR: fork: $!");
        return 0;
    }
    if ($pid == 0) {
        open(STDIN, '<', '/dev/null');
        open(STDOUT, '>', '/dev/null');
        open(STDERR, '>', '/dev/null');
        exec($SENDSMS, $phone, $msg);
        exit 127;
    }
    waitpid($pid, 0);
    return ($? >> 8) == 0;
}

# ============ PROCESSING ============
sub cleanup_sms_file {
    my ($f) = @_;
    return unless -f $f && !-l $f;
    unlink $f or warn "Failed to delete $f: $!";
}

sub process_received {
    my ($r, $file) = @_;

    my $phone = $r->{sender};
    if (!length $phone) {
        log_message("ERROR: no sender in $file");
        cleanup_sms_file($file);
        return 0;
    }

    if ($phone !~ /^\+?\d{10,15}$/) {
        log_message("INFO: service SMS from '" . sanitize_log($phone) . "'");
        cleanup_sms_file($file);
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
        cleanup_sms_file($file);
        return 1;
    }

    log_message("Authorized SMS from " . sanitize_log($phone));

    my $command = '';
    if (length $COMMAND_SECRET) {
        if ($r->{body} =~ /\Q$COMMAND_CHAR\E\s*(\S+)\s+(\S.*?)\s*$/s
            && $1 eq $COMMAND_SECRET) {
            $command = $2;
        } else {
            log_message("SECURITY: bad/missing command secret from " . sanitize_log($phone));
            cleanup_sms_file($file);
            return 1;
        }
    } else {
        # Fallback: no secret configured, legacy format. Accepts any authorized
        # number; only safe if you accept spoofing risk.
        if ($r->{body} =~ /\Q$COMMAND_CHAR\E([^\n]+)/) {
            $command = $1;
            $command =~ s/^\s+|\s+$//g;
        }
    }

    if (!length $command) {
        log_message("WARN: no command in SMS from " . sanitize_log($phone));
        cleanup_sms_file($file);
        return 1;
    }

    if (!check_rate_limit($norm)) {
        log_message("RATE LIMIT: " . sanitize_log($phone));
        cleanup_sms_file($file);
        return 1;
    }

    my $output;
    if ($COMMAND_MODE eq "LIST") {
        my $found = 0;
        for my $c (@ALLOWED_COMMANDS) {
            if ($c eq $command) { $found = 1; last; }
        }
        if ($found) {
            $output = safe_execute($command);
        } else {
            log_message("SECURITY: blocked command '" . sanitize_log($command) . "' from " . sanitize_log($phone));
            cleanup_sms_file($file);
            return 1;
        }
    } else {
        $output = safe_execute($command);
    }

    # Redact secret if a command happens to output it (e.g. `env` in ALL mode).
    $output = redact_secret($output) if defined $output;

    my $ts = strftime("%b %d %Y %H:%M:%S", localtime);
    my $log_out = $output;
    if (length($log_out) > $MAX_LOG_LENGTH) {
        $log_out = substr($log_out, 0, $MAX_LOG_LENGTH) . "... [truncated]";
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
        if (length($sms) > $MAX_SMS_LENGTH) {
            $sms = substr($sms, 0, $MAX_SMS_LENGTH) . "... [truncated]";
        }
        if (send_sms($phone, $sms)) {
            log_message("Reply sent to " . sanitize_log($phone) . " (" . length($sms) . " chars)");
        } else {
            log_message("ERROR: reply to " . sanitize_log($phone) . " failed");
        }
    }

    cleanup_sms_file($file);
    return 1;
}

# ============ MAIN ============
make_path(dirname($SMS_LOG), dirname($CTRL_LOG), dirname($COMMAND_LOG));

# Create logs with correct owner/group/mode BEFORE any write.
# open('>>') in log_sms() would otherwise create them with umask-only perms,
# which gives root:wheel 0640 and wwwonly cannot read sms.log.
my $wwwonly_gid = getgrnam('wwwonly');
my $wheel_gid   = getgrnam('wheel');

for my $logfile ($SMS_LOG, $CTRL_LOG, $COMMAND_LOG) {
    sysopen(my $fh, $logfile, O_RDWR | O_CREAT, 0600) or next;
    close $fh;
    if ($logfile eq $SMS_LOG && defined $wwwonly_gid) {
        chown(0, $wwwonly_gid, $logfile);   # root:wwwonly
        chmod(0640, $logfile);
    } elsif (defined $wheel_gid) {
        chown(0, $wheel_gid, $logfile);     # root:wheel
        chmod(0600, $logfile);
    }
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
