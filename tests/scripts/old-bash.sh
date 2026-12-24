#!/bin/sh
# old-bash.sh DIRECTORY: builds bash 3.2.57 there, the version macOS has.
# A separate program, because GitLab's own job shell loses failing exit codes
# when it runs in bash 3.2: such a job is green whatever happens.
set -eu
mkdir -p "$1"; cd "$1"
curl -fsSL --retry 4 -o bash.tar.gz https://ftp.gnu.org/gnu/bash/bash-3.2.57.tar.gz
echo "3fa9daf85ebf35068f090ce51283ddeeb3c75eb5bc70b1a4a7cb05868bfe06a4  bash.tar.gz" | sha256sum -c -
tar -xzf bash.tar.gz
cd bash-3.2.57
# In CC, so that the helper programs of the build get them too: this is C from 1989.
CC="gcc -std=gnu89 -w -fcommon -Wno-implicit-function-declaration -Wno-implicit-int -Wno-int-conversion -Wno-incompatible-pointer-types" \
  CFLAGS=-O1 ./configure --without-bash-malloc --disable-nls --build="$(uname -m)-linux-gnu" > /dev/null
make YACC="bison -y" > ../make.log 2>&1 || { tail -30 ../make.log; exit 1; }
mv bash ..; cd ..; rm -rf bash-3.2.57 bash.tar.gz
./bash --version | head -1
