#!/bin/sh
# Once per Mac, for people who build SpaceWalk themselves: makes a code signing certificate that stays in your login Keychain.
# Every build then has the same identity, so macOS keeps the permissions you gave. It is not trusted by other Macs and changes no trust settings.
set -eu
N="SpaceWalk Local Signing"
if security find-certificate -c "$N" >/dev/null 2>&1; then echo "“$N” is already there."; exit 0; fi
umask 077; D="$(mktemp -d)"; trap 'rm -rf "$D"' EXIT
cat > "$D/c.cnf" <<C
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$N
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
C
/usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 3650 -config "$D/c.cnf" -keyout "$D/k.pem" -out "$D/c.pem" 2>/dev/null
/usr/bin/openssl rand -hex 16 > "$D/p"
/usr/bin/openssl pkcs12 -export -inkey "$D/k.pem" -in "$D/c.pem" -name "$N" -out "$D/i.p12" -passout "file:$D/p"
security import "$D/i.p12" -k "$(security login-keychain | tr -d ' "')" -P "$(cat "$D/p")" -x -T /usr/bin/codesign
echo "Done. Now run scripts/build_app.sh"
