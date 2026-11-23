#!/usr/bin/perl
# Loads MediaRemoteBridge.dylib into /usr/bin/perl (an Apple platform binary,
# which MediaRemote trusts) and hands control to it. See MediaRemoteBridge.m.
use strict;
use warnings;
use DynaLoader;

my $path = shift @ARGV or die "usage: mediaremote.pl <MediaRemoteBridge.dylib>\n";
my $handle = DynaLoader::dl_load_file($path, 0) or die DynaLoader::dl_error() . "\n";
my $symbol = DynaLoader::dl_find_symbol($handle, "dl_stream") or die "dl_stream not found\n";
DynaLoader::dl_install_xsub("main::dl_stream", $symbol);
main::dl_stream();
