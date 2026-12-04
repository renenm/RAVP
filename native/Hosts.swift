import Foundation

enum Hosts {
    static func synchronize(_ hosts: [String], requiring hostname: String?) throws {
        let names = Array(Set(hosts)).sorted()
        let inputs = ["/private/etc/hosts", hostname ?? ""] + names
        let preview = Command.process("/usr/bin/perl", ["-e", update, "--", "check"] + inputs)
        let errors = Pipe()
        preview.standardError = errors
        try preview.run()
        let explanation = errors.fileHandleForReading.readDataToEndOfFile()
        preview.waitUntilExit()
        if preview.terminationStatus == 0 { return }
        guard preview.terminationStatus == 3 else {
            let message = String(decoding: explanation, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message.isEmpty ? "RAVP could not read the local hosts file." : message)
        }

        try Administrator.run("/usr/bin/perl", ["-e", update, "--", "write"] + inputs,
                              failure: "macOS did not register the local address. Start the instance again and approve the macOS prompt.")
        try? Command.run("/usr/bin/dscacheutil", ["-flushcache"], failure: "Could not refresh the DNS cache.")
    }

    static let update = #"""
        use strict;
        use warnings;
        use File::Basename qw(dirname);
        use File::Temp qw(tempfile);
        my ($mode, $path, $required, @hosts) = @ARGV;
        my $label = qr/[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/;
        my $domain = qr/(?:$label\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?/;
        for my $host (@hosts) {
            die "Invalid project hostname.\n" unless length($host) <= 253 && $host =~ /\A$domain\z/ && $host !~ /\.localhost\z/;
        }
        die "The hosts file must be a regular file.\n" if -l $path || !-f $path;
        open my $input, '<', $path or die "Could not open the hosts file.\n";
        my @metadata = stat($input);
        my $original = do { local $/; <$input> // '' };
        close $input;

        my $begin = '# BEGIN RAVP';
        my $end = '# END RAVP';
        my ($inside, $seen, $outside) = (0, 0, '');
        my %addresses;
        for my $line (split /(?<=\n)/, $original) {
            if ($line =~ /^\Q$begin\E\r?\n?\z/) {
                die "The hosts file contains multiple RAVP sections.\n" if $seen;
                ($inside, $seen) = (1, 1);
            } elsif ($line =~ /^\Q$end\E\r?\n?\z/) {
                die "The RAVP section in the hosts file is incomplete.\n" unless $inside;
                $inside = 0;
            } elsif ($inside) {
                die "The RAVP section contains a manual hosts entry.\n"
                    unless $line =~ /\A127\.0\.0\.1\t$domain\r?\n\z/;
            } else {
                $outside .= $line;
                my ($entry) = split /#/, $line, 2;
                my ($ip, @names) = split ' ', $entry // '';
                for my $name (@names) { $addresses{lc $name}{$ip} = 1; }
            }
        }
        die "The RAVP section in the hosts file is incomplete.\n" if $inside;

        my @entries;
        for my $host (sort @hosts) {
            my $existing = $addresses{$host} // {};
            if (grep { $_ ne '127.0.0.1' } keys %$existing) {
                die "$host already has a manual mapping in the hosts file. Choose another hostname in Instance Settings.\n"
                    if $host eq $required;
                next;
            }
            push @entries, "127.0.0.1\t$host\n" unless $existing->{'127.0.0.1'};
        }
        my $updated = $outside;
        if (@entries) {
            $updated .= "\n" if length($updated) && $updated !~ /\n\z/;
            $updated .= "$begin\n" . join('', @entries) . "$end\n";
        }
        exit 0 if $updated eq $original;
        exit 3 if $mode eq 'check';
        die "Invalid hosts operation.\n" unless $mode eq 'write';

        my ($output, $temporary) = tempfile('.ravp-hosts.XXXXXX', DIR => dirname($path), UNLINK => 1);
        print {$output} $updated or die "Could not write the hosts file.\n";
        close $output or die "Could not close the hosts file.\n";
        if ($> == 0) { chown($metadata[4], $metadata[5], $temporary) or die "Could not preserve hosts file ownership.\n"; }
        chmod($metadata[2] & 0777, $temporary) or die "Could not preserve hosts file permissions.\n";
        open my $current, '<', $path or die "Could not recheck the hosts file.\n";
        my $contents = do { local $/; <$current> // '' };
        close $current;
        die "The hosts file changed during synchronization. Try again.\n" if -l $path || $contents ne $original;
        rename($temporary, $path) or die "Could not replace the hosts file.\n";
        """#
}
