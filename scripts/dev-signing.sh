#!/bin/sh
# Makes a code-signing certificate for development builds, once, in a keychain of its own.
#
# Why: an ad hoc signature changes with every build, so macOS sees each build as a new app and asks
# again for everything Muster was allowed. Signed with the same certificate, builds share one
# identity, so Calendar, Contacts and the like keep their answer. The Keychain also remembers the
# exact build, so it still asks once per rebuild (docs/development.md, ADR 0072).
#
# The certificate lives in ~/Library/Developer/Muster/Signing.keychain-db, not in the login keychain,
# and is never added to the keychain search list or trusted system-wide. bundle.sh finds it there.
# Delete that folder to start over. Releases need a Developer ID certificate instead.
set -eu

dir="$HOME/Library/Developer/Muster"
keychain="$dir/Signing.keychain-db"
password_file="$dir/Signing.password"
name="Muster Development"

if [ -f "$keychain" ] && [ -f "$password_file" ]; then
  exit 0
fi

mkdir -p "$dir"
chmod 700 "$dir"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A random password only for this keychain, readable by this user only.
umask 077
head -c 24 /dev/urandom | base64 | tr -d '/+=' > "$password_file"
password=$(cat "$password_file")

cat > "$work/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$work/key.pem" -out "$work/cert.pem" -config "$work/cert.cnf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" \
  -name "$name" -out "$work/identity.p12" -passout pass:"$password" 2>/dev/null

# create-keychain adds the new keychain to the search list; put the list back as it was.
searchlist=$(security list-keychains -d user | sed 's/^ *"//; s/"$//')
security create-keychain -p "$password" "$keychain"
# shellcheck disable=SC2086
security list-keychains -d user -s $searchlist
security set-keychain-settings "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
echo "Made the \"$name\" certificate in $keychain"
