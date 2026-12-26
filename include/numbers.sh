#!/bin/sh
# Write the numbers of UIBridge.h for a language that can't include it.
#
# Usage: numbers.sh java|typescript
set -eu

numbers() {
    sed -nE "s/^#define (UI_[A-Z]+)_([A-Z_]+) +([0-9]+)\$/$1/p" "$(dirname "$0")/UIBridge.h"
}

echo "// Made from UIBridge.h by numbers.sh."
case $1 in
java)
    echo "package me.jappie.hatter;"
    echo "interface UIBridge {"
    numbers "    int \1_\2 = \3;"
    echo "}"
    ;;
typescript)
    # TypeScript merges enums if they have the same name.
    numbers "export enum \1 { \2 = \3 }"
    ;;
esac
