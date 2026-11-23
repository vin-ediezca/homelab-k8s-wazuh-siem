#!/bin/bash
# Creates the credential files that wazuh/kustomization.yml turns into
# Secrets (secretGenerator). The generated *.env files are gitignored and
# must never be committed; the *.env.example files show their format.
#
# Existing files are kept, so re-running is safe. To rotate one credential,
# delete its .env file and re-run. No secret value is printed.

set -euo pipefail

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"
cd "$DIR"
umask 077

# rand LEN: LEN random characters from [A-Za-z0-9]
rand() {
  local s=""
  while (( ${#s} < $1 )); do
    s+=$(head -c 1024 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9')
  done
  printf '%s' "${s:0:$1}"
}

# The Wazuh API rejects passwords without an upper, lower, digit and symbol.
api_password() {
  local p=""
  until [[ $p =~ [[:lower:]] && $p =~ [[:upper:]] && $p =~ [[:digit:]] ]]; do
    p="$(rand 16)-$(rand 16)"
  done
  printf '%s' "$p"
}

# write NAME KEY=VALUE...: create NAME.env unless it already exists
write() {
  local file="$1.env"; shift
  if [[ -e $file ]]; then
    echo "kept     wazuh/secrets/$file"
  else
    printf '%s\n' "$@" > "$file"
    echo "created  wazuh/secrets/$file"
  fi
}

write indexer-cred      username=admin        "password=$(rand 32)"
write dashboard-cred    username=kibanaserver "password=$(rand 32)"
write wazuh-api-cred    username=wazuh-wui    "password=$(api_password)"
write wazuh-authd-pass  "authd.pass=$(rand 32)"
write wazuh-cluster-key "key=$(rand 32)"   # Wazuh requires exactly 32 chars

cat <<'EOF'

The indexer-cred (admin) and dashboard-cred (kibanaserver) passwords must
also be set as bcrypt hashes in
wazuh/indexer_stack/wazuh-indexer/indexer_conf/internal_users.yml.
See "Set the indexer user hashes" in README.md.
EOF
