#!/bin/sh
exec /usr/bin/perl "$(dirname "$0")/apply.pl" original "$@"
