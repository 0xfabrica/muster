#!/bin/sh
# swift test, also on machines with only the Command Line Tools (no Xcode).
# The CLT ship Swift Testing but do not put it on the search path.
set -eu
cd "$(dirname "$0")/.."

developer_dir=$(xcode-select -p)
case "$developer_dir" in
  */CommandLineTools)
    frameworks="$developer_dir/Library/Developer/Frameworks"
    libs="$developer_dir/Library/Developer/usr/lib"
    exec swift test \
      -Xswiftc -F -Xswiftc "$frameworks" \
      -Xlinker -F -Xlinker "$frameworks" \
      -Xlinker -rpath -Xlinker "$frameworks" \
      -Xlinker -rpath -Xlinker "$libs" \
      "$@"
    ;;
  *)
    exec swift test "$@"
    ;;
esac
