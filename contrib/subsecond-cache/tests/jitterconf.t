#!/usr/bin/perl

# (C) Dave Seddon

use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);

# Problem 20: cache_fine_jitter takes "off", or a percentage from 1% to 50%
# and optionally "down" or "both".
#
# Each row is one configuration checked with "nginx -t".  expected is "ok",
# or the text that the error has to contain.  FINE_NGINX_BINARY is the nginx
# to check.

my $binary = $ENV{FINE_NGINX_BINARY} // die "Set FINE_NGINX_BINARY\n";
my $invalid = 'it must be "off" or a percentage from 1% to 50%';
my $direction = 'it must be "down" or "both"';

my @cases = (
    { description => 'off', tags => ['20:positive'],
      http => '', location => 'cache_fine_jitter off;', expected => 'ok' },
    { description => 'a percentage', tags => ['20:positive'],
      http => '', location => 'cache_fine_jitter 10%;', expected => 'ok' },
    { description => 'a percentage, down', tags => ['20:positive'],
      http => '', location => 'cache_fine_jitter 10% down;',
      expected => 'ok' },
    { description => 'a percentage, both', tags => ['20:positive'],
      http => '', location => 'cache_fine_jitter 10% both;',
      expected => 'ok' },
    { description => 'smallest percentage', tags => ['20:boundary'],
      http => '', location => 'cache_fine_jitter 1%;', expected => 'ok' },
    { description => 'largest percentage', tags => ['20:boundary'],
      http => '', location => 'cache_fine_jitter 50%;', expected => 'ok' },
    { description => 'zero percent', tags => ['20:boundary'],
      http => '', location => 'cache_fine_jitter 0%;', expected => $invalid },
    { description => 'one above the largest', tags => ['20:boundary'],
      http => '', location => 'cache_fine_jitter 51%;',
      expected => $invalid },
    { description => 'no argument', tags => ['20:boundary'],
      http => '', location => 'cache_fine_jitter;',
      expected => 'invalid number of arguments' },
    { description => 'three arguments', tags => ['20:boundary'],
      http => '', location => 'cache_fine_jitter 10% both down;',
      expected => 'invalid number of arguments' },
    { description => 'a number without the percent sign',
      tags => ['20:negative'],
      http => '', location => 'cache_fine_jitter 10;', expected => $invalid },
    { description => 'on', tags => ['20:negative'],
      http => '', location => 'cache_fine_jitter on;', expected => $invalid },
    { description => 'a negative percentage', tags => ['20:negative'],
      http => '', location => 'cache_fine_jitter -5%;',
      expected => $invalid },
    { description => 'a fraction', tags => ['20:negative'],
      http => '', location => 'cache_fine_jitter 2.5%;',
      expected => $invalid },
    { description => 'the percent sign alone', tags => ['20:negative'],
      http => '', location => 'cache_fine_jitter %;', expected => $invalid },
    { description => 'an unknown direction', tags => ['20:negative'],
      http => '', location => 'cache_fine_jitter 10% up;',
      expected => $direction },
    { description => 'off with a direction', tags => ['20:corner'],
      http => '', location => 'cache_fine_jitter off both;',
      expected => 'takes no direction' },
    { description => 'given twice in one location', tags => ['20:corner'],
      http => '',
      location => 'cache_fine_jitter 10%; cache_fine_jitter 20%;',
      expected => 'is duplicate' },
    { description => 'a percentage at http level, off in the location',
      tags => ['20:corner'],
      http => 'cache_fine_jitter 10% both;',
      location => 'cache_fine_jitter off;', expected => 'ok' },
    { description => 'at http level only', tags => ['20:corner'],
      http => 'cache_fine_jitter 50% down;', location => '',
      expected => 'ok' },
);

for my $case (@cases) {
    my $dir = tempdir(CLEANUP => 1);
    mkdir "$dir/logs";
    open my $conf, '>', "$dir/nginx.conf" or die "Write configuration: $!";
    print $conf <<"CONF";
pid $dir/nginx.pid;
error_log stderr;
events {}
http {
    access_log off;
    proxy_cache_path $dir/cache keys_zone=fine:1m;
    $case->{http}
    server {
        listen 127.0.0.1:18089;
        location / {
            proxy_pass http://127.0.0.1:18090;
            proxy_cache fine;
            $case->{location}
        }
    }
}
CONF
    close $conf;

    my $output = `"$binary" -t -e stderr -p "$dir" -c "$dir/nginx.conf" 2>&1`;

    if ($case->{expected} eq 'ok') {
        is($? >> 8, 0, $case->{description}) or diag($output);

    } else {
        ok($? != 0 && index($output, $case->{expected}) >= 0,
            $case->{description})
            or diag($output);
    }
}
done_testing();
